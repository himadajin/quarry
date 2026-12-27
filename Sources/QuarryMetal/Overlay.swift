import Foundation
import Metal
import QuarryKit

/// Share textures across edits and across multiple calibrations of one image.
public struct Overlay {
  public static let defaultOpacity: Float = 0.45
  public let reference: Reference
  public var opacity: Float = defaultOpacity
  public var contour = false
  let texture: MTLTexture

  public init(_ reference: Reference, device: MTLDevice, reusing previous: [Overlay] = []) throws {
    self.reference = reference
    let source = reference.image
    if let match = previous.first(where: {
      $0.reference.image === source && $0.texture.device === device
    }) {
      texture = match.texture
      return
    }
    // The source bytes are premultiplied in sRGB. Undo premultiplication in
    // the fragment shader before conversion to the linear blending space.
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .rgba8Unorm, width: source.width, height: source.height, mipmapped: false)
    descriptor.usage = .shaderRead
    guard let target = device.makeTexture(descriptor: descriptor) else {
      throw Diagnostic("Could not allocate Metal texture for '\(reference.name)'")
    }
    source.pixels.withUnsafeBytes { bytes in
      target.replace(
        region: MTLRegionMake2D(0, 0, source.width, source.height), mipmapLevel: 0,
        withBytes: bytes.baseAddress!, bytesPerRow: source.width * 4)
    }
    texture = target
  }

  public func mapping(camera: Camera, width: Int, height: Int) throws -> ReferenceMapping {
    guard (0...1).contains(opacity) else { throw Diagnostic("Expected --opacity in 0...1") }
    return try camera.mapping(reference, size: SIMD2(Float(width), Float(height)))
  }
}
