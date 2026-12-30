import Foundation
import Metal
import XCTest
import simd

@testable import QuarryKit
@testable import QuarryMetal

private typealias Point = SIMD3<Float>

private struct Triangle: Hashable {
  let a, b, c: Point
}

// Subtract the unrotated base by triangle positions, preserving multiplicity.
// Draw order and vertex indices may change when the assembly is reordered.
private func addedTriangles(in model: Model, over base: GLB) throws -> [Triangle] {
  var original: [Triangle: Int] = [:]
  func point(_ i: Int) -> Point {
    let p = base.vertices[Int(base.indices[i])].position
    return Point(p.0, p.1, p.2)
  }
  for i in stride(from: 0, to: base.indices.count, by: 3) {
    let face = Triangle(a: point(i), b: point(i + 1), c: point(i + 2))
    original[face, default: 0] += 1
  }
  var added: [Triangle] = []
  model.withBuffers { vertices, indices in
    let floats = vertices.bindMemory(to: Float.self)
    let ids = indices.bindMemory(to: UInt32.self)
    func vertex(_ i: Int) -> Point {
      let start = Int(ids[i]) * 9  // position, normal and RGB
      return Point(floats[start], floats[start + 1], floats[start + 2])
    }
    for i in stride(from: 0, to: ids.count, by: 3) {
      let face = Triangle(a: vertex(i), b: vertex(i + 1), c: vertex(i + 2))
      if let count = original[face], count > 0 {
        original[face] = count - 1
      } else {
        added.append(face)
      }
    }
  }
  guard original.values.allSatisfy({ $0 == 0 }), !added.isEmpty else {
    throw Diagnostic("Expected the unchanged base and additional bangs at turn = 0")
  }
  return added
}

// Two-sided ray/triangle intersections in the horizontal orthographic views.
private func hiddenSamples(
  _ samples: [Point], behind triangles: [Triangle], towardCamera ray: Point
) -> Set<Int> {
  let right = cross(Point(0, 1, 0), ray)
  let horizontal = samples.map { dot($0, right) }
  guard let leftEdge = horizontal.min(), let rightEdge = horizontal.max(),
    let low = samples.map(\.y).min(), let high = samples.map(\.y).max()
  else { return [] }
  var hidden = Set<Int>()
  for triangle in triangles {
    let (a, b, c) = (triangle.a, triangle.b, triangle.c)
    let bottom = min(a.y, b.y, c.y)
    let top = max(a.y, b.y, c.y)
    guard bottom <= high, top >= low else { continue }
    let x = SIMD3(dot(a, right), dot(b, right), dot(c, right))
    guard x.min() <= rightEdge, x.max() >= leftEdge else { continue }
    let ab = b - a
    let ac = c - a
    let h = cross(ray, ac)
    let det = dot(ab, h)
    guard abs(det) > 1e-12 else { continue }
    for (j, p) in samples.enumerated() where p.y >= bottom && p.y <= top {
      let u = dot(p - a, h) / det
      guard u >= 0 && u <= 1 else { continue }
      let q = cross(p - a, ab)
      let v = dot(ray, q) / det
      if v >= 0 && u + v <= 1 && dot(ac, q) / det > 0 { hidden.insert(j) }
    }
  }
  return hidden
}

final class CurveTests: XCTestCase {
  func testOnlyIntersectionsBetweenSampleAndCameraHideTheIris() {
    let iris: [Point] = [.zero, [0.9, 0.9, 0], [0, 0, 2]]
    let lock = Triangle(a: [-1, -1, 1], b: [1, -1, 1], c: [0, 1, 1])
    XCTAssertEqual(hiddenSamples(iris, behind: [lock], towardCamera: [0, 0, 1]), [0])
    XCTAssertEqual(hiddenSamples(iris, behind: [lock], towardCamera: [0, 0, -1]), [2])
    XCTAssertEqual(hiddenSamples(iris, behind: [lock], towardCamera: [1, 0, 0]), [])
    let side = Triangle(a: [1, -1, -1], b: [1, -1, 1], c: [1, 1, 0])
    XCTAssertEqual(hiddenSamples([.zero], behind: [side], towardCamera: [1, 0, 0]), [0])
  }

  func testLilyBangsLeaveTheIrisesClear() throws {
    try Examples.requireLily(withBase: true)
    let base = Examples.root.appendingPathComponent("local/lily-bangs-base.glb")
    let scene = try GLB(Data(contentsOf: base))
    let names = Set(scene.parts.map(\.name))
    XCTAssertTrue(names.isDisjoint(with: ["Hair  |  Fringe", "Hair  |  Temple locks"]))
    XCTAssertTrue(names.isSuperset(of: ["Head", "Hair  |  Side locks", "Hair  |  Ribbons"]))

    let file = Examples.root.appendingPathComponent("examples/lily-bangs.qr")
    let model = try Model(Data(contentsOf: file), file: file)
    let bangs = try addedTriangles(in: model, over: scene)
    // Seven 8-point, two 7-point and five 6-point locks, all tapered at both ends.
    // Each span has 12 steps with 16 sides. The two tips remove one quad per side.
    let spans = 7 * 7 + 2 * 6 + 5 * 5
    let expectedTriangles = (spans * 12 - 14) * 16 * 2
    guard bangs.count == expectedTriangles else {
      throw Diagnostic(
        "Expected only the 14 locks (\(expectedTriangles) triangles), found \(bangs.count)")
    }
    for (iris, profile) in [("Iris.L", "left"), ("Iris.R", "right")] {
      let eye = scene.parts.filter { $0.name == iris }.flatMap { $0.vertices }.map { id in
        let p = scene.vertices[id].position
        return Point(p.0, p.1, p.2)
      }
      XCTAssertFalse(eye.isEmpty, "Missing \(iris) samples")
      for view in ["front", profile] {
        let ref = try model.references.named(view)
        let hidden = hiddenSamples(eye, behind: bangs, towardCamera: -ref.direction)
        XCTAssertEqual(hidden.count, 0, "\(iris) in \(view), out of \(eye.count) samples")
      }
    }
  }

  func testLilyOriginalImageRegistration() throws {
    try Examples.requireLily(withBase: false)
    let file = Examples.root.appendingPathComponent("examples/lily-fringe.qr")
    let model = try Model(Data(contentsOf: file), file: file)
    for name in Examples.lilyViews {
      let ref = try model.references.named(name)
      XCTAssertEqual(ref.size, [1086, 1448], name)
      var camera = Camera()
      camera.frameReference(ref, aspect: ref.size.x / ref.size.y)
      let mapping = try camera.mapping(ref, size: ref.size)
      XCTAssertEqual(mapping.step, 1, accuracy: 0.00001, name)
      XCTAssertLessThan(length(mapping.topLeft), 0.001, name)
    }
    let front = try model.references.named("front")
    let tip = front.project(try XCTUnwrap(model.strandEnd))
    XCTAssertLessThan(length(tip - [480, 234]), 0.005)
  }

  @MainActor func testPerspectiveShadingSurvivesUniformRescaling() async throws {
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("A Metal device is required") }
    let file = Examples.root.appendingPathComponent("examples/curve.qr")
    let source = try String(contentsOf: file, encoding: .utf8)
    let renderer = try Renderer()
    func capture(_ code: String) async throws -> [UInt8] {
      let model = try Model(Data(code.utf8))
      let mesh = try DrawMesh(model: model, device: renderer.device)
      var camera = Camera()
      camera.frame(mesh.bounds, aspect: 1, padding: 1.08)
      let image = try await renderer.capture(mesh, camera: camera, width: 512, height: 512)
      return Array(try XCTUnwrap(image.dataProvider?.data) as Data)
    }
    // The camera moves ten times farther away. Clip-space w changes but
    // projected shape and interpolation over the strand should be unchanged.
    let small = try await capture(source)
    let large = try await capture(source.replacingFixture("mm(", with: "cm(", count: 17))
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

  // Model-only captures use the same bundled PNG in all environments.
  // Projection uses Lily's numeric calibration while the overlay stays off.
  @MainActor func testFringeTipInCroppedCaptures() async throws {
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("A Metal device is required") }
    let file = Examples.root.appendingPathComponent("examples/lily-fringe.qr")
    var source = try String(contentsOf: file, encoding: .utf8)
    for view in Examples.lilyViews {
      let path = "../local/lily-references/image-\(view).png"
      source = try source.replacingFixture(path, with: "scout-front.png")
    }
    let isolated = try source.replacingFixture("fn main(", with: "fn isolated(")
    let renderer = try Renderer()
    let n = 384
    let frame = try DetailFrame("-83.714,1423.8,81.632,42")
    let base = try Model(Data(source.utf8), file: file)
    let batch = try VariantBatch(model: base, parameter: "tipDepth")
    for (depth, sideX) in [(-10, Float(490.12)), (0, 482.46), (10, 474.80)] {
      let code = isolated + "\nfn main() -> Mesh { isolated(tipDepth: mm(\(depth))) }"
      let independent = try Model(Data(code.utf8), file: file)
      let model = try await batch.evaluate(Double(depth) / 1000)
      XCTAssertEqual(model.reusedProjections, depth == -10 ? 0 : 1)
      XCTAssertEqual(model.strandEnd, independent.strandEnd)
      XCTAssertFalse(model.imported)
      let mesh = try DrawMesh(model: model, device: renderer.device)
      let control = try DrawMesh(model: independent, device: renderer.device)
      for (name, pixel) in [("front", SIMD2<Float>(480, 234)), ("left", SIMD2(sideX, 253.20))] {
        let ref = try model.references.named(name)
        XCTAssertTrue(try ref.image === base.references.named(name).image)
        var camera = Camera()
        camera.frameReference(ref, aspect: 1)
        camera.frameDetail(frame)
        let map = try camera.mapping(ref, size: SIMD2(repeating: Float(n)))
        let measured = ref.project(try XCTUnwrap(model.strandEnd))
        XCTAssertEqual(measured.x, pixel.x, accuracy: 0.005)
        XCTAssertEqual(measured.y, pixel.y, accuracy: 0.005)
        let expected = map.screen(at: pixel)
        let image = try await renderer.capture(mesh, camera: camera, width: n, height: n)
        let bytes = try XCTUnwrap(image.dataProvider?.data) as Data
        let single = try await renderer.capture(control, camera: camera, width: n, height: n)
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
