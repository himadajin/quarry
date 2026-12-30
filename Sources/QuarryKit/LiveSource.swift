import Darwin
import Dispatch
import Foundation

public struct Update: Sendable {
  public let revision: Int
  public let result: Result<Model, Diagnostic>
  public let milliseconds: Double
}

// Only used to skip an idle recovery poll. Explicit reads and filesystem
// notifications always compare the contents, even for a same-size rewrite.
private struct FileStamp: Equatable, Sendable {
  let device: dev_t
  let inode: ino_t
  let size: off_t
  let modified, changed: timespec

  init?(_ url: URL) {
    var info = stat()
    guard stat(url.path, &info) == 0 else { return nil }
    device = info.st_dev
    inode = info.st_ino
    size = info.st_size
    modified = info.st_mtimespec
    changed = info.st_ctimespec
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.device == rhs.device && lhs.inode == rhs.inode && lhs.size == rhs.size
      && lhs.modified.tv_sec == rhs.modified.tv_sec && lhs.modified.tv_nsec == rhs.modified.tv_nsec
      && lhs.changed.tv_sec == rhs.changed.tv_sec && lhs.changed.tv_nsec == rhs.changed.tv_nsec
  }
}

// Keep I/O and compilation off the main actor. This actor also bounds the
// number of in-flight evaluations per document during rapid saves.
actor Loader {
  struct Snapshot: Sendable {
    let source: FileSnapshot
    let inputs: [URL: FileSnapshot]
    fileprivate var stamps: [URL: FileStamp?]

    fileprivate static func stamps(_ urls: [URL]) -> [URL: FileStamp?] {
      Dictionary(uniqueKeysWithValues: Set(urls).map { ($0, FileStamp($0)) })
    }

    func matches(_ file: FileSnapshot, read: (URL) -> FileSnapshot) -> Bool {
      source == file && inputs.allSatisfy { read($0.key) == $0.value }
    }
  }

  private var cache: [URL: Assets.Entry] = [:]
  private var images: [URL: ReferenceImage] = [:]
  private var reusable: (Data, Model.Geometry)?

  func read(
    _ url: URL, excluding previous: Snapshot?, compiler: LiveSource.Compiler?,
    poll: Bool = false, readFile: @Sendable (URL) -> FileSnapshot = FileSnapshot.init
  ) throws -> (snapshot: Snapshot, result: Result<Model, Diagnostic>?, milliseconds: Double)? {
    let deadline = ContinuousClock.now + .seconds(5)
    while !Task.isCancelled, ContinuousClock.now < deadline {
      // Sample before comparing bytes, so a racing save cannot be recorded
      // as the metadata of an older snapshot and missed on the next poll.
      let stamps = previous.map { Snapshot.stamps(Array($0.stamps.keys)) }
      if poll, previous != nil, previous?.stamps == stamps { return nil }
      let source = readFile(url)
      if var previous, let stamps, previous.matches(source, read: readFile) {
        guard previous.stamps != stamps else { return nil }
        previous.stamps = stamps
        return (previous, nil, 0)  // identical bytes, possibly a new inode
      }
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
      let snapshot = Snapshot(
        source: source, inputs: assets.inputs, stamps: Snapshot.stamps([url] + assets.inputs.keys))
      if !Task.isCancelled, snapshot.matches(readFile(url), read: readFile) {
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
        if self.pending == nil { self.schedule(immediate: true, poll: true) }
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

  /// Read the latest source and dependencies before capturing or comparing
  /// candidates, even if file change notifications have yet to arrive.
  /// If a concurrent refresh published while we were awaiting the loader,
  /// compare against the new snapshot before attempting to publish anything.
  public func refresh() async throws -> Int {
    try await refresh(poll: false)
  }

  private func refresh(poll: Bool) async throws -> Int {
    while fallback != nil {
      try Task.checkCancellation()
      let base = revision
      let change = try await loader.read(file, excluding: previous, compiler: compiler, poll: poll)
      try Task.checkCancellation()
      guard fallback != nil else { break }
      guard revision == base else { continue }
      if let (snapshot, result, ms) = change {
        previous = snapshot
        watchInputs()
        if let result {
          revision += 1
          onUpdate(Update(revision: revision, result: result, milliseconds: ms))
        }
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

  private func schedule(immediate: Bool = false, poll: Bool = false) {
    guard fallback != nil else { return }
    pending?.cancel()
    pending = Task { [weak self] in
      if !immediate {
        do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
      }
      guard let self, !Task.isCancelled else { return }
      defer { if !Task.isCancelled { self.pending = nil } }
      _ = try? await self.refresh(poll: poll)
    }
  }
}
