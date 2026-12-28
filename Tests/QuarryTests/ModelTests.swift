import Foundation
import QuarryKit
import XCTest

final class ModelTests: XCTestCase {
  func testBridge() throws {
    let cube = try Model(Data("fn main() -> Mesh { cube(mm(100)) }".utf8))
    XCTAssertEqual(cube.bounds.size, SIMD3<Float>(repeating: 0.1))
    XCTAssertEqual(cube.bounds.center, .zero)
    XCTAssertEqual(cube.triangleCount, 12)
    cube.withBuffers { vertices, indices in
      XCTAssertEqual(vertices.count, 24 * 36)
      XCTAssertEqual(indices.count, 36 * 4)
      XCTAssertEqual(vertices.load(as: Float.self), -0.05)
      XCTAssertEqual(indices.load(as: UInt32.self), 0)
    }
  }

  func testCheckOnlyAndFailures() throws {
    let invalidSize = Data("fn main() -> Mesh { cube(-2) }".utf8)
    try Model.check(invalidSize)
    XCTAssertThrowsError(try Model(invalidSize))
    for bad in [Data(), Data([255]), Data("fn main() -> Mesh { 1 }".utf8)] {
      XCTAssertThrowsError(try Model.check(bad)) { error in
        XCTAssertTrue(String(describing: error).hasPrefix("1:"))
      }
    }
  }
}
