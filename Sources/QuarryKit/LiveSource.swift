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
  enum Snapshot: Equatable, Sendable {
    case contents(Data)
    case unavailable(Diagnostic)

    init(_ url: URL) {
      do { self = .contents(try Data(contentsOf: url)) } catch {
        self = .unavailable(Diagnostic(error.localizedDescription))
      }
    }
  }

  func read(_ url: URL, excluding previous: Snapshot?, compiler: LiveSource.Compiler)
    -> (Snapshot, Result<Model, Diagnostic>, Double)?
  {
    while !Task.isCancelled {
      let snapshot = Snapshot(url)
      guard snapshot != previous else { return nil }
      let start = ContinuousClock.now
      let result: Result<Model, Diagnostic>
      switch snapshot {
      case .unavailable(let error):
        result = .failure(error)
      case .contents(let data):
        do { result = .success(try compiler(data)) } catch let diagnostic as Diagnostic {
          result = .failure(diagnostic)
        } catch { result = .failure(Diagnostic(error.localizedDescription)) }
      }
      let elapsed = start.duration(to: .now).components
      // An atomic replacement can occur before its filesystem notification.
      if !Task.isCancelled, snapshot == Snapshot(url) {
        let ms = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
        return (snapshot, result, ms)
      }
    }
    return nil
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
  private let compiler: Compiler
  private let onUpdate: (Update) -> Void
  private let loader = Loader()
  private var previous: Loader.Snapshot?
  private var revision = 0
  private var pending: Task<Void, Never>?
  private var documentWatch: Watch?
  private var fallback: Task<Void, Never>?

  public init(
    file: URL, compiler: @escaping Compiler = { try Model($0) },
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
    documentWatch = nil
    previous = nil
  }

  private func schedule(immediate: Bool = false) {
    guard fallback != nil else { return }
    pending?.cancel()
    pending = Task { [weak self, loader, file, previous, compiler] in
      if !immediate {
        do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
      }
      guard !Task.isCancelled else { return }
      // Re-open the path, not the previous inode, after a rename.
      // Only watch the directory while the file is missing. Changes to
      // unrelated outputs must not keep cancelling the current build.
      let notify: @MainActor @Sendable () -> Void = { [weak self] in self?.schedule() }
      self?.documentWatch =
        Watch(file, handler: notify)
        ?? Watch(file.deletingLastPathComponent(), handler: notify)
      let change = await loader.read(file, excluding: previous, compiler: compiler)
      guard let self, !Task.isCancelled else { return }
      self.pending = nil
      guard let (snapshot, result, ms) = change else { return }
      self.previous = snapshot
      self.revision += 1
      self.onUpdate(Update(revision: self.revision, result: result, milliseconds: ms))
    }
  }
}
