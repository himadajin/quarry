import CoreGraphics
import Foundation
import ImageIO
import Metal
import QuarryKit
import UniformTypeIdentifiers

// One offscreen framebuffer per renderer, even when several clients submit
// requests. Window draws can still enqueue work on the same Metal queue.
@MainActor final class CaptureQueue {
  private var busy = false
  private var pending: [CheckedContinuation<Void, Never>] = []

  func acquire() async {
    if busy {
      await withCheckedContinuation { pending.append($0) }
    } else {
      busy = true
    }
  }

  func release() {
    if pending.isEmpty {
      busy = false
    } else {
      pending.removeFirst().resume()
    }
  }
}

extension Renderer {
  public func capture(
    _ mesh: DrawMesh, camera: Camera, width: Int, height: Int,
    showGrid: Bool = false, overlay: Overlay? = nil
  ) async throws -> CGImage {
    guard (1...8192).contains(width), (1...8192).contains(height),
      width * height <= 16_777_216
    else {
      throw Diagnostic("Image dimensions must be 1...8192, up to 16 megapixels")
    }
    await captures.acquire()
    defer { captures.release() }
    try Task.checkCancellation()
    let (commands, pixels) = try autoreleasepool {
      try encodeCapture(
        mesh, camera: camera, width: width, height: height, showGrid: showGrid, overlay: overlay)
    }
    return try await withCheckedThrowingContinuation { continuation in
      commands.addCompletedHandler { completed in
        if let error = completed.error {
          continuation.resume(throwing: error)
          return
        }
        // Leave image creation off both the main actor and Metal's completion thread.
        DispatchQueue.global(qos: .userInitiated).async {
          continuation.resume(with: Result { try autoreleasepool { try pixels.image() } })
        }
      }
      commands.commit()
    }
  }

  private func encodeCapture(
    _ mesh: DrawMesh, camera: Camera, width: Int, height: Int, showGrid: Bool, overlay: Overlay?
  ) throws -> (MTLCommandBuffer, CapturedPixels) {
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
    return (commands, CapturedPixels(target: target))
  }
}

// A unique texture per capture. The GPU is its only writer. The completion
// handler transfers it to one reader, and no later draw can reuse it.
private struct CapturedPixels: @unchecked Sendable {
  let target: MTLTexture

  func image() throws -> CGImage {
    let width = target.width
    let height = target.height
    let stride = width * 4
    guard let data = NSMutableData(length: stride * height) else {
      throw Diagnostic("Could not allocate the capture readback buffer")
    }
    target.getBytes(
      data.mutableBytes, bytesPerRow: stride,
      from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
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
}

extension Renderer {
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
