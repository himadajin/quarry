import CQuarry
import Foundation

public struct Diagnostic: Error, CustomStringConvertible, Sendable, Equatable {
  public let description: String

  public init(_ message: String) { self.description = message }
}

public struct Bounds: Equatable, Sendable {
  public let minimum: SIMD3<Float>
  public let maximum: SIMD3<Float>
  public var center: SIMD3<Float> { (minimum + maximum) / 2 }
  public var size: SIMD3<Float> { maximum - minimum }

  public init(minimum: SIMD3<Float>, maximum: SIMD3<Float>) {
    self.minimum = minimum
    self.maximum = maximum
  }
}

// The handle owns immutable Rust storage. The only mutation is its destruction
// after the last reader, including any in-progress withBuffers call, has left.
public final class Model: Sendable {
  final class Geometry: @unchecked Sendable {
    let handle: OpaquePointer
    let mesh: QrMesh
    let imported: Bool
    init(_ handle: OpaquePointer, imported: Bool) {
      self.handle = handle
      self.imported = imported
      mesh = qr_mesh(handle)
    }
    deinit { qr_free(handle) }
  }

  let geometry: Geometry
  private var mesh: QrMesh { geometry.mesh }
  public let references: [Reference]
  public var bounds: Bounds {
    let a = mesh.minimum
    let b = mesh.maximum
    return Bounds(minimum: SIMD3(a.0, a.1, a.2), maximum: SIMD3(b.0, b.1, b.2))
  }
  public var vertexCount: Int { mesh.vertex_count }
  public var editVertexCount: Int { mesh.edit_count }
  public var triangleCount: Int { mesh.index_count / 3 }
  public var evaluatedNodes: Int { mesh.evaluated_nodes }
  public var reusedProjections: Int { mesh.reused_projections }

  public var strandEnd: SIMD3<Float>? {
    guard mesh.has_strand_end else { return nil }
    let p = mesh.strand_end
    return SIMD3(p.0, p.1, p.2)
  }

  /// True for a GLB or a .qr evaluation that loaded a mesh. The viewer uses
  /// this to open on the front when no reference or detail frame takes priority.
  public var imported: Bool { geometry.imported }
  public func sharesGeometry(with other: Model) -> Bool { geometry === other.geometry }

  public static func check(_ data: Data) throws {
    let handle = try compile(data, evaluate: false, assets: nil)
    qr_free(handle)
  }

  public convenience init(_ data: Data, file: URL? = nil) throws {
    try self.init(data, file: file, assets: file.map { Assets(file: $0) })
  }

  convenience init(_ data: Data, file: URL?, assets: Assets?) throws {
    let handle: OpaquePointer
    let imported: Bool
    if file?.pathExtension.lowercased() == "glb" {
      let scene = try GLB(data)
      var labels: [UInt8] = []
      let parts = scene.parts.map { part in
        let material = part.material ?? ""
        labels.append(contentsOf: part.name.utf8)
        labels.append(contentsOf: material.utf8)
        return QrPart(
          first: part.indices.lowerBound, count: part.indices.count,
          name_length: part.name.utf8.count, material_length: material.utf8.count)
      }
      handle = try Self.validated(
        qr_import(
          scene.vertices, scene.vertices.count, scene.indices, scene.indices.count,
          scene.drawToEdit, parts, parts.count, labels, labels.count))
      imported = true
    } else {
      handle = try Self.compile(data, evaluate: true, assets: assets)
      imported = assets?.loaded.isEmpty == false
    }
    try self.init(geometry: Geometry(handle, imported: imported), assets: assets)
  }

  init(geometry: Geometry, assets: Assets?) throws {
    self.geometry = geometry
    // Match the same canonical Unicode equality used by the viewer and CLI.
    var names = Set<String>()
    references = try (0..<qr_reference_count(geometry.handle)).map { index in
      var raw = QrReference()
      guard qr_reference(geometry.handle, index, &raw) else {
        throw Diagnostic("Invalid reference")
      }
      let reference = try Reference(raw, assets: assets)
      guard names.insert(reference.name).inserted else {
        throw Diagnostic("\(raw.line):\(raw.column): duplicate reference name '\(reference.name)'")
      }
      return reference
    }
  }

  init(variant handle: OpaquePointer?, imported: Bool, references: [Reference]) throws {
    geometry = Geometry(try Self.validated(handle), imported: imported)
    self.references = references
  }

  private static func compile(_ data: Data, evaluate: Bool, assets: Assets?) throws -> OpaquePointer
  {
    let result = withExtendedLifetime(assets) {
      data.withUnsafeBytes { bytes in
        let context = assets.map { Unmanaged.passUnretained($0).toOpaque() }
        return qr_compile(
          bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, evaluate, context
        ) { context, path in
          guard let context, let path else { return nil }
          let assets = Unmanaged<Assets>.fromOpaque(context).takeUnretainedValue()
          do { return try assets.load(String(cString: path)).geometry.handle } catch {
            assets.failure = String(describing: error)
            return nil
          }
        }
      }
    }
    return try validated(result, detail: assets?.failure)
  }

  private static func validated(_ result: OpaquePointer?, detail: String? = nil) throws
    -> OpaquePointer
  {
    guard let result else { throw Diagnostic("Could not allocate a compiler result") }
    if let error = qr_error(result) {
      let diagnostic = Diagnostic(String(cString: error) + (detail.map { " (\($0))" } ?? ""))
      qr_free(result)
      throw diagnostic
    }
    return result
  }

  /// One dense edit-point index for each draw vertex. Borrowed for this call only.
  public func withEditIndices<T>(_ body: (UnsafeBufferPointer<UInt32>) throws -> T) rethrows -> T {
    try withExtendedLifetime(self) {
      try body(UnsafeBufferPointer(start: mesh.draw_to_edit, count: mesh.vertex_count))
    }
  }

  /// Packed Float32 position, normal and RGB triples, followed by a separate
  /// UInt32 index stream. Both pointers are valid only inside this closure.
  public func withBuffers<T>(
    _ body: (UnsafeRawBufferPointer, UnsafeRawBufferPointer) throws -> T
  ) rethrows -> T {
    try withExtendedLifetime(self) {
      try body(
        UnsafeRawBufferPointer(
          start: mesh.vertices,
          count: mesh.vertex_count * MemoryLayout<QrVertex>.stride),
        UnsafeRawBufferPointer(
          start: mesh.indices,
          count: mesh.index_count * MemoryLayout<UInt32>.stride))
    }
  }

}
