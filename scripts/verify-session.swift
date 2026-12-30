// Run with make test-live in a macOS graphical session.
import CoreGraphics
import Foundation
import ImageIO

struct Failure: Error, CustomStringConvertible {
  let description: String
  init(_ text: String) { description = text }
}

let cli = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL

func run(_ args: [String], status: Int32 = 0) throws -> Data {
  let child = Process()
  child.executableURL = cli
  child.arguments = args
  let pipe = Pipe()
  child.standardOutput = pipe
  try child.run()
  let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
  child.waitUntilExit()
  guard child.terminationStatus == status else {
    throw Failure("Unexpected CLI status \(child.terminationStatus) for \(args)")
  }
  return bytes
}

struct Info: Decodable {
  let file: String
  let session: UUID
  let pid: Int32
}
struct Result: Decodable {
  let session: UUID
  let revision: Int
  let displayedRevision: Int
  let grid: Bool?
  let image: String?
  let error: String?
  let frameMM: [Float]?
  let reference: String?
  let opacity: Float?
  let contour: Bool?
  let mapping: Mapping?
  struct Mapping: Decodable {
    let topLeft: [Float]
    let step: Float
    let direction: [Float]
  }
}

struct Comparison: Decodable {
  let session: UUID?
  let revision, displayedRevision: Int?
  let directory: String
  let manifest: String
  let comparison: String?
  let views: [View]
  let candidates: [Candidate]
  struct View: Decodable, Equatable {
    let camera: String
    let reference: String?
    let width, height: Int
    let targetMM: [Float]
    let distanceMM, yaw, pitch: Float
    let orthographic, grid: Bool
  }
  struct Candidate: Decodable {
    let value: Double
    let images: [Image]
    let error: String?
    let reusedProjections: Int?
  }
  struct Image: Decodable {
    let view, image: String
    let strandEndPX: [Float]?
  }
  func bytes(_ candidate: Int, _ view: Int) throws -> Data {
    let name = candidates[candidate].images[view].image
    return try Data(contentsOf: URL(fileURLWithPath: directory).appendingPathComponent(name))
  }
}

func verifyCaptureOptions(file: URL, dir: URL, image: URL) throws {
  func angles(_ names: String, live: Bool = false, options: [String] = []) throws -> Comparison {
    let args =
      [
        "variants", file.path, "--param", "tipDepth", "--values", "0", "--camera", names,
        "--output", dir.path,
      ] + (live ? [] : ["--standalone"]) + options
    let report = try JSONDecoder().decode(Comparison.self, from: run(args))
    guard (report.session != nil) == live,
      report.views.count == names.split(separator: ",").count,
      report.candidates.first?.images.count == report.views.count
    else { throw Failure("Missing or unexpected views for \(names)") }
    return report
  }
  let single = try angles("front")
  let mixed = try angles("front,current")
  let reversed = try angles("current,front")
  guard single.views[0] == mixed.views[0], single.views[0] == reversed.views[1],
    mixed.views[1] == reversed.views[0], mixed.views[0].reference == nil,
    mixed.views[1].reference == "front",
    try single.bytes(0, 0) == mixed.bytes(0, 0),
    try single.bytes(0, 0) == reversed.bytes(0, 1),
    try mixed.bytes(0, 1) == reversed.bytes(0, 0)
  else { throw Failure("Adding or reordering views changed framing") }

  // Both labels read "front". Match the camera and reference by view index.
  let explicit = try JSONDecoder().decode(
    Comparison.self,
    from: run([
      "variants", file.path, "--standalone", "--param", "tipDepth", "--values", "0",
      "--camera", "front", "--reference", "front", "--output", dir.path,
    ]))
  guard explicit.views == mixed.views,
    explicit.candidates.first?.images.map(\.view) == ["front", "front"],
    try explicit.bytes(0, 0) == mixed.bytes(0, 0),
    try explicit.bytes(0, 1) == mixed.bytes(0, 1)
  else { throw Failure("Duplicate labels lost the view order or capture settings") }

  let frame = ["--frame-mm", "0,0,0,220", "--width", "320", "--height", "240"]
  let top = try angles("top", options: frame)
  let live = try angles("top", live: true, options: frame)
  let grid = try angles("top", options: frame + ["--grid", "on"])
  let liveGrid = try angles("top", live: true, options: frame + ["--grid", "on"])
  guard top.views == live.views, !top.views[0].grid, grid.views[0].grid,
    grid.views == liveGrid.views, try top.bytes(0, 0) == live.bytes(0, 0),
    try grid.bytes(0, 0) == liveGrid.bytes(0, 0), try top.bytes(0, 0) != grid.bytes(0, 0)
  else { throw Failure("Grid differs between live and standalone top views") }

  let aliases = dir.appendingPathComponent("aliases")
  try FileManager.default.createDirectory(at: aliases, withIntermediateDirectories: false)
  let link = aliases.appendingPathComponent("link.qr")
  try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
  try Data(contentsOf: image).write(to: aliases.appendingPathComponent("guide.png"))
  let output = aliases.appendingPathComponent("render.png")
  _ = try run(["render", link.path, "--output", output.path])
  guard try Data(contentsOf: output) == mixed.bytes(0, 1) else {
    throw Failure("Symlink changed the relative asset directory")
  }
  _ = try run(
    ["look", link.path, "--camera", "top", "--grid", "off", "--output", output.path] + frame)
  guard try Data(contentsOf: output) == top.bytes(0, 0) else {
    throw Failure("look and variants disagree about the same fixed view")
  }
  _ = try run(
    ["render", link.path, "--camera", "top", "--grid", "on", "--output", output.path] + frame)
  guard try Data(contentsOf: output) == grid.bytes(0, 0) else {
    throw Failure("render and variants disagree about the same grid")
  }
  let current = try run(["look", link.path, "--output", output.path])
  guard try JSONDecoder().decode(Result.self, from: current).grid == true else {
    throw Failure("Capturing a preset changed the viewport grid")
  }
  print("Verified independent views, fixed grids and relative assets through a symlink")
}

func verify() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appendingPathComponent("live model.qr")
  let image = dir.appendingPathComponent("capture.png")
  // Count only writes that change an active input. A failed update advances
  // the requested revision while the last successful model stays on screen.
  var expectedRevision = 0
  var lastSuccessfulRevision = 0
  var operation = ""
  func saveInput(_ data: Data, to url: URL, _ label: String, valid: Bool = true) throws {
    try data.write(to: url, options: .atomic)
    operation = label
    expectedRevision += 1
    if valid { lastSuccessfulRevision = expectedRevision }
  }

  func save(_ color: String) throws {
    let code = "fn main() -> Mesh { cube(mm(100)).paint(Color(\(color))) }"
    try saveInput(Data(code.utf8), to: file, "cube \(color)")
  }

  try save("1,0,0")
  let viewer = Process()
  viewer.executableURL = cli
  viewer.arguments = ["view", file.path]
  try viewer.run()
  defer {
    if viewer.isRunning { viewer.terminate() }
    viewer.waitUntilExit()
  }

  // Wait for startup only. Never sleep between saving a file and requesting it.
  let deadline = Date().addingTimeInterval(15)
  var active: Info?
  while active == nil, viewer.isRunning, Date() < deadline {
    let list = try JSONDecoder().decode([Info].self, from: run(["sessions"]))
    active = list.first {
      $0.pid == viewer.processIdentifier && $0.file == file.resolvingSymlinksInPath().path
    }
    if active == nil { Thread.sleep(forTimeInterval: 0.05) }
  }
  guard let active else { throw Failure("Viewer did not register a session") }

  func look(
    expectedChannel: Int?, camera: String = "current",
    detail: Bool = false, diagnostic: String = "expected Mesh",
    reference: String? = nil, opacity: Float? = nil
  ) throws {
    let start = Date()
    let bytes = try run(
      [
        "look", file.path, "--camera", camera, "--width", "320",
        "--height", "240", "--output", image.path,
      ] + (detail ? ["--frame-mm", "0,0,0,120"] : [])
        + (reference.map { ["--reference", $0] } ?? [])
        + (opacity.map { ["--opacity", String($0)] } ?? []),
      status: expectedChannel == nil ? 1 : 0)
    let reply = try JSONDecoder().decode(Result.self, from: bytes)
    guard reply.session == active.session, reply.revision == expectedRevision,
      reply.displayedRevision == lastSuccessfulRevision
    else {
      throw Failure(
        "\(operation) expected r\(expectedRevision) displaying r\(lastSuccessfulRevision), got \(String(decoding: bytes, as: UTF8.self))"
      )
    }
    guard let channel = expectedChannel else {
      guard reply.image == nil,
        reply.error?.contains(diagnostic) == true
      else {
        throw Failure("Failed revision returned a stale image or wrong diagnostic")
      }
      print("r\(reply.revision) \(operation), displaying r\(reply.displayedRevision), no image")
      return
    }
    if detail && reply.frameMM != [0, 0, 0, 120] { throw Failure("Wrong capture frame") }
    if let reference {
      guard reply.reference == reference, reply.opacity == opacity, let mapping = reply.mapping,
        mapping.direction == (reference == "front" ? [0, 0, -1] : [-1, 0, 0]),
        abs(mapping.step - 1) < 0.0001, mapping.topLeft.allSatisfy({ abs($0) < 0.001 })
      else { throw Failure("Wrong reference or pixel mapping") }
    }
    guard reply.error == nil, reply.image == image.path,
      let source = CGImageSourceCreateWithURL(image as CFURL, nil),
      let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil),
      decoded.width == 320, decoded.height == 240
    else { throw Failure("Missing or invalid PNG") }
    var pixel = [UInt8](repeating: 0, count: 4)
    try pixel.withUnsafeMutableBytes { buffer in
      guard
        let ctx = CGContext(
          data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
          bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { throw Failure("No pixel buffer") }
      ctx.draw(decoded, in: CGRect(x: -160, y: -120, width: 320, height: 240))
    }
    guard (0..<3).allSatisfy({ $0 == channel || Int(pixel[channel]) > Int(pixel[$0]) + 60 }) else {
      throw Failure("Stale pixel at revision \(reply.revision): \(pixel)")
    }
    print(
      "r\(reply.revision) \(operation) \(camera) RGBA \(pixel), \(Int(-start.timeIntervalSinceNow * 1000)) ms"
    )
  }

  try look(expectedChannel: 0)
  let noReference = try run(["look", file.path, "--contour"], status: 1)
  guard
    try JSONDecoder().decode(Result.self, from: noReference).error?.contains("--contour") == true
  else { throw Failure("Missing reference diagnostic did not identify --contour") }
  try save("0,0,1")
  try look(expectedChannel: 2)
  let current = try Data(contentsOf: image)
  try look(expectedChannel: 2, camera: "front")
  guard try Data(contentsOf: image) != current else { throw Failure("Preset had no effect") }
  try look(expectedChannel: 2)
  let previous = try Data(contentsOf: image)
  guard previous == current else { throw Failure("Preset changed the viewer camera") }
  try saveInput(Data("fn main() -> Mesh { 1 }".utf8), to: file, "invalid return type", valid: false)
  try look(expectedChannel: nil)
  guard try Data(contentsOf: image) == previous else {
    throw Failure("Overwrote PNG after failure")
  }
  try save("0,1,0")
  try look(expectedChannel: 1)
  for i in 0..<6 {
    try save(i.isMultiple(of: 2) ? "1,0,0" : "0,0,1")
    try look(expectedChannel: i.isMultiple(of: 2) ? 0 : 2)
  }

  let selection = """
    fn main() -> Mesh {
        let base: Mesh = sphere(mm(50)).paint(Color(0,0,1));
        let cap: Selection = base.select_sphere(Vec3(0,0,mm(50)),mm(30),core:0.5);
        base.inflate(cap,mm(2)).highlight(cap, Color(1,0,0))
    }
    """
  try saveInput(Data(selection.utf8), to: file, "selection")
  try look(expectedChannel: 0, camera: "front", detail: true)
  let shown = try Data(contentsOf: image)
  let parts = selection.components(separatedBy: "base.inflate")
  guard parts.count == 2 else { throw Failure("Expected one deformation call") }
  let wrong = parts.joined(separator: "sphere(mm(50)).inflate")
  try saveInput(Data(wrong.utf8), to: file, "mismatched selection", valid: false)
  try look(expectedChannel: nil, diagnostic: "selection topology mismatch")
  guard try Data(contentsOf: image) == shown else { throw Failure("Stale selection output") }
  try saveInput(Data(selection.utf8), to: file, "selection")
  try look(expectedChannel: 0, camera: "front", detail: true)
  guard try Data(contentsOf: image) == shown else { throw Failure("Non-deterministic deformation") }

  // Two source cameras share one file. Swap its bytes immediately before look,
  // then break and restore it without editing the model or reopening the viewer.
  let photo = dir.appendingPathComponent("guide.png")
  try shown.write(to: photo, options: .atomic)  // The document does not reference this image yet.
  let cameras = """
    fn front() -> Reference {
        orthographic(image("guide.png"), Vec3(0,0,-1), Vec2(160,120), mm(1), name:"front")
    }
    fn references() -> [Reference] {
        [front(), orthographic(image("guide.png"), Vec3(-1,0,0), Vec2(160,120), mm(1), name:"left")]
    }
    """
  let withReference = """
    \(cameras)
    fn main() -> Mesh { cube(mm(90)).paint(Color(0,1,0)) }
    """
  try saveInput(Data(withReference.utf8), to: file, "attach reference")
  try look(expectedChannel: 0, reference: "front", opacity: 1)
  try look(expectedChannel: 1, reference: "left", opacity: 0)
  let green = try Data(contentsOf: image)
  try saveInput(previous, to: photo, "replace image")
  try look(expectedChannel: 2, reference: "left", opacity: 1)
  try look(expectedChannel: 1, reference: "left", opacity: 0)
  guard try Data(contentsOf: image) == green else { throw Failure("Image changed the model") }
  try saveInput(Data("invalid".utf8), to: photo, "invalid image", valid: false)
  try look(expectedChannel: nil, diagnostic: "guide.png")
  guard try Data(contentsOf: image) == green else {
    throw Failure("Stale image after reference error")
  }
  try saveInput(shown, to: photo, "restore image")
  try look(expectedChannel: 0, reference: "front", opacity: 1)
  let same = try Data(contentsOf: image)
  let outline = try run([
    "look", file.path, "--reference", "left", "--contour", "--output", image.path,
  ])
  let reply = try JSONDecoder().decode(Result.self, from: outline)
  guard reply.reference == "left", reply.contour == true, reply.opacity == 1,
    reply.revision == expectedRevision, try Data(contentsOf: image) != same
  else { throw Failure("Missing reference contour") }
  let contourOnly = try run([
    "look", file.path, "--reference", "left", "--contour", "--opacity", "0", "--output", image.path,
  ])
  let outlineOnly = try JSONDecoder().decode(Result.self, from: contourOnly)
  guard outlineOnly.contour == true, outlineOnly.opacity == 0,
    try Data(contentsOf: image) != green
  else { throw Failure("Zero image opacity suppressed the model contour") }
  let currentView = try run([
    "look", file.path, "--width", "320", "--height", "240", "--output", image.path,
  ])
  let after = try JSONDecoder().decode(Result.self, from: currentView)
  guard after.reference == "front", after.contour == false, after.opacity == 0.45 else {
    throw Failure("Capture changed the visible reference")
  }
  let beforeError = try Data(contentsOf: image)
  let missing = try run(
    ["look", file.path, "--reference", "unknown", "--output", image.path], status: 1)
  guard
    try JSONDecoder().decode(Result.self, from: missing).error?.contains("Unknown reference")
      == true,
    try Data(contentsOf: image) == beforeError
  else { throw Failure("Invalid view fell back to a different camera") }
  let rejected = try run(
    ["look", file.path, "--reference", "front", "--output", photo.path], status: 1)
  guard try JSONDecoder().decode(Result.self, from: rejected).error?.contains("overwrite") == true,
    try Data(contentsOf: photo) == shown
  else { throw Failure("Overwrote a reference with the capture") }

  // Project the three image points onto the near face at z = 0. Only the
  // strand should be drawn. An invalid tip must not reuse the previous PNG.
  func saveStrand(depth: Int, missesSurface: Bool = false) throws {
    let tip = missesSurface ? 250 : 160
    let code = """
      \(cameras)
      fn main(tipDepth: Float=mm(\(depth)), tipU: Float=\(tip)) -> Mesh {
          let surface: Mesh = cube(mm(120)).translate(Vec3(0,0,-mm(60)));
          let path: Curve = front().project_curve(surface,
              [Vec2(160,80), Vec2(160,120), Vec2(tipU,160)], offsets: [0,0,tipDepth]);
          path.strand([mm(14),mm(36),0], [mm(12),mm(26),0]).paint(Color(1,0,0))
      }
      """
    try saveInput(
      Data(code.utf8), to: file, "strand \(depth) mm at u=\(tip)", valid: !missesSurface)
  }
  try saveStrand(depth: 0)
  try look(expectedChannel: 0, reference: "front", opacity: 0)
  try look(expectedChannel: 0, reference: "left", opacity: 0)
  let side = try Data(contentsOf: image)
  try saveStrand(depth: 12)
  try look(expectedChannel: 0, reference: "left", opacity: 0)
  let lifted = try Data(contentsOf: image)
  guard lifted != side else { throw Failure("Strand depth did not change the side view") }
  try saveStrand(depth: 12, missesSurface: true)
  try look(expectedChannel: nil, diagnostic: "control point 3 (250, 160)")
  guard try Data(contentsOf: image) == lifted else { throw Failure("Stale strand output") }
  try saveStrand(depth: 0)
  try look(expectedChannel: 0, reference: "left", opacity: 0)
  guard try Data(contentsOf: image) == side else { throw Failure("Strand recovery changed shape") }

  func compare(_ param: String, _ values: String, standalone: Bool = false, status: Int32 = 0)
    throws -> Data
  {
    try run(
      [
        "variants", file.path, "--param", param, "--values", values, "--reference", "front,left",
        "--opacity", "0", "--width", "320", "--height", "240", "--output", dir.path,
      ] + (standalone ? ["--standalone"] : []), status: status)
  }

  // Save and immediately ask once for three variants, not six look requests.
  try saveStrand(depth: 12)
  let comparisonRevision = expectedRevision
  let saved = try Data(contentsOf: file)
  let result = try JSONDecoder().decode(
    Comparison.self, from: compare("tipDepth", "-12mm,0mm,+12mm"))
  guard result.session == active.session, result.revision == comparisonRevision,
    result.displayedRevision == lastSuccessfulRevision,
    result.candidates.map(\.value) == [-0.012, 0, 0.012],
    result.candidates.map(\.reusedProjections) == [0, 1, 1],
    let sheet = result.comparison, FileManager.default.fileExists(atPath: result.manifest),
    CGImageSourceCreateWithURL(URL(fileURLWithPath: sheet) as CFURL, nil) != nil
  else { throw Failure("Wrong batch revision, order, cache or report") }
  for (i, row) in result.candidates.enumerated() {
    guard row.error == nil, row.images.map(\.view) == ["front", "left"],
      row.images[0].strandEndPX == [160, 160],
      let tipX = row.images[1].strandEndPX?.first, abs(tipX - Float(172 - 12 * i)) < 0.001
    else { throw Failure("Wrong strand endpoint in candidate \(i)") }
    for j in 0...1 {
      guard let source = try CGImageSourceCreateWithData(result.bytes(i, j) as CFData, nil),
        let png = CGImageSourceCreateImageAtIndex(source, 0, nil),
        png.width == 320, png.height == 240
      else { throw Failure("Invalid variant frame") }
    }
  }
  guard try result.bytes(1, 1) == side, try result.bytes(2, 1) == lifted else {
    throw Failure("Batch pixels differ from individual look captures")
  }
  let offline = try JSONDecoder().decode(
    Comparison.self, from: compare("tipDepth", "mm(-12),0,0.012", standalone: true))
  guard offline.session == nil, offline.revision == nil, offline.candidates.count == 3 else {
    throw Failure("Standalone comparison unexpectedly used the active session")
  }
  for i in 0..<3 {
    for j in 0..<2 {
      guard try offline.bytes(i, j) == result.bytes(i, j) else {
        throw Failure("Different live and standalone captures at (\(i), \(j))")
      }
    }
  }
  try look(expectedChannel: 0)
  let normal = try Data(contentsOf: image)
  let partial = try JSONDecoder().decode(Comparison.self, from: compare("tipU", "160,250,160"))
  guard partial.directory != result.directory, partial.revision == comparisonRevision,
    partial.displayedRevision == comparisonRevision,
    partial.candidates.count == 3,
    partial.candidates[1].error?.contains("control point 3 (250, 160)") == true,
    partial.candidates[1].images.isEmpty, try partial.bytes(0, 1) == lifted,
    try partial.bytes(2, 1) == lifted, try result.bytes(1, 1) == side
  else { throw Failure("Variant failure leaked across candidates or reports") }
  let failed = try JSONDecoder().decode(
    Comparison.self, from: compare("tipU", "250,300", status: 1))
  guard failed.comparison == nil,
    failed.candidates.allSatisfy({ $0.error != nil && $0.images.isEmpty })
  else { throw Failure("Failed comparison returned stale images") }
  try look(expectedChannel: 0)
  guard try Data(contentsOf: image) == normal, try Data(contentsOf: file) == saved else {
    throw Failure("Comparison changed the source or the visible camera and model")
  }
  try saveStrand(depth: 0, missesSurface: true)
  let failedRevision = expectedRevision
  let invalid = try JSONDecoder().decode(Result.self, from: compare("tipDepth", "0,1", status: 1))
  guard invalid.revision == failedRevision, invalid.displayedRevision == lastSuccessfulRevision,
    invalid.error?.contains("control point 3") == true
  else {
    throw Failure("Requested variants from stale base geometry")
  }
  try saveStrand(depth: 0)
  try look(expectedChannel: 0, reference: "left", opacity: 0)
  guard try Data(contentsOf: image) == side else { throw Failure("Wrong default after comparison") }
  print(
    "Compared r\(comparisonRevision), rejected r\(invalid.revision), recovered r\(expectedRevision)"
  )
  try verifyCaptureOptions(file: file, dir: dir, image: image)
}

do { try verify() } catch {
  FileHandle.standardError.write(Data("Live test failed: \(error)\n".utf8))
  exit(1)
}
