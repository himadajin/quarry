import CryptoKit
import Foundation
import QuarryKit

extension Quarry {
  @MainActor static func variants(_ args: ArraySlice<String>) async throws {
    var args = args
    let explicitFile = args.first.map { !$0.hasPrefix("--") } == true
    if !explicitFile && args.contains("--standalone") {
      throw Diagnostic("Specify FILE.qr for standalone evaluation")
    }
    let file = try document(&args).standardizedFileURL.resolvingSymlinksInPath()
    guard file.pathExtension.lowercased() == "qr" else {
      throw Diagnostic("variants expects a .qr file with a numeric main parameter")
    }
    var parameter: String?
    var values: [VariantValue] = []
    var cameras: [[String]] = []
    var common: [String] = []
    var output: URL?
    var standalone = false
    while let option = args.popFirst() {
      if option == "--standalone" {
        standalone = true
        continue
      }
      if option == "--contour" {
        common.append(option)
        continue
      }
      let parts = option.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      guard let name = parts.first,
        let value = parts.count == 2 ? String(parts[1]) : args.popFirst(),
        !value.isEmpty
      else { throw Diagnostic("Missing value for \(option)") }
      switch name {
      case "--param" where parameter == nil: parameter = value
      case "--values" where values.isEmpty:
        values = try value.split(separator: ",", omittingEmptySubsequences: false)
          .map { try VariantValue(String($0)) }
      case "--reference", "--camera":
        for token in value.split(separator: ",", omittingEmptySubsequences: false) {
          let view = token.trimmingCharacters(in: .whitespaces)
          guard !view.isEmpty else { throw Diagnostic("Empty view name") }
          cameras.append([String(name), view])
        }
      case "--output" where output == nil:
        output = URL(fileURLWithPath: value, isDirectory: true).standardizedFileURL
      case "--frame-mm", "--width", "--height", "--opacity", "--grid":
        common += [String(name), value]
      default: throw Diagnostic("Unexpected or duplicate variants option '\(name)'")
      }
    }
    if cameras.isEmpty { cameras.append([]) }
    guard let parameter, !values.isEmpty else {
      throw Diagnostic("Expected variants [FILE.qr] --param NAME --values V1,V2,...")
    }
    let views = try cameras.map { try options("look", file: file, args: (common + $0)[...]) }
    let request = try VariantRequest(file: file, parameter: parameter, values: values, views: views)
    if let output {
      var folder: ObjCBool = false
      if FileManager.default.fileExists(atPath: output.path, isDirectory: &folder),
        !folder.boolValue
      {
        throw Diagnostic("Expected an output directory, found a file: \(output.path)")
      }
    }
    let directory: URL
    var report: VariantReport
    if !standalone, let reply = try Session.variants(request) {
      guard reply.error == nil, let run = reply.run,
        reply.revision != nil, reply.revision == reply.displayedRevision
      else {
        try printJSON(reply)
        throw Diagnostic(reply.error ?? "No comparison for the requested revision")
      }
      directory = try Session.runDirectory(run)
      let data = try Data(contentsOf: directory.appendingPathComponent("manifest.json"))
      report = try JSONDecoder().decode(VariantReport.self, from: data)
      guard report.file == request.file, report.session == reply.session,
        report.revision == reply.revision, report.displayedRevision == reply.displayedRevision,
        report.parameter == parameter, report.candidates.map(\.input) == values.map(\.input)
      else { throw Diagnostic("Comparison does not match the session request") }
    } else {
      guard explicitFile else { throw Diagnostic("Session closed before comparison") }
      let data = try Data(contentsOf: file)
      let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
      let base = try Model(data, file: file)
      let scene = try CaptureScene.standalone(base, requests: views)
      directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("variants-" + UUID().uuidString, isDirectory: true)
      report = try await scene.compare(request, in: directory, sourceSHA256: digest)
    }

    // Publish a new directory for every run. No candidate can overwrite an
    // input image, an earlier run or another caller's in-flight files.
    var published = directory
    if let output {
      let files = FileManager.default
      published = output.appendingPathComponent(directory.lastPathComponent, isDirectory: true)
      do {
        try files.createDirectory(at: output, withIntermediateDirectories: true)
        if published.standardizedFileURL != directory.standardizedFileURL {
          try files.moveItem(at: directory, to: published)
        }
      } catch {
        throw Diagnostic(
          "Could not publish results. Kept \(directory.path) (\(error.localizedDescription))")
      }
    }
    report.directory = published.path
    report.manifest = published.appendingPathComponent("manifest.json").path
    if report.comparison != nil {
      report.comparison = published.appendingPathComponent("comparison.png").path
    }
    try printJSON(report)
    if !report.succeeded { throw Diagnostic("All candidates failed") }
  }
}
