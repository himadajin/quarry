import CQuarry
import Foundation
import simd

// Static glTF 2.0 preview. Resolve the scene before flattening into the renderer's
// buffers. Each part covers a primitive and carries display labels for selection.
// Multiple nodes can share a label. Node identity and hierarchy are not retained.
struct GLB {
  struct Part {
    let name: String
    let material: String?
    let vertices: Range<Int>
    let indices: Range<Int>
  }
  private struct Point: Hashable {
    let accessor: Int
    let index: Int
  }
  private(set) var drawToEdit: [UInt32] = []
  private var editCount: UInt32 = 0
  private(set) var vertices: [QrVertex] = []
  private(set) var indices: [UInt32] = []
  private(set) var parts: [Part] = []

  init(_ data: Data) throws {
    try data.withUnsafeBytes { bytes in
      guard bytes.count >= 20, bytes.word(0) == 0x4654_6c67, bytes.word(4) == 2,
        bytes.word(8) == bytes.count
      else { throw Diagnostic("Invalid GLB 2.0 header or length") }
      var cursor = 12
      func chunk(_ type: UInt32) throws -> UnsafeRawBufferPointer {
        guard bytes.count - cursor >= 8, bytes.word(cursor + 4) == type else {
          throw Diagnostic("Missing or invalid GLB chunk")
        }
        let count = Int(bytes.word(cursor))
        cursor += 8
        guard count.isMultiple(of: 4), count <= bytes.count - cursor else {
          throw Diagnostic("Invalid GLB chunk length")
        }
        defer { cursor += count }
        return UnsafeRawBufferPointer(rebasing: bytes[cursor..<(cursor + count)])
      }
      let doc: Document
      do {
        doc = try JSONDecoder().decode(Document.self, from: Data(try chunk(0x4e4f_534a)))
      } catch let error as DecodingError { throw Diagnostic("Invalid glTF JSON: \(error)") }
      let binary = try chunk(0x004e_4942)
      guard doc.asset.version == "2.0", doc.buffers.count == 1, doc.buffers[0].uri == nil,
        (binary.count - 3...binary.count).contains(doc.buffers[0].byteLength)
      else { throw Diagnostic("Expected glTF 2.0 with one embedded binary buffer") }
      if let ext = doc.extensionsRequired?.first {
        throw Diagnostic("Unsupported required glTF extension: \(ext)")
      }
      let scene = try doc.scenes.item(doc.scene ?? 0, "scene")
      var seen = Set<Int>()
      func visit(_ id: Int, _ parent: simd_float4x4, _ depth: Int) throws {
        guard depth < 128, seen.insert(id).inserted else {
          throw Diagnostic("Invalid or excessively deep glTF node tree")
        }
        let node = try doc.nodes.item(id, "node")
        let world = try parent * node.transform()
        if let index = node.mesh {
          guard node.skin == nil else { throw Diagnostic("Bake skinned meshes before previewing") }
          let mesh = try doc.meshes.item(index, "mesh")
          // One index space per node. Keep author IDs in order even when
          // primitives split across materials or the exporter reorders vertices.
          let first = vertices.count
          let exported = mesh.primitives.first?.attributes["_QUARRY_VERTEX"] != nil
          var points: [Point: UInt32] = [:]
          for primitive in mesh.primitives {
            guard (primitive.attributes["_QUARRY_VERTEX"] != nil) == exported else {
              throw Diagnostic("Inconsistent _QUARRY_VERTEX attributes in mesh")
            }
            try append(
              primitive, named: node.name ?? mesh.name ?? "Node \(id)",
              world: world, doc: doc, bytes: binary, points: &points)
          }
          if exported {
            let ids = Set(drawToEdit[first...])
            // Dense IDs need only an offset. Compact sparse IDs without
            // allocating storage proportional to an untrusted maximum ID.
            if let last = ids.max(), last >= ids.count {
              let compact = Dictionary(
                uniqueKeysWithValues: ids.sorted().enumerated().map { ($1, UInt32($0)) })
              for i in first..<vertices.count { drawToEdit[i] = compact[drawToEdit[i]]! }
            }
            for i in first..<vertices.count { drawToEdit[i] += editCount }
            editCount += UInt32(ids.count)
          }
        }
        for child in node.children ?? [] { try visit(child, world, depth + 1) }
      }
      for root in scene.nodes ?? [] { try visit(root, matrix_identity_float4x4, 0) }
      guard !indices.isEmpty else { throw Diagnostic("No triangles in GLB scene") }
    }
  }

  private mutating func append(
    _ primitive: Document.Primitive, named name: String,
    world: simd_float4x4, doc: Document,
    bytes: UnsafeRawBufferPointer, points: inout [Point: UInt32]
  ) throws {
    guard primitive.mode ?? 4 == 4, let position = primitive.attributes["POSITION"] else {
      throw Diagnostic("Expected triangle primitives with POSITION")
    }
    let pos = try doc.stream(position, vector: true)
    let normal = try primitive.attributes["NORMAL"].map { try doc.stream($0, vector: true) }
    let index = try primitive.indices.map { try doc.stream($0, vector: false) }
    let identity = try primitive.attributes["_QUARRY_VERTEX"].map {
      try doc.stream($0, vector: false, identity: true)
    }
    guard identity == nil || identity?.count == pos.count else {
      throw Diagnostic("Invalid _QUARRY_VERTEX count")
    }
    let count = index?.count ?? pos.count
    guard count.isMultiple(of: 3), normal == nil || normal?.count == pos.count,
      count <= 6_000_000 - indices.count
    else {
      throw Diagnostic("Invalid GLB primitive counts or preview budget exceeded")
    }
    let material = try primitive.material.map { try (doc.materials ?? []).item($0, "material") }
    let rgba = material?.pbrMetallicRoughness?.baseColorFactor ?? [1, 1, 1, 1]
    guard rgba.count == 4, rgba.allSatisfy({ (0...1).contains($0) }) else {
      throw Diagnostic("Invalid glTF baseColorFactor")
    }
    // Quarry's shader converts RGB to linear with pow(color, 2.2).
    let rgb = rgba.prefix(3).map { pow($0, 1 / 2.2) }
    let linear = simd_float3x3(
      columns: (world.columns.0.xyz, world.columns.1.xyz, world.columns.2.xyz))
    let determinant = linear.determinant
    guard determinant.isFinite, determinant != 0 else { throw Diagnostic("Singular GLB transform") }
    let normals = linear.inverse.transpose
    let first = vertices.count
    let start = indices.count
    func point(_ i: Int) throws -> SIMD3<Float> {
      let p = (world * SIMD4(pos.vector(bytes, i), 1)).xyz
      guard p.max().isFinite, p.min().isFinite, abs(p.x) <= 1e7, abs(p.y) <= 1e7, abs(p.z) <= 1e7
      else {
        throw Diagnostic("GLB position outside preview range")
      }
      return p
    }
    func vertex(_ p: SIMD3<Float>, _ n: SIMD3<Float>) throws -> QrVertex {
      let length = simd_length(n)
      guard length.isFinite, length > 0 else { throw Diagnostic("Invalid GLB normal") }
      let v = n / length
      return QrVertex(
        position: (p.x, p.y, p.z), normal: (v.x, v.y, v.z), color: (rgb[0], rgb[1], rgb[2]))
    }
    func emit(_ i: Int, _ v: QrVertex) throws {
      guard vertices.count < 1_000_000 else { throw Diagnostic("GLB vertex budget exceeded") }
      if let identity {
        let value = Float(bitPattern: bytes.word(identity.start + i * identity.stride))
        guard let id = UInt32(exactly: value), id < 1 << 24 else {
          throw Diagnostic("Invalid _QUARRY_VERTEX point ID")
        }
        drawToEdit.append(id)
      } else {
        // Without IDs only a shared position accessor and index establish
        // correspondence. Coincident positions can be unrelated surfaces.
        let key = Point(accessor: position, index: i)
        if let existing = points[key] {
          drawToEdit.append(existing)
        } else {
          points[key] = editCount
          drawToEdit.append(editCount)
          editCount += 1
        }
      }
      vertices.append(v)
    }
    // Draw vertices are local to a material. Only referenced elements count
    // towards bounds and budgets. Keep the original index for edit identity.
    var draw: [Int: UInt32] = [:]
    func corner(_ i: Int) throws -> Int {
      let j = index?.index(bytes, i) ?? i
      guard j < pos.count else { throw Diagnostic("GLB vertex index out of range") }
      return j
    }
    for i in stride(from: 0, to: count, by: 3) {
      let a = try corner(i)
      let b = try corner(determinant < 0 ? i + 2 : i + 1)
      let c = try corner(determinant < 0 ? i + 1 : i + 2)
      if let normal {
        for j in [a, b, c] {
          if let existing = draw[j] {
            indices.append(existing)
          } else {
            let id = UInt32(vertices.count)
            try emit(j, vertex(point(j), normals * normal.vector(bytes, j)))
            draw[j] = id
            indices.append(id)
          }
        }
      } else {
        let p = try point(a)
        let q = try point(b)
        let r = try point(c)
        let n = cross(q - p, r - p)
        if n == .zero { continue }
        for (id, x) in [(a, p), (b, q), (c, r)] {
          indices.append(UInt32(vertices.count))
          try emit(id, vertex(x, n))
        }
      }
    }
    parts.append(
      Part(
        name: name, material: material?.name, vertices: first..<vertices.count,
        indices: start..<indices.count))
  }
}

extension Array {
  fileprivate func item(_ i: Int, _ label: String) throws -> Element {
    guard indices.contains(i) else { throw Diagnostic("Invalid glTF \(label) index \(i)") }
    return self[i]
  }
}

extension SIMD4 where Scalar == Float {
  fileprivate var xyz: SIMD3<Float> { SIMD3(x, y, z) }
}

extension UnsafeRawBufferPointer {
  fileprivate func word(_ offset: Int) -> UInt32 {
    UInt32(littleEndian: loadUnaligned(fromByteOffset: offset, as: UInt32.self))
  }
}

// The constructor validates the entire accessed byte range before any reads.
private struct Stream {
  let start: Int
  let stride: Int
  let count: Int
  let size: Int

  func vector(_ bytes: UnsafeRawBufferPointer, _ i: Int) -> SIMD3<Float> {
    let offset = start + stride * i
    return SIMD3(
      Float(bitPattern: bytes.word(offset)), Float(bitPattern: bytes.word(offset + 4)),
      Float(bitPattern: bytes.word(offset + 8)))
  }

  func index(_ bytes: UnsafeRawBufferPointer, _ i: Int) -> Int {
    let offset = start + stride * i
    switch size {
    case 1: return Int(bytes[offset])
    case 2:
      return Int(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self)))
    default: return Int(bytes.word(offset))
    }
  }
}

private struct Document: Decodable {
  struct Asset: Decodable { let version: String }
  struct Buffer: Decodable {
    let byteLength: Int
    let uri: String?
  }
  struct View: Decodable {
    let buffer, byteLength: Int
    let byteOffset, byteStride: Int?
  }
  struct Accessor: Decodable {
    struct Sparse: Decodable {}
    let bufferView, componentType, count: Int
    let type: String
    let byteOffset: Int?
    let sparse: Sparse?
    let normalized: Bool?
  }
  struct Material: Decodable {
    struct PBR: Decodable { let baseColorFactor: [Float]? }
    let name: String?
    let pbrMetallicRoughness: PBR?
  }
  struct Primitive: Decodable {
    let attributes: [String: Int]
    let indices, material, mode: Int?
  }
  struct Mesh: Decodable {
    let primitives: [Primitive]
    let name: String?
  }
  struct Scene: Decodable { let nodes: [Int]? }
  struct Node: Decodable {
    let name: String?
    let mesh, skin: Int?
    let children: [Int]?
    let matrix, translation, rotation, scale: [Float]?

    func transform() throws -> simd_float4x4 {
      if let m = matrix {
        guard m.count == 16, translation == nil, rotation == nil, scale == nil,
          m[3] == 0, m[7] == 0, m[11] == 0, m[15] == 1
        else {
          throw Diagnostic("Invalid glTF node matrix")
        }
        return simd_float4x4(
          columns: (SIMD4(m[0...3]), SIMD4(m[4...7]), SIMD4(m[8...11]), SIMD4(m[12...15])))
      }
      let t = translation ?? [0, 0, 0]
      let r = rotation ?? [0, 0, 0, 1]
      let s = scale ?? [1, 1, 1]
      guard t.count == 3, r.count == 4, s.count == 3, abs(simd_length(SIMD4(r)) - 1) < 0.001 else {
        throw Diagnostic("Invalid glTF node transform")
      }
      var m = simd_float4x4(simd_quatf(vector: SIMD4(r)).normalized)
      for i in 0..<3 { m[i] *= s[i] }
      m.columns.3 = SIMD4(SIMD3(t), 1)
      return m
    }
  }
  let asset: Asset
  let extensionsRequired: [String]?
  let scene: Int?
  let scenes: [Scene]
  let nodes: [Node]
  let meshes: [Mesh]
  let materials: [Material]?
  let buffers: [Buffer]
  let bufferViews: [View]
  let accessors: [Accessor]

  func stream(_ id: Int, vector: Bool, identity: Bool = false) throws -> Stream {
    let a = try accessors.item(id, "accessor")
    let v = try bufferViews.item(a.bufferView, "bufferView")
    let size: Int
    if identity && (a.type != "SCALAR" || a.componentType != 5126) {
      throw Diagnostic("Expected Float32 _QUARRY_VERTEX point IDs")
    }
    switch (vector, a.type, a.componentType) {
    case (false, "SCALAR", 5126) where identity: size = 4
    case (true, "VEC3", 5126): size = 12
    case (false, "SCALAR", 5121): size = 1
    case (false, "SCALAR", 5123): size = 2
    case (false, "SCALAR", 5125): size = 4
    default: throw Diagnostic("Unsupported GLB accessor format")
    }
    let base = v.byteOffset ?? 0
    let offset = a.byteOffset ?? 0
    let step = v.byteStride ?? size
    let length = buffers[0].byteLength
    guard a.sparse == nil, a.normalized != true, v.buffer == 0, base >= 0, base <= length,
      v.byteLength >= size, v.byteLength <= length - base, offset >= 0,
      offset <= v.byteLength - size,
      step >= size, step <= 252, a.count > 0, a.count - 1 <= (v.byteLength - size - offset) / step
    else { throw Diagnostic("Invalid or unsupported GLB accessor \(id)") }
    return Stream(start: base + offset, stride: step, count: a.count, size: size)
  }
}
