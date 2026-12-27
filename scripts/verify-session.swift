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

func verify() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appendingPathComponent("live model.qr")
  let image = dir.appendingPathComponent("capture.png")
  func save(_ color: String) throws {
    let code = "fn main() -> Mesh { cube(mm(100)).paint(Color(\(color))) }"
    try Data(code.utf8).write(to: file, options: .atomic)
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
    _ revision: Int, expectedChannel: Int?, camera: String = "current",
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
    guard reply.session == active.session, reply.revision == revision else {
      throw Failure("Wrong session or revision: \(String(decoding: bytes, as: UTF8.self))")
    }
    guard let channel = expectedChannel else {
      guard reply.image == nil, reply.displayedRevision == revision - 1,
        reply.error?.contains(diagnostic) == true
      else {
        throw Failure("Failed revision returned a stale image or wrong diagnostic")
      }
      print("r\(revision) diagnostic, no image")
      return
    }
    if detail && reply.frameMM != [0, 0, 0, 120] { throw Failure("Wrong capture frame") }
    if let reference {
      guard reply.reference == reference, reply.opacity == opacity, let mapping = reply.mapping,
        mapping.direction == (reference == "front" ? [0, 0, -1] : [-1, 0, 0]),
        abs(mapping.step - 1) < 0.0001, mapping.topLeft.allSatisfy({ abs($0) < 0.001 })
      else { throw Failure("Wrong reference or pixel mapping") }
    }
    guard reply.error == nil, reply.displayedRevision == revision, reply.image == image.path,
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
      throw Failure("Stale pixel at revision \(revision): \(pixel)")
    }
    print("r\(revision) \(camera) RGBA \(pixel), \(Int(-start.timeIntervalSinceNow * 1000)) ms")
  }

  try look(1, expectedChannel: 0)
  try save("0,0,1")
  try look(2, expectedChannel: 2)
  let current = try Data(contentsOf: image)
  try look(2, expectedChannel: 2, camera: "front")
  guard try Data(contentsOf: image) != current else { throw Failure("Preset had no effect") }
  try look(2, expectedChannel: 2)
  let previous = try Data(contentsOf: image)
  guard previous == current else { throw Failure("Preset changed the viewer camera") }
  try Data("fn main() -> Mesh { 1 }".utf8).write(to: file, options: .atomic)
  try look(3, expectedChannel: nil)
  guard try Data(contentsOf: image) == previous else {
    throw Failure("Overwrote PNG after failure")
  }
  try save("0,1,0")
  try look(4, expectedChannel: 1)
  for i in 0..<6 {
    try save(i.isMultiple(of: 2) ? "1,0,0" : "0,0,1")
    try look(5 + i, expectedChannel: i.isMultiple(of: 2) ? 0 : 2)
  }

  let selection = """
    fn main() -> Mesh {
        let base: Mesh = sphere(mm(50)).paint(Color(0,0,1))
        let cap: Selection = base.select_sphere(Vec3(0,0,mm(50)),mm(30),core:0.5)
        base.inflate(cap,mm(2)).highlight(cap, Color(1,0,0))
    }
    """
  try Data(selection.utf8).write(to: file, options: .atomic)
  try look(11, expectedChannel: 0, camera: "front", detail: true)
  let shown = try Data(contentsOf: image)
  let wrong = selection.replacingOccurrences(of: "base.inflate", with: "sphere(mm(50)).inflate")
  try Data(wrong.utf8).write(to: file, options: .atomic)
  try look(12, expectedChannel: nil, diagnostic: "selection topology mismatch")
  guard try Data(contentsOf: image) == shown else { throw Failure("Stale selection output") }
  try Data(selection.utf8).write(to: file, options: .atomic)
  try look(13, expectedChannel: 0, camera: "front", detail: true)
  guard try Data(contentsOf: image) == shown else { throw Failure("Non-deterministic deformation") }

  // Two source cameras share one file. Swap its bytes immediately before look,
  // then break and restore it without editing the model or reopening the viewer.
  let photo = dir.appendingPathComponent("guide.png")
  try shown.write(to: photo, options: .atomic)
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
  try Data(withReference.utf8).write(to: file, options: .atomic)
  try look(14, expectedChannel: 0, reference: "front", opacity: 1)
  try look(14, expectedChannel: 1, reference: "left", opacity: 0)
  let green = try Data(contentsOf: image)
  try previous.write(to: photo, options: .atomic)
  try look(15, expectedChannel: 2, reference: "left", opacity: 1)
  try look(15, expectedChannel: 1, reference: "left", opacity: 0)
  guard try Data(contentsOf: image) == green else { throw Failure("Image changed the model") }
  try Data("invalid".utf8).write(to: photo, options: .atomic)
  try look(16, expectedChannel: nil, diagnostic: "guide.png")
  guard try Data(contentsOf: image) == green else {
    throw Failure("Stale image after reference error")
  }
  try shown.write(to: photo, options: .atomic)
  try look(17, expectedChannel: 0, reference: "front", opacity: 1)
  let same = try Data(contentsOf: image)
  let outline = try run([
    "look", file.path, "--reference", "left", "--contour", "--output", image.path,
  ])
  let reply = try JSONDecoder().decode(Result.self, from: outline)
  guard reply.reference == "left", reply.contour == true, reply.opacity == 1,
    reply.revision == 17, try Data(contentsOf: image) != same
  else { throw Failure("Missing reference contour") }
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
  func saveStrand(depth: Int, tip: Int = 160) throws {
    let code = """
      \(cameras)
      fn main() -> Mesh {
          let surface: Mesh = cube(mm(120)).translate(Vec3(0,0,-mm(60)))
          let path: Curve = front().project_curve(surface,
              [Vec2(160,80), Vec2(160,120), Vec2(\(tip),160)], offsets: [0,0,mm(\(depth))])
          path.strand([mm(14),mm(36),0], [mm(12),mm(26),0]).paint(Color(1,0,0))
      }
      """
    try Data(code.utf8).write(to: file, options: .atomic)
  }
  try saveStrand(depth: 0)
  try look(18, expectedChannel: 0, reference: "front", opacity: 0)
  try look(18, expectedChannel: 0, reference: "left", opacity: 0)
  let side = try Data(contentsOf: image)
  try saveStrand(depth: 12)
  try look(19, expectedChannel: 0, reference: "left", opacity: 0)
  let lifted = try Data(contentsOf: image)
  guard lifted != side else { throw Failure("Strand depth did not change the side view") }
  try saveStrand(depth: 12, tip: 250)
  try look(20, expectedChannel: nil, diagnostic: "control point 3 (250, 160)")
  guard try Data(contentsOf: image) == lifted else { throw Failure("Stale strand output") }
  try saveStrand(depth: 0)
  try look(21, expectedChannel: 0, reference: "left", opacity: 0)
  guard try Data(contentsOf: image) == side else { throw Failure("Strand recovery changed shape") }
}

do { try verify() } catch {
  FileHandle.standardError.write(Data("Live test failed: \(error)\n".utf8))
  exit(1)
}
