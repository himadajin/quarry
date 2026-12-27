import Foundation

enum FileSnapshot: Equatable, Sendable {
  case contents(Data)
  case unavailable(Diagnostic)

  init(_ url: URL) {
    do { self = .contents(try Data(contentsOf: url)) } catch {
      self = .unavailable(Diagnostic(error.localizedDescription))
    }
  }
}

// One synchronous evaluation owns its resolver. Keep both missing and successful
// inputs so replacing or restoring an asset invalidates the right revision.
final class Assets {
  struct Entry: Sendable {
    let snapshot: FileSnapshot
    let model: Model
  }

  let directory: URL
  private let previous: [URL: Entry]
  private(set) var inputs: [URL: FileSnapshot] = [:]
  private(set) var loaded: [URL: Entry] = [:]
  var failure: String?

  init(file: URL, previous: [URL: Entry] = [:]) {
    directory = file.deletingLastPathComponent()
    self.previous = previous
  }

  func load(_ path: String) throws -> Model {
    let url = URL(fileURLWithPath: path, relativeTo: directory).absoluteURL.standardizedFileURL
    guard url.pathExtension.lowercased() == "glb" else {
      throw Diagnostic("load_mesh expects a .glb file")
    }
    if let existing = loaded[url] { return existing.model }
    let snapshot = FileSnapshot(url)
    inputs[url] = snapshot
    if let cached = previous[url], cached.snapshot == snapshot {
      loaded[url] = cached
      return cached.model
    }
    switch snapshot {
    case .unavailable(let error): throw error
    case .contents(let bytes):
      let model = try Model(bytes, file: url)
      loaded[url] = Entry(snapshot: snapshot, model: model)
      return model
    }
  }
}
