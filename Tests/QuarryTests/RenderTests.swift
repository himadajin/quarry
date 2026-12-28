import CoreGraphics
import Foundation
import ImageIO
import Metal
import QuarryKit
import QuarryMetal
import XCTest

final class RenderTests: XCTestCase {
  @MainActor func testConcurrentCapturesKeepTheirOwnPixelsAcrossCancellation() async throws {
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("A Metal device is required") }
    let renderer = try Renderer()
    let jobs = try (0..<8).map { i in
      let rgb = i.isMultiple(of: 2) ? "1,0,0" : "0,0,1"
      let source = "fn main() -> Mesh { cube(1).paint(Color(\(rgb))) }"
      let model = try Model(Data(source.utf8))
      let mesh = try DrawMesh(model: model, device: renderer.device)
      var camera = Camera()
      camera.frameFront(model.bounds, aspect: 1)
      return Task { @MainActor in
        try await renderer.capture(mesh, camera: camera, width: 127 + i * 2, height: 101)
      }
    }
    // Cancel before the main actor starts running the queued requests.
    jobs[3].cancel()
    // Read the first frame after later commands have completed.
    for i in jobs.indices.reversed() {
      do {
        let image = try await jobs[i].value
        XCTAssertNotEqual(i, 3)
        XCTAssertEqual(image.width, 127 + i * 2)
        XCTAssertEqual(image.height, 101)
        let data = try XCTUnwrap(image.dataProvider?.data)
        let bytes = try XCTUnwrap(CFDataGetBytePtr(data))
        let center = (image.height / 2) * image.bytesPerRow + (image.width / 2) * 4
        let channel = i.isMultiple(of: 2) ? 2 : 0
        XCTAssertGreaterThan(Int(bytes[center + channel]), Int(bytes[center + 2 - channel]) + 60)
      } catch is CancellationError {
        XCTAssertEqual(i, 3)
      }
    }
  }

  @MainActor func testMetalDepthAndPNG() async throws {
    guard MTLCreateSystemDefaultDevice() != nil else {
      throw XCTSkip("A real Metal device is required for the rendering test")
    }
    let renderer = try Renderer()
    let program = """
      fn main() -> [Mesh] {
          let front: Mesh = cube(1).paint(Color(1,0,0)).translate(Vec3(0,0,1));
          let back: Mesh = cube(1).paint(Color(0,0,1)).translate(Vec3(0,0,-1));
          [front, back]
      }
      """
    let model = try Model(Data(program.utf8))
    let mesh = try DrawMesh(model: model, device: renderer.device)
    var camera = Camera()
    camera.pitch = 0
    camera.orthographic = true
    camera.frame(model.bounds, aspect: 1)
    for yaw: Float in [0, .pi] {
      camera.yaw = yaw
      let image = try await renderer.capture(mesh, camera: camera, width: 128, height: 128)
      let pixels = try XCTUnwrap(image.dataProvider?.data)
      let bytes = try XCTUnwrap(CFDataGetBytePtr(pixels))
      let center = 64 * image.bytesPerRow + 64 * 4
      // CoreGraphics layout is little-endian BGRA.
      let near = center + (yaw == 0 ? 2 : 0)
      let far = center + (yaw == 0 ? 0 : 2)
      XCTAssertGreaterThan(Int(bytes[near]), Int(bytes[far]) + 60)
      XCTAssertEqual(bytes[center + 3], 255)
      let url = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString + ".png")
      defer { try? FileManager.default.removeItem(at: url) }
      try Renderer.savePNG(image, to: url)
      let png = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
      let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(png, 0, nil))
      XCTAssertEqual(decoded.width, 128)
      XCTAssertEqual(decoded.height, 128)
    }
    do {
      _ = try await renderer.capture(mesh, camera: camera, width: 0, height: 1024)
      XCTFail("Expected invalid dimensions to fail")
    } catch is Diagnostic {}
  }
}
