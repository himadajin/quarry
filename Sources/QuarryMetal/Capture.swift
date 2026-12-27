import CoreGraphics
import Foundation
import ImageIO
import Metal
import QuarryKit
import UniformTypeIdentifiers

extension Renderer {
  public func capture(
    _ mesh: DrawMesh, camera: Camera, width: Int, height: Int,
    showGrid: Bool = false, overlay: Overlay? = nil
  ) throws -> CGImage {
    guard (1...8192).contains(width), (1...8192).contains(height),
      width * height <= 16_777_216
    else {
      throw Diagnostic("Image dimensions must be 1...8192, up to 16 megapixels")
    }
    func texture(_ format: MTLPixelFormat, count: Int, shared: Bool = false) throws -> MTLTexture {
      let desc = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: format, width: width, height: height, mipmapped: false)
      desc.storageMode = shared ? .shared : .private
      desc.usage = .renderTarget
      desc.sampleCount = count
      desc.textureType = count > 1 ? .type2DMultisample : .type2D
      guard let texture = device.makeTexture(descriptor: desc) else {
        throw Diagnostic("Could not allocate the offscreen framebuffer")
      }
      return texture
    }

    let target = try texture(format, count: 1, shared: true)
    let pass = MTLRenderPassDescriptor()
    let color = pass.colorAttachments[0]!
    color.loadAction = .clear
    if samples > 1 {
      color.texture = try texture(format, count: samples)
      color.resolveTexture = target
      color.storeAction = .multisampleResolve
    } else {
      color.texture = target
      color.storeAction = .store
    }
    pass.depthAttachment.texture = try texture(depthFormat, count: samples)
    let commands = try encode(
      mesh, camera: camera, showGrid: showGrid, overlay: overlay, pass: pass)
    commands.commit()
    commands.waitUntilCompleted()
    if let error = commands.error { throw error }

    let stride = width * 4
    var data = Data(count: height * stride)
    data.withUnsafeMutableBytes { bytes in
      target.getBytes(
        bytes.baseAddress!, bytesPerRow: stride,
        from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
    }
    let bitmap: CGBitmapInfo = [
      .byteOrder32Little,
      CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue),
    ]
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let provider = CGDataProvider(data: data as CFData),
      let image = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: stride, space: space, bitmapInfo: bitmap,
        provider: provider, decode: nil, shouldInterpolate: false,
        intent: .defaultIntent)
    else {
      throw Diagnostic("Could not create an sRGB image")
    }
    return image
  }

  public nonisolated static func savePNG(_ image: CGImage, to url: URL) throws {
    let data = NSMutableData()
    guard
      let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
    else {
      throw Diagnostic("Could not create a PNG encoder")
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw Diagnostic("PNG encoding failed") }
    try (data as Data).write(to: url, options: .atomic)
  }
}
