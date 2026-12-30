import Foundation
import QuarryKit

extension Quarry {
  static func printJSON(_ value: some Encodable) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
    let data = try encoder.encode(value)
    print(String(decoding: data, as: UTF8.self))
  }

  static func document(_ options: inout ArraySlice<String>) throws -> URL {
    if let path = options.first, !path.hasPrefix("--") {
      options.removeFirst()
      return URL(fileURLWithPath: path)
    }
    let sessions = try Session.list()
    guard sessions.count == 1 else {
      throw Diagnostic(
        sessions.isEmpty
          ? "No active session. Start 'quarry view FILE' and check 'quarry sessions'."
          : "Multiple sessions. Specify a FILE from 'quarry sessions'.")
    }
    return URL(fileURLWithPath: sessions[0].file)
  }

  static func look(_ args: [String]) throws {
    var options = args[...]
    let file = try document(&options)
    let request = try Self.options("look", file: file, args: options)
    var response = try Session.look(request)
    guard response.error == nil, let path = response.image,
      response.revision != nil, response.revision == response.displayedRevision
    else {
      try printJSON(response)
      throw Diagnostic(response.error ?? "No image for the requested revision")
    }
    if let grid = request.grid, grid != response.grid {
      throw Diagnostic("Viewer did not apply the requested grid setting.")
    }
    if request.frameMM != response.frameMM {
      throw Diagnostic(
        "Viewer does not support --frame-mm. Reopen the file with the current build.")
    }
    if let name = request.reference, name != response.reference {
      throw Diagnostic(
        "Viewer did not return the requested reference. Reopen with the current build.")
    }
    if let amount = request.opacity, amount != response.opacity {
      throw Diagnostic("Viewer did not apply the requested reference opacity.")
    }
    if request.contour == true && response.contour != true {
      throw Diagnostic("Viewer does not support --contour. Reopen with the current build.")
    }
    if let destination = request.outputPath {
      let output = URL(fileURLWithPath: destination)
      let temporary = URL(fileURLWithPath: path)
      try Data(contentsOf: temporary).write(to: output, options: .atomic)
      response.image = output.path
      if temporary != output { try? FileManager.default.removeItem(at: temporary) }
    }
    try printJSON(response)
  }
}
