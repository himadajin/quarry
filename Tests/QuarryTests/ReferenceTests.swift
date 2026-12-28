import CoreGraphics
import Foundation
import Metal
import XCTest
import simd

@testable import QuarryKit
@testable import QuarryMetal

private let calibrated = """
  fn references() -> [Reference] {
      let pic: Image = image("案 1.png");
      [
          pic.orthographic(Vec3(0,0,-1), Vec2(2,3.5), mm(50), name:"front"),
          orthographic_height(pic,Vec3(-1,0,0),Vec2(3,3.5),0.5,mm(150),name:"left"),
          pic.orthographic(Vec3(0,0,1), Vec2(1,2), mm(60), name:"back"),
          pic.orthographic(Vec3(1,0,0), Vec2(0,3), mm(70), name:"right"),
          pic.orthographic(Vec3(1,-2,3), Vec2(600,300), mm(0.5), name:"oblique"),
      ]
  }
  fn main() -> Mesh { cube(mm(70)).paint(Color(0,0,1)) }
  """

private struct Document {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  var file: URL { directory.appendingPathComponent("document.qr") }
  var png: URL { directory.appendingPathComponent("案 1.png") }
  init() throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data(calibrated.utf8).write(to: file)
    try save()
  }
  func clean() { try? FileManager.default.removeItem(at: directory) }

  // Intentionally asymmetric. Six columns, four rows, with a half-transparent
  // second row and an empty bottom-right quadrant.
  func save(red: UInt8 = 255) throws {
    var data = Data()
    for y in 0..<4 {
      for x in 0..<6 {
        let pixel: [UInt8]
        if y < 2 {
          let alpha: UInt8 = y == 0 ? 255 : 128
          pixel = x < 3 ? [min(alpha, red), 0, 0, alpha] : [0, alpha, 0, alpha]
        } else {
          pixel = x < 3 ? [0, 0, 255, 255] : [0, 0, 0, 0]
        }
        data.append(contentsOf: pixel)
      }
    }
    let image = try XCTUnwrap(
      CGImage(
        width: 6, height: 4, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: 24, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false,
        intent: .defaultIntent))
    try Renderer.savePNG(image, to: png)
  }
  func model() throws -> Model { try Model(Data(contentsOf: file), file: file) }
}

final class ReferenceTests: XCTestCase {
  func testCanonicalNamesResolveUnambiguously() throws {
    let doc = try Document()
    defer { doc.clean() }
    let source = calibrated.replacingOccurrences(of: "\"front\"", with: "\"が\"")
    let duplicate = source.replacingOccurrences(of: "\"left\"", with: "\"か\u{3099}\"")
    XCTAssertThrowsError(try Model(Data(duplicate.utf8), file: doc.file)) {
      XCTAssertTrue(String(describing: $0).contains("duplicate reference name"))
    }
    let distinct = source.replacingOccurrences(of: "\"left\"", with: "\"側面 A\"")
    let model = try Model(Data(distinct.utf8), file: doc.file)
    XCTAssertEqual(try model.references.named("か\u{3099}").direction, [0, 0, -1])
    XCTAssertEqual(try model.references.named("側面 A").direction, [-1, 0, 0])
  }

  func testBridgeImageReuseAndDiagnostic() throws {
    let doc = try Document()
    defer { doc.clean() }
    let model = try doc.model()
    XCTAssertFalse(model.imported)
    let refs = model.references
    XCTAssertEqual(refs.map(\.name), ["front", "left", "back", "right", "oblique"])
    XCTAssertTrue(refs.allSatisfy { $0.image === refs[0].image })
    XCTAssertEqual(refs[0].size, [6, 4])
    XCTAssertEqual(refs[1].direction, [-1, 0, 0])
    XCTAssertEqual(refs[1].scale, 0.05, accuracy: 1e-7)
    XCTAssertEqual(try refs.named("right").right, [0, 0, 1])
    XCTAssertThrowsError(try refs.named("bad"))
    XCTAssertThrowsError(try refs.validateOutput(doc.png))
    let alias = doc.directory.appendingPathComponent("alias.png")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: doc.png)
    XCTAssertThrowsError(try refs.validateOutput(alias))
    let link = doc.directory.appendingPathComponent("link.png")
    try FileManager.default.linkItem(at: doc.png, to: link)
    XCTAssertThrowsError(try refs.validateOutput(link))
    try refs.validateOutput(doc.directory.appendingPathComponent("other.png"))
    XCTAssertEqual(refs[0].image.pixels.prefix(4), Data([255, 0, 0, 255]))
    XCTAssertThrowsError(
      try ReferenceImage(file: doc.png, data: Data(contentsOf: doc.png), remainingPixels: 23))
    try Data("broken".utf8).write(to: doc.png)
    XCTAssertThrowsError(try doc.model()) {
      let message = String(describing: $0)
      XCTAssertTrue(message.contains("案 1.png") && message.hasPrefix("4:"), message)
    }
  }

  func testCameraAndInverseCropAgreeAcrossAspectsAndViews() throws {
    let doc = try Document()
    defer { doc.clean() }
    let model = try doc.model()
    for ref in model.references {
      for size: SIMD2<Float> in [[600, 400], [700, 270], [300, 720]] {
        let aspect = size.x / size.y
        var camera = Camera()
        camera.frameReference(ref, aspect: aspect)
        let fit = try camera.mapping(ref, size: size)
        let corner = fit.screen(at: .zero)
        XCTAssertGreaterThanOrEqual(corner.min(), -0.01)
        XCTAssertEqual(corner.min(), 0, accuracy: 0.01)
        for step in 0..<3 {
          if step == 1 {
            camera.pan(dx: 30, dy: -47, height: size.y)
            camera.zoom(1.25)
          } else if step == 2 {
            camera.frameDetail(try DetailFrame("15,24,8,360"))
          }
          let m = try camera.mapping(ref, size: size)
          let matrix = camera.viewProjection(aspect: aspect, bounds: model.bounds)
          let screen = SIMD2<Float>(0.4, 0.7) * size
          let uv = m.pixel(at: screen)
          XCTAssertEqual(m.screen(at: uv).x, screen.x, accuracy: 0.02)
          XCTAssertEqual(m.screen(at: uv).y, screen.y, accuracy: 0.02)
          for depth: Float in [-0.04, 0.07] {
            let point = ref.unproject(uv, depth: depth)
            let clip = matrix * SIMD4(point, 1)
            let view = SIMD2(clip.x + 1, 1 - clip.y) * 0.5 * size
            XCTAssertEqual(view.x, screen.x, accuracy: 0.05)
            XCTAssertEqual(view.y, screen.y, accuracy: 0.05)
          }
        }
        camera.orbit(dx: 10, dy: 0)
        XCTAssertThrowsError(try camera.mapping(ref, size: size))
      }
    }
    let r = model.references[0]
    let cropped = ReferenceMapping(r, topLeft: [400, 95], step: 0.2)
    XCTAssertEqual(cropped.pixel(at: [400, 695]), [480, 234])
  }

  @MainActor func testMetalOverlayOrientationAlphaAndLetterbox() async throws {
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("A Metal device is required") }
    let doc = try Document()
    defer { doc.clean() }
    let model = try doc.model()
    let renderer = try Renderer()
    let mesh = try DrawMesh(model: model, device: renderer.device)
    let r = model.references[0]
    var layer = try Overlay(r, device: renderer.device)
    let second = try Overlay(model.references[1], device: renderer.device, reusing: [layer])
    XCTAssertTrue(second.texture === layer.texture)
    var camera = Camera()
    camera.frameReference(r, aspect: 2)
    func capture(_ amount: Float?) async throws -> [UInt8] {
      layer.opacity = amount ?? 0
      let im = try await renderer.capture(
        mesh, camera: camera, width: 8, height: 4, overlay: amount == nil ? nil : layer)
      return Array(try XCTUnwrap(im.dataProvider?.data) as Data)
    }
    let solid = try await capture(nil)
    let transparent = try await capture(0)
    XCTAssertEqual(transparent, solid)
    do {
      _ = try await capture(1.1)
      XCTFail("Expected invalid overlay opacity to fail")
    } catch is Diagnostic {}
    let photo = try await capture(1)
    // BGRA output. One padding column on both sides.
    func pixel(_ p: [UInt8], _ x: Int, _ y: Int) -> [UInt8] {
      let i = 4 * (y * 8 + x)
      return Array(p[i..<(i + 4)])
    }
    XCTAssertEqual(pixel(photo, 1, 0), [0, 0, 255, 255])
    XCTAssertEqual(pixel(photo, 6, 0), [0, 255, 0, 255])
    XCTAssertEqual(pixel(photo, 1, 3), [255, 0, 0, 255])
    for (x, y) in [(0, 0), (7, 2), (5, 3)] {
      XCTAssertEqual(pixel(photo, x, y), pixel(solid, x, y))
    }
    let half = try await capture(0.5)
    let red = Int(pixel(half, 1, 0)[2])
    XCTAssertTrue((186...199).contains(red), "Blended red channel: \(red)")
    XCTAssertGreaterThan(Int(pixel(photo, 1, 1)[2]), 180)
    XCTAssertLessThan(Int(pixel(photo, 1, 1)[2]), 205)

    // The x = -35 mm side of the cube maps to (2 - 0.7) * 20 = 26.
    // It must land at exactly the same pixel with the model hidden by the image.
    layer.contour = true
    layer.opacity = 1
    let outlined = try await renderer.capture(
      mesh, camera: camera, width: 120, height: 80, overlay: layer)
    let contour = Array(try XCTUnwrap(outlined.dataProvider?.data) as Data)
    func color(_ x: Int) -> [UInt8] {
      let i = outlined.bytesPerRow * 64 + x * 4
      return Array(contour[i..<(i + 4)])
    }
    XCTAssertEqual(color(20), [255, 0, 0, 255])
    XCTAssertGreaterThan(color(26)[2], 230)
    XCTAssertEqual(color(40), [255, 0, 0, 255], "No internal triangle edges")
    XCTAssertGreaterThan(color(53)[2], 230)
  }

  func testPortableBlockout() throws {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("examples/reference.qr")
    let model = try Model(Data(contentsOf: file), file: file)
    let r = try model.references.named("front")
    XCTAssertEqual(r.size, [264, 352])
    XCTAssertEqual(r.project([0, 0.081, 0]).y, 164, accuracy: 0.001)
    XCTAssertEqual(model.bounds.minimum.y, 0, accuracy: 0.000001)
  }

  @MainActor func testImageOnlyEditReusesGeometryAndReloadsImmediately() async throws {
    let doc = try Document()
    defer { doc.clean() }
    var updates: [Update] = []
    let live = LiveSource(file: doc.file) { updates.append($0) }
    live.start()
    defer { live.stop() }
    _ = try await live.refresh()
    let a = try XCTUnwrap(updates.last).result.get()
    try doc.save(red: 42)
    _ = try await live.refresh()
    let b = try XCTUnwrap(updates.last).result.get()
    XCTAssertTrue(a.sharesGeometry(with: b))
    XCTAssertEqual(a.references[0].image.pixels.first, 255)
    XCTAssertEqual(b.references[0].image.pixels.first, 42)
    let shifted = calibrated.replacingOccurrences(of: "Vec2(2,3.5)", with: "Vec2(1,3.5)")
    try Data(shifted.utf8).write(to: doc.file, options: .atomic)
    _ = try await live.refresh()
    let c = try XCTUnwrap(updates.last).result.get()
    XCTAssertTrue(b.references[0].image === c.references[0].image)
    XCTAssertFalse(b.references[0].sameCalibration(as: c.references[0]))
    try FileManager.default.removeItem(at: doc.png)
    _ = try await live.refresh()
    XCTAssertThrowsError(try updates.last?.result.get())
    try doc.save()
    _ = try await live.refresh()
    XCTAssertEqual(try updates.last?.result.get().references[0].image.pixels.first, 255)
    XCTAssertEqual(updates.map(\.revision), [1, 2, 3, 4, 5])
  }
}
