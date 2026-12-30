import CoreGraphics
import Darwin
import Foundation
import QuarryKit
import QuarryMetal

/// Names are relative to the run directory, so a report can be moved as a unit.
struct VariantReport: Codable, Sendable {
  struct Image: Codable, Sendable {
    let view: String
    let image: String
    let strandEndPX: SIMD2<Float>?
  }

  struct Measurements: Codable, Sendable {
    let editVertices, drawVertices, triangles: Int
    let minimumMM, maximumMM, sizeMM: SIMD3<Float>
    let strandEndMM: SIMD3<Float>?

    init(_ model: Model) {
      editVertices = model.editVertexCount
      drawVertices = model.vertexCount
      triangles = model.triangleCount
      minimumMM = model.bounds.minimum * 1000
      maximumMM = model.bounds.maximum * 1000
      sizeMM = model.bounds.size * 1000
      strandEndMM = model.strandEnd.map { $0 * 1000 }
    }
  }

  struct Candidate: Codable, Sendable {
    let input: String
    let value: Double
    var measurements: Measurements?
    var evaluatedNodes: Int?
    var reusedProjections: Int?
    var evaluationMS: Double?
    var images: [Image] = []
    var error: String?
  }

  let file: String
  let session: UUID?
  let revision, displayedRevision: Int?
  let sourceSHA256: String?
  let parameter: String
  let views: [CaptureSettings]
  var candidates: [Candidate] = []
  var comparison: String?
  var elapsedMS: Double = 0
  var processPeakResidentBytes: Int = 0
  var directory: String?
  var manifest: String?

  var succeeded: Bool { candidates.contains { $0.error == nil } }
}

private func elapsedMS(since start: ContinuousClock.Instant) -> Double {
  let delta = start.duration(to: .now).components
  return (Double(delta.seconds) * 1_000_000 + Double(delta.attoseconds) / 1e12).rounded() / 1000
}

extension CaptureScene {
  /// Capture one immutable scene and one set of poses before yielding to
  /// another request or a hot reload. Only a single variant mesh is needed.
  func compare(
    _ request: VariantRequest, in directory: URL,
    live: VariantReply? = nil, sourceSHA256: String? = nil
  ) async throws -> VariantReport {
    let start = ContinuousClock.now
    try request.validate()
    let batch = try VariantBatch(model: model, parameter: request.parameter)
    let views = try request.views.map(prepare)
    let pixels = views.reduce(0) { $0 + $1.settings.width * $1.settings.height }
    guard pixels * request.values.count <= 134_217_728 else {
      throw Diagnostic("Comparison exceeds 128 megapixels. Reduce --width or the number of views.")
    }
    var report = VariantReport(
      file: request.file, session: live?.session, revision: live?.revision,
      displayedRevision: live?.displayedRevision, sourceSHA256: sourceSHA256,
      parameter: request.parameter, views: views.map(\.settings))
    let sheet = try ComparisonSheet(report: report, values: request.values)
    let files = FileManager.default
    try files.createDirectory(at: directory, withIntermediateDirectories: false)
    var saved = false
    defer { if !saved { try? files.removeItem(at: directory) } }

    // Overlap PNG compression with the next draw. Bound the retained
    // readbacks and join every writer before publishing or cleaning up.
    let limit = views.contains { $0.settings.width * $0.settings.height > 4_194_304 } ? 1 : 3
    try await withThrowingTaskGroup(of: Void.self) { writes in
      var pending = 0
      for (index, input) in request.values.enumerated() {
        try Task.checkCancellation()
        var candidate = VariantReport.Candidate(input: input.input, value: input.value)
        let begin = ContinuousClock.now
        let model: Model
        do {
          model = try await batch.evaluate(input.value)
        } catch let error as Diagnostic {
          candidate.error = error.description
          candidate.evaluationMS = elapsedMS(since: begin)
          sheet.failure(index, error: error.description)
          report.candidates.append(candidate)
          continue
        }
        candidate.evaluationMS = elapsedMS(since: begin)
        candidate.evaluatedNodes = model.evaluatedNodes
        candidate.reusedProjections = model.reusedProjections
        candidate.measurements = .init(model)
        if let end = candidate.measurements?.strandEndMM {
          sheet.markEnd(end, at: index)
        }
        let mesh = try DrawMesh(model: model, device: renderer.device)
        for (angle, view) in views.enumerated() {
          let name = String(format: "%02d-%02d.png", index + 1, angle + 1)
          let tip = view.overlay.flatMap { overlay in
            model.strandEnd.map(overlay.reference.project)
          }
          if pending == limit {
            try await writes.next()
            pending -= 1
          }
          let image = try await view.image(mesh, renderer: renderer)
          sheet.draw(image, at: index, view: angle, end: tip)
          let output = directory.appendingPathComponent(name)
          writes.addTask { try Renderer.savePNG(image, to: output) }
          pending += 1
          candidate.images.append(.init(view: view.settings.label, image: name, strandEndPX: tip))
        }
        report.candidates.append(candidate)
      }
      if report.succeeded {
        let image = try sheet.image()
        let output = directory.appendingPathComponent("comparison.png")
        writes.addTask { try Renderer.savePNG(image, to: output) }
        report.comparison = "comparison.png"
      }
      try await writes.waitForAll()
    }
    var usage = rusage()
    if getrusage(RUSAGE_SELF, &usage) == 0 { report.processPeakResidentBytes = usage.ru_maxrss }
    report.elapsedMS = elapsedMS(since: start)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted]
    try encoder.encode(report).write(
      to: directory.appendingPathComponent("manifest.json"), options: .atomic)
    saved = true
    return report
  }

}
