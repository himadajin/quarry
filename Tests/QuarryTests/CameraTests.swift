import QuarryKit
import XCTest
import simd

@testable import QuarryMetal

final class CameraTests: XCTestCase {
  let bounds = Bounds(minimum: .init(repeating: -0.05), maximum: .init(repeating: 0.05))

  func testFrameAndLiveResize() {
    for aspect: Float in [0.6, 1, 1.8] {
      var camera = Camera()
      camera.frame(bounds, aspect: aspect, padding: Camera.openingPadding)
      for ortho in [false, true] {
        camera.orthographic = ortho
        let matrix = camera.viewProjection(aspect: aspect, bounds: bounds)
        for x: Float in [-0.1, 0.1] {
          for y: Float in [-0.1, 0.1] {
            for z: Float in [-0.1, 0.1] {
              let p = matrix * SIMD4(x, y, z, 1)
              XCTAssertLessThan(abs(p.x), p.w)
              XCTAssertLessThan(abs(p.y), p.w)
              XCTAssertTrue((0...p.w).contains(p.z))
            }
          }
        }
      }
    }
  }

  func testPanOrbitZoomAndFrame() {
    var camera = Camera()
    camera.frame(bounds, aspect: 1)
    let distance = camera.distance
    camera.orbit(dx: 20, dy: 10000)
    XCTAssertEqual(length(camera.forward), 1, accuracy: 0.00001)
    XCTAssertEqual(dot(camera.up, camera.forward), 0, accuracy: 0.00001)
    camera.pan(dx: 12, dy: 100, height: 512)
    XCTAssertNotEqual(camera.target, bounds.center)
    camera.scroll(-1200, precise: true)
    XCTAssertGreaterThan(camera.distance, distance)
    XCTAssertLessThan(camera.distance, 1.3 * distance)
    camera.zoom(200)
    XCTAssertGreaterThan(camera.distance, 0)
    camera.frame(bounds, aspect: 1)
    XCTAssertEqual(camera.target, bounds.center)
    XCTAssertEqual(camera.distance, distance)
  }

  func testFixedDetailFrame() throws {
    let detail = try DetailFrame("0,1415,0,258")
    let json = try JSONEncoder().encode(detail)
    let restored = try JSONDecoder().decode(DetailFrame.self, from: json)
    XCTAssertEqual(restored, detail)
    var camera = Camera()
    camera.yaw = 0
    camera.pitch = 0
    camera.frameDetail(restored)
    XCTAssertTrue(camera.orthographic)
    let body = Bounds(minimum: [-0.7, 0, -0.2], maximum: [0.7, 1.54, 0.2])
    let matrix = camera.viewProjection(aspect: 1, bounds: body)
    let center = matrix * SIMD4<Float>(0, 1.415, 0, 1)
    // The face crop reaches 1.415 + 0.258 / 2 = 1.544 m at the top.
    let top = matrix * SIMD4<Float>(0, 1.415 + 0.258 / 2, 0.1, 1)
    XCTAssertEqual(center.y, 0, accuracy: 1e-5)
    XCTAssertEqual(top.y, 1, accuracy: 1e-5)

    camera.frameDetail(try DetailFrame("0,1415,0,40"))
    let close = camera.viewProjection(aspect: 1, bounds: body) * SIMD4<Float>(0, 1.415, 0.1, 1)
    XCTAssertTrue((0...1).contains(close.z))
    for bad in ["0,1,2", "0,,0,10", "0,1,2,0", "NaN,0,0,100", "0,0,0,inf"] {
      XCTAssertThrowsError(try DetailFrame(bad))
    }
  }

  func testDetailFrameLimitsAreInMillimeters() {
    XCTAssertNoThrow(try DetailFrame("-1e10,0,1e10,0.001"))
    XCTAssertNoThrow(try DetailFrame("0,0,0,1e10"))
    for (input, reason) in [
      ("NaN,0,0,10", "finite"), ("0,0,-1.1e10,10", "±1e10"),
      ("0,0,0,0.0009", "0.001...1e10"), ("0,0,0,1.1e10", "0.001...1e10"),
    ] {
      XCTAssertThrowsError(try DetailFrame(input)) { error in
        XCTAssertTrue(String(describing: error).contains(reason), input)
      }
    }
  }

  func testOrthoScreenPositionDoesNotDependOnDepth() {
    var camera = Camera()
    camera.yaw = 0
    camera.pitch = 0
    camera.orthographic = true
    camera.frame(bounds, aspect: 1)
    let matrix = camera.viewProjection(aspect: 1, bounds: bounds)
    let a = matrix * SIMD4<Float>(0.04, 0.01, 0.05, 1)
    let b = matrix * SIMD4<Float>(0.04, 0.01, -0.05, 1)
    XCTAssertEqual(a.x, b.x)
    XCTAssertEqual(a.y, b.y)
    XCTAssertLessThan(a.z, b.z)
  }
}
