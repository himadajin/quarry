import Foundation
import XCTest
import simd

@testable import QuarryKit

final class SelectionTests: XCTestCase {
  // Keep one position per edit point. Also verify the actual stream Metal sees.
  private func positions(_ model: Model, scene: GLB) throws -> [SIMD3<Float>] {
    let ids = model.withEditIndices { Array($0) }
    guard ids == scene.drawToEdit else { throw Diagnostic("Changed vertex mapping") }
    return try model.withBuffers { vertices, indices in
      guard scene.indices.withUnsafeBytes({ $0.elementsEqual(indices) }) else {
        throw Diagnostic("Changed triangle stream")
      }
      var points = [SIMD3<Float>?](repeating: nil, count: model.editVertexCount)
      for (draw, id) in ids.enumerated() {
        func triple(_ field: Int) -> SIMD3<Float> {
          let byte = draw * 36 + field * 12
          return SIMD3(
            vertices.load(fromByteOffset: byte, as: Float.self),
            vertices.load(fromByteOffset: byte + 4, as: Float.self),
            vertices.load(fromByteOffset: byte + 8, as: Float.self))
        }
        let p = triple(0)
        let n = triple(1)
        guard abs(length(n) - 1) < 1e-5 else {
          throw Diagnostic("Invalid normal at draw vertex \(draw)")
        }
        let c = scene.vertices[draw].color
        guard triple(2) == SIMD3(c.0, c.1, c.2) else {
          throw Diagnostic("Changed material at draw vertex \(draw)")
        }
        let i = Int(id)
        if let other = points[i], other != p { throw Diagnostic("Open seam at edit point \(i)") }
        points[i] = p
      }
      return try points.map { try XCTUnwrap($0) }
    }
  }

  func testLocalCheeksJawAndChin() throws {
    try Examples.requirePlainBase()
    let file = Examples.root.appendingPathComponent("examples/plain-face.qr")
    let asset = Examples.root.appendingPathComponent("local/plain-base.glb")
    let scene = try GLB(Data(contentsOf: asset))
    let code = try String(contentsOf: file, encoding: .utf8).replacingFixture(
      "fn main(", with: "fn edit(")
    let assets = Assets(file: file)
    let original = try assets.load("../local/plain-base.glb")
    let rest = try positions(original, scene: scene)
    func run(_ args: String) throws -> [SIMD3<Float>] {
      let program = code + "\nfn main() -> Mesh { edit(\(args)) }"
      let model = try Model(Data(program.utf8), file: file, assets: assets)
      return try positions(model, scene: scene)
    }
    let identity = try run("0,1,0")
    XCTAssertTrue(identity == rest)
    let cheek = try run("mm(2.5),1,0")
    let jaw = try run("0,0.92,0")
    let chin = try run("0,1,mm(1.5)")
    let result = try run("")
    XCTAssertTrue(try positions(original, scene: scene) == rest, "Cached base was mutated")
    var protected = Set<Int>()
    for part in scene.parts where part.name != "Head" || part.material != "01a  Skin | Face" {
      for draw in part.vertices { protected.insert(Int(scene.drawToEdit[draw])) }
    }
    // Measured on this rest pose in metres. Keep the eye band and lips fixed
    // even where the cheek and jaw falloffs overlap the facial skin.
    func protectedFace(_ p: SIMD3<Float>) -> Bool {
      let eyeBand = p.y >= 1.363
      let lips = abs(p.x) <= 0.015 && (1.323...1.335).contains(p.y) && p.z > 0.078
      return eyeBand || lips
    }
    let cheekCoreDisplacement: Float = 0.0024
    let expectedCheekPeak: Float = 0.0025
    let minimumJawPeak: Float = 0.002
    let expectedChinPeak: Float = 0.0015
    let peakTolerance: Float = 0.000001
    let maximumMovedPoints = rest.count / 10
    var moved = 0
    var characterLeft = 0
    var characterRight = 0
    var peak = SIMD3<Float>.zero
    for i in rest.indices {
      let p = rest[i]
      let a = cheek[i] - p
      let b = jaw[i] - p
      let c = chin[i] - p
      if protected.contains(i) || protectedFace(p) {
        guard result[i] == p && a == .zero && b == .zero && c == .zero else {
          throw Diagnostic("Protected edit point moved: \(i) at \(p)")
        }
      }
      guard b.y == 0, b.z == 0, b.x * p.x <= 0,
        c.x == 0, c.z == 0, c.y <= 0
      else { throw Diagnostic("Incorrect jaw or chin direction") }
      if result[i] != p { moved += 1 }
      if length(a) > cheekCoreDisplacement {
        if p.x > 0 { characterLeft += 1 } else { characterRight += 1 }
        XCTAssertGreaterThan(a.x * p.x, 0)
        XCTAssertGreaterThan(a.z, 0)
      }
      peak = simd_max(peak, SIMD3(length(a), abs(b.x), abs(c.y)))
    }
    XCTAssertGreaterThan(characterLeft, 0)
    XCTAssertGreaterThan(characterRight, 0)
    XCTAssertEqual(peak.x, expectedCheekPeak, accuracy: peakTolerance)
    XCTAssertGreaterThan(peak.y, minimumJawPeak)
    XCTAssertEqual(peak.z, expectedChinPeak, accuracy: peakTolerance)
    XCTAssertLessThan(moved, maximumMovedPoints)
    let minimumAreaRatio: Float = 0.1
    var modifiedTriangles = 0
    for k in stride(from: 0, to: scene.indices.count, by: 3) {
      func edit(_ offset: Int) -> Int { Int(scene.drawToEdit[Int(scene.indices[k + offset])]) }
      let a = edit(0)
      let b = edit(1)
      let c = edit(2)
      if result[a] == rest[a] && result[b] == rest[b] && result[c] == rest[c] { continue }
      let before = cross(rest[b] - rest[a], rest[c] - rest[a])
      let after = cross(result[b] - result[a], result[c] - result[a])
      guard dot(before, after) > 0, length(after) > minimumAreaRatio * length(before) else {
        throw Diagnostic("Inverted or collapsed triangle \(k/3)")
      }
      modifiedTriangles += 1
    }
    print(
      "plain-face: \(moved)/\(rest.count) edit points, \(modifiedTriangles) triangles, peaks (mm) \(peak*1000)"
    )
  }
}
