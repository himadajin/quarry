import Darwin
import Dispatch
import Foundation

public struct Update: Sendable {
  public let revision: Int
  public let result: Result<Model, Diagnostic>
  public let milliseconds: Double
}

// Keep I/O and compilation off the main actor. This actor also bounds the
// number of in-flight evaluations per document during rapid saves.
private actor Loader {
  struct Snapshot: Sendable {
    let source: FileSnapshot
    let inputs: [URL: FileSnapshot]
    func matches(_ file: FileSnapshot) -> Bool {
      source == file && inputs.allSatisfy { FileSnapshot($0.key) == $0.value }
    }
  }

  private var cache: [URL: Assets.Entry] = [:]
  private var images: [URL: ReferenceImage] = [:]
  private var reusable: (Data, Model.Geometry)?

  func read(_ url: URL, excluding previous: Snapshot?, compiler: LiveSource.Compiler?)
    throws -> (Snapshot, Result<Model, Diagnostic>, Double)?
  {
    let deadline = ContinuousClock.now + .seconds(5)
    while !Task.isCancelled, ContinuousClock.now < deadline {
      let source = FileSnapshot(url)
      guard previous?.matches(source) != true else { return nil }
      let start = ContinuousClock.now
      let result: Result<Model, Diagnostic>
      let assets = Assets(file: url, previous: cache, images: images)
      switch source {
      case .unavailable(let error):
        result = .failure(error)
      case .contents(let data):
        do {
          if let compiler {
            result = .success(try compiler(data))
          } else if let (bytes, geometry) = reusable, bytes == data, assets.reuseMeshes() {
            result = .success(try Model(geometry: geometry, assets: assets))
          } else {
            result = .success(try Model(data, file: url, assets: assets))
          }
        } catch let diagnostic as Diagnostic {
          result = .failure(diagnostic)
        } catch { result = .failure(Diagnostic(error.localizedDescription)) }
      }
      let elapsed = start.duration(to: .now).components
      // An atomic replacement can occur before its filesystem notification.
      let snapshot = Snapshot(source: source, inputs: assets.inputs)
      if !Task.isCancelled, snapshot.matches(FileSnapshot(url)) {
        cache = assets.loaded
        images = assets.images
        if case .contents(let bytes) = source, case .success(let model) = result,
          !model.references.isEmpty
        {
          reusable = (bytes, model.geometry)
        } else {
          reusable = nil
        }
        let ms = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
        return (snapshot, result, ms)
      }
    }
    throw Diagnostic("Source changed continuously during evaluation")
  }
}

private final class Watch {
  private let events: DispatchSourceFileSystemObject

  init?(_ url: URL, handler: @escaping @MainActor @Sendable () -> Void) {
    let fd = open(url.path, O_EVTONLY | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    events = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename, .revoke],
      queue: .main)
    events.setEventHandler { MainActor.assumeIsolated { handler() } }
    events.setCancelHandler { close(fd) }
    events.resume()
  }

  deinit { events.cancel() }
}

@MainActor public final class LiveSource {
  public typealias Compiler = @Sendable (Data) throws -> Model
  private let file: URL
  private let compiler: Compiler?
  private let onUpdate: (Update) -> Void
  private let loader = Loader()
  private var previous: Loader.Snapshot?
  public private(set) var revision = 0
  private var pending: Task<Void, Never>?
  private var watches: [Watch] = []
  private var fallback: Task<Void, Never>?

  public init(
    file: URL, compiler: Compiler? = nil,
    onUpdate: @escaping (Update) -> Void
  ) {
    self.file = file
    self.compiler = compiler
    self.onUpdate = onUpdate
  }

  public func start() {
    guard fallback == nil else { return }
    // Recover from a directory move or a filesystem that dropped events.
    fallback = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        guard let self else { return }
        if self.pending == nil { self.schedule(immediate: true) }
      }
    }
    schedule(immediate: true)
  }

  public func stop() {
    pending?.cancel()
    pending = nil
    fallback?.cancel()
    fallback = nil
    watches = []
    previous = nil
  }

  /// A look request must read the file even before the first vnode event.
  /// If a concurrent refresh published while we were awaiting the loader,
  /// compare against the new snapshot before attempting to publish anything.
  public func refresh() async throws -> Int {
    while fallback != nil {
      try Task.checkCancellation()
      let base = revision
      let change = try await loader.read(file, excluding: previous, compiler: compiler)
      try Task.checkCancellation()
      guard fallback != nil else { break }
      guard revision == base else { continue }
      if let (snapshot, result, ms) = change {
        previous = snapshot
        watchInputs()
        revision += 1
        onUpdate(Update(revision: revision, result: result, milliseconds: ms))
      }
      return revision
    }
    throw Diagnostic("Document closed during refresh")
  }

  private func watchInputs() {
    let notify: @MainActor @Sendable () -> Void = { [weak self] in self?.schedule() }
    let files = [file] + (previous?.inputs.keys.map { $0 } ?? [])
    watches = files.compactMap {
      Watch($0, handler: notify) ?? Watch($0.deletingLastPathComponent(), handler: notify)
    }
  }

  private func schedule(immediate: Bool = false) {
    guard fallback != nil else { return }
    pending?.cancel()
    pending = Task { [weak self] in
      if !immediate {
        do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
      }
      guard let self, !Task.isCancelled else { return }
      defer { if !Task.isCancelled { self.pending = nil } }
      self.watchInputs()
      _ = try? await self.refresh()
    }
  }
}
