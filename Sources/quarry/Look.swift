import Foundation
import QuarryKit

extension Quarry {
  static func printJSON(_ value: some Encodable) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
    let data = try encoder.encode(value)
    print(String(decoding: data, as: UTF8.self))
  }

  static func look(_ args: [String]) throws {
    var options = args[...]
    let file: URL
    if let path = options.first, !path.hasPrefix("--") {
      file = URL(fileURLWithPath: path)
      options.removeFirst()
    } else {
      let sessions = try Session.list()
      guard sessions.count == 1 else {
        throw Diagnostic(
          sessions.isEmpty
            ? "No active session. Start 'quarry view FILE.qr' first."
            : "Multiple sessions. Specify a FILE.qr from 'quarry sessions'.")
      }
      file = URL(fileURLWithPath: sessions[0].file)
    }
    var request = LookRequest(file: file)
    var output: URL?
    while let flag = options.popFirst() {
      guard let value = options.popFirst() else { throw Diagnostic(usage) }
      switch flag {
      case "--frame-mm": request.frameMM = try DetailFrame(value)
      case "--width": request.width = Int(value) ?? 0
      case "--height": request.height = Int(value) ?? 0
      case "--camera":
        guard let angle = ViewAngle(rawValue: value) else { throw Diagnostic(usage) }
        request.camera = angle
      case "--output":
        let url = URL(fileURLWithPath: value).standardizedFileURL
        guard url.pathExtension.lowercased() == "png",
          url.resolvingSymlinksInPath().path != request.file
        else { throw Diagnostic("Specify a separate PNG file with --output") }
        output = url
      default: throw Diagnostic(usage)
      }
    }
    var response = try Session.look(request)
    guard response.error == nil, let path = response.image,
      response.revision != nil, response.revision == response.displayedRevision
    else {
      try printJSON(response)
      throw Diagnostic(response.error ?? "No image for the requested revision")
    }
    if request.frameMM != response.frameMM {
      throw Diagnostic(
        "Viewer does not support --frame-mm. Reopen the file with the current build.")
    }
    if let output {
      let temporary = URL(fileURLWithPath: path)
      try Data(contentsOf: temporary).write(to: output, options: .atomic)
      response.image = output.path
      if temporary != output { try? FileManager.default.removeItem(at: temporary) }
    }
    try printJSON(response)
  }
}
