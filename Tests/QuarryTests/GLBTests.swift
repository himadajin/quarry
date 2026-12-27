import Foundation
import XCTest
import simd

@testable import QuarryKit

// A small synthetic scene so CI doesn't need Blender or a character asset.
private func triangle(x: Float = 1, lastIndex: UInt8 = 2, cycle: Bool = false, stride: Int = 16)
  -> Data
{
  let json = """
    {"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],
     "nodes":[{"translation":[2,3,4],"children":[1]},
              {"mesh":0,"scale":[-2,1,1],"children":\(cycle ? "[0]" : "[]")}],
     "meshes":[{"primitives":[{"attributes":{"POSITION":0},"indices":1,"material":0}]}],
     "materials":[{"pbrMetallicRoughness":{"baseColorFactor":[1,0,0,1]}}],
     "buffers":[{"byteLength":51}],
     "bufferViews":[{"buffer":0,"byteLength":48,"byteStride":\(stride)},
                    {"buffer":0,"byteOffset":48,"byteLength":3}],
     "accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","byteOffset":4},
                  {"bufferView":1,"componentType":5121,"count":3,"type":"SCALAR"}]}
    """
  var text = Data(json.utf8)
  while !text.count.isMultiple(of: 4) { text.append(32) }
  var data = Data()
  func word(_ n: UInt32) {
    withUnsafeBytes(of: n.littleEndian) { data.append(contentsOf: $0) }
  }
  word(0x4654_6c67)
  word(2)
  word(UInt32(28 + text.count + 52))
  word(UInt32(text.count))
  word(0x4e4f_534a)
  data.append(text)
  word(52)
  word(0x004e_4942)
  for f: Float in [0, 0, 0, 0, 0, x, 0, 0, 0, 0, 1, 0] { word(f.bitPattern) }
  data.append(contentsOf: [0, 1, lastIndex, 0])
  return data
}

final class GLBTests: XCTestCase {
  func testHierarchicalReflectionAndFlatNormals() throws {
    let scene = try GLB(triangle())
    XCTAssertEqual(scene.vertices.count, 3)
    XCTAssertEqual(scene.vertices[0].normal.2, 1)
    XCTAssertEqual(scene.vertices[0].color.1, 0)
    let model = try Model(triangle(), file: URL(fileURLWithPath: "model.glb"))
    XCTAssertEqual(model.bounds.minimum, SIMD3(0, 3, 4))
    XCTAssertEqual(model.bounds.maximum, SIMD3(2, 4, 4))
    XCTAssertEqual(model.triangleCount, 1)
  }

  func testInvalidData() {
    for bytes in [
      Data(), triangle().dropLast(), triangle(lastIndex: 3), triangle(cycle: true),
      triangle(stride: Int.max), triangle(x: .nan),
    ] {
      XCTAssertThrowsError(try GLB(bytes))
    }
  }

  @MainActor func testReplaceAndRestoreReferencedFileWithoutEditingSource() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("main.qr")
    let asset = directory.appendingPathComponent("素体 1.glb")
    let code = #"fn main() -> Mesh { load_mesh("素体 1.glb").translate(Vec3(1,0,0)) }"#
    try Data(code.utf8).write(to: file)
    try triangle().write(to: asset)
    var results: [Update] = []
    let source = LiveSource(file: file) { results.append($0) }
    source.start()
    defer { source.stop() }
    _ = try await source.refresh()
    XCTAssertEqual(try results.last?.result.get().bounds.minimum.x, 1)
    try triangle(x: 2).write(to: asset, options: .atomic)
    _ = try await source.refresh()
    XCTAssertEqual(try results.last?.result.get().bounds.minimum.x, -1)
    try FileManager.default.removeItem(at: asset)
    _ = try await source.refresh()
    XCTAssertThrowsError(try results.last?.result.get()) { error in
      XCTAssertTrue(String(describing: error).contains("素体 1.glb"))
    }
    try triangle().write(to: asset, options: .atomic)
    _ = try await source.refresh()
    _ = try await source.refresh()
    XCTAssertEqual(try results.last?.result.get().bounds.minimum.x, 1)
    XCTAssertEqual(results.map(\.revision), [1, 2, 3, 4])
  }

  func testLocalPlainBaseAgainstBlender() throws {
    struct Reference: Decodable {
      let minimum, maximum: [Float]
      let positions: [SIMD3<Float>]
      let triangles: Int
      let materials: [String: [Float]]
    }
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let json = root.appendingPathComponent("local/plain-base.json")
    guard FileManager.default.fileExists(atPath: json.path) else {
      throw XCTSkip("Run make plain-base to compare the local Blender reference")
    }
    let original = try JSONDecoder().decode([String: Reference].self, from: Data(contentsOf: json))
    let glb = root.appendingPathComponent("local/plain-base.glb")
    let data = try Data(contentsOf: glb)
    let scene = try GLB(data)
    let grouped = Dictionary(grouping: scene.parts, by: \.name)
    XCTAssertEqual(Set(grouped.keys), Set(original.keys))
    for (name, ref) in original {
      let parts = try XCTUnwrap(grouped[name])
      XCTAssertEqual(parts.reduce(0) { $0 + $1.indices.count } / 3, ref.triangles, name)
      XCTAssertEqual(Set(parts.compactMap(\.material)), Set(ref.materials.keys), name)
      var positions = Set<SIMD3<Float>>()
      var low = SIMD3<Float>(repeating: .infinity)
      var high = -low
      for part in parts {
        let tint = try XCTUnwrap(ref.materials[part.material ?? ""])
        let rgb = scene.vertices[part.vertices.lowerBound].color
        for (i, c) in [rgb.0, rgb.1, rgb.2].enumerated() {
          XCTAssertEqual(pow(c, 2.2), tint[i], accuracy: 0.00001, name)
        }
        for v in scene.vertices[part.vertices] {
          let p = SIMD3(v.position.0, v.position.1, v.position.2)
          positions.insert(p)
          low = simd_min(low, p)
          high = simd_max(high, p)
        }
      }
      // GLB splits vertices at seams. Compare the actual points without assuming
      // that a Blender vertex index is a GLB index.
      XCTAssertTrue(positions == Set(ref.positions), "Different vertex positions in \(name)")
      for i in 0..<3 {
        XCTAssertEqual(low[i], ref.minimum[i], accuracy: 0.000001, name)
        XCTAssertEqual(high[i], ref.maximum[i], accuracy: 0.000001, name)
      }
    }
    let direct = try Model(data, file: glb)
    let file = root.appendingPathComponent("examples/plain-base.qr")
    let fromSource = try Model(Data(contentsOf: file), file: file)
    XCTAssertEqual(direct.bounds, fromSource.bounds)
    XCTAssertEqual(direct.vertexCount, fromSource.vertexCount)
    XCTAssertEqual(direct.triangleCount, fromSource.triangleCount)
  }
}
