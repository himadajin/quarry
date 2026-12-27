import Foundation
import Metal
import XCTest

@testable import QuarryKit
@testable import QuarryMetal

final class CurveTests: XCTestCase {
  private let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  @MainActor func testPerspectiveShadingSurvivesUniformRescaling() async throws {
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("A Metal device is required") }
    let file = root.appendingPathComponent("examples/curve.qr")
    let source = try String(contentsOf: file, encoding: .utf8)
    let renderer = try Renderer()
    func capture(_ code: String) throws -> [UInt8] {
      let model = try Model(Data(code.utf8))
      let mesh = try DrawMesh(model: model, device: renderer.device)
      var camera = Camera()
      camera.frame(mesh.bounds, aspect: 1, padding: 1.08)
      let image = try renderer.capture(mesh, camera: camera, width: 512, height: 512)
      return Array(try XCTUnwrap(image.dataProvider?.data) as Data)
    }
    // The camera moves ten times farther away. Clip-space w changes but
    // projected shape and interpolation over the strand should be unchanged.
    let small = try capture(source)
    let large = try capture(source.replacingOccurrences(of: "mm(", with: "cm("))
    var pixels = 0
    var error = 0
    for i in stride(from: 0, to: small.count, by: 4) where small[i] > 110 && large[i] > 110 {
      pixels += 1
      for channel in i..<(i + 3) {
        error += abs(Int(small[channel]) - Int(large[channel]))
      }
    }
    XCTAssertGreaterThan(pixels, 1000)
    XCTAssertLessThan(Double(error) / Double(3 * pixels), 1)
  }

  // Exercise the actual Lily program, the C bridge, the camera and the final
  // Metal image. The framing is fixed in world space across all three edits.
  @MainActor func testFringeTipInCroppedCaptures() async throws {
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("A Metal device is required") }
    let file = root.appendingPathComponent("examples/lily-fringe.qr")
    var source = try String(contentsOf: file, encoding: .utf8)
    for view in ["front", "left", "right"] {
      let path = "../local/lily-references/image-\(view).png"
      if !FileManager.default.fileExists(
        atPath: file.deletingLastPathComponent().appendingPathComponent(path).path)
      {
        // Only the calibration is used for model-only captures. Keep this
        // check runnable without Lily's private textures or model.
        source = source.replacingOccurrences(of: path, with: "scout-front.png")
      }
    }
    let renderer = try Renderer()
    let n = 384
    let frame = try DetailFrame("-83.714,1423.8,81.632,42")
    let base = try Model(Data(source.utf8), file: file)
    let batch = try VariantBatch(model: base, parameter: "tipDepth")
    for (depth, sideX) in [(-10, Float(490.12)), (0, 482.46), (10, 474.80)] {
      let code = source.replacingOccurrences(
        of: "fn main(tipDepth: Float = mm(0))", with: "fn main(tipDepth: Float = mm(\(depth)))")
      let independent = try Model(Data(code.utf8), file: file)
      let model = try await batch.evaluate(Double(depth) / 1000)
      XCTAssertEqual(model.reusedProjections, depth == -10 ? 0 : 1)
      XCTAssertEqual(model.strandEnd, independent.strandEnd)
      XCTAssertTrue(model.references[0].image === base.references[0].image)
      XCTAssertFalse(model.imported)
      let mesh = try DrawMesh(model: model, device: renderer.device)
      let control = try DrawMesh(model: independent, device: renderer.device)
      for (name, pixel) in [("front", SIMD2<Float>(480, 234)), ("left", SIMD2(sideX, 253.20))] {
        let ref = try model.references.named(name)
        var camera = Camera()
        camera.frameReference(ref, aspect: 1)
        camera.frameDetail(frame)
        let map = try camera.mapping(ref, size: SIMD2(repeating: Float(n)))
        let measured = ref.project(try XCTUnwrap(model.strandEnd))
        XCTAssertEqual(measured.x, pixel.x, accuracy: 0.005)
        XCTAssertEqual(measured.y, pixel.y, accuracy: 0.005)
        let expected = map.screen(at: pixel)
        let image = try renderer.capture(mesh, camera: camera, width: n, height: n)
        let bytes = try XCTUnwrap(image.dataProvider?.data) as Data
        let single = try renderer.capture(control, camera: camera, width: n, height: n)
        XCTAssertEqual(bytes, try XCTUnwrap(single.dataProvider?.data) as Data)
        // The light strand is the only bright object. Allow for partial
        // coverage at its sharp end, which can be narrower than a pixel.
        var bottom = -1
        var nearest = Float.infinity
        for y in (0..<n).reversed() {
          for x in 0..<n where bytes[y * image.bytesPerRow + 4 * x] > 105 {
            bottom = y
            let delta = SIMD2(Float(x) + 0.5, Float(y) + 0.5) - expected
            nearest = min(nearest, max(abs(delta.x), abs(delta.y)))
          }
          if bottom >= 0 { break }
        }
        XCTAssertLessThan(
          nearest, 4, "\(name) at \(depth) mm, expected \(expected), last row \(bottom)")
      }
    }
  }
}
