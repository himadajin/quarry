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
  private let previousImages: [URL: ReferenceImage]
  private(set) var images: [URL: ReferenceImage] = [:]
  private var remainingPixels = 67_108_864
  private(set) var inputs: [URL: FileSnapshot] = [:]
  private(set) var loaded: [URL: Entry] = [:]
  var failure: String?

  init(file: URL, previous: [URL: Entry] = [:], images: [URL: ReferenceImage] = [:]) {
    directory = file.deletingLastPathComponent()
    self.previous = previous
    previousImages = images
  }

  // A change limited to reference bytes doesn't invalidate evaluated geometry.
  func reuseMeshes() -> Bool {
    guard previous.allSatisfy({ FileSnapshot($0.key) == $0.value.snapshot }) else { return false }
    loaded = previous
    inputs = previous.mapValues(\.snapshot)
    return true
  }

  func image(_ path: String) throws -> ReferenceImage {
    let url = URL(fileURLWithPath: path, relativeTo: directory).absoluteURL.standardizedFileURL
    if let existing = images[url] { return existing }
    let snapshot = FileSnapshot(url)
    inputs[url] = snapshot
    switch snapshot {
    case .unavailable(let error): throw error
    case .contents(let bytes):
      let image: ReferenceImage
      if let cached = previousImages[url], cached.encoded == bytes {
        image = cached
      } else {
        image = try ReferenceImage(file: url, data: bytes, remainingPixels: remainingPixels)
      }
      remainingPixels -= image.width * image.height
      guard remainingPixels >= 0 else {
        throw Diagnostic("Reference images exceed the 64 megapixel budget")
      }
      images[url] = image
      return image
    }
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
