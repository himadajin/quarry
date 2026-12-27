import Foundation
import Metal
import QuarryKit
import simd

// Shader parameters use only 16-byte columns to match the Metal layout.
private struct Frame {
  var viewProjection: simd_float4x4
  var lightProjection: simd_float4x4
  var eye, forward, right, up, light, floor, grid: SIMD4<Float>

  init(camera: Camera, aspect: Float, bounds: Bounds, showGrid: Bool) {
    viewProjection = camera.viewProjection(aspect: aspect, bounds: bounds)
    let radius = max(1e-6, length(bounds.size) / 2)
    let center = bounds.center
    let l = normalize(SIMD3<Float>(-0.48, 0.84, 0.42))
    let r = normalize(cross(SIMD3<Float>(0, 1, 0), l)) / (radius * 1.04)
    let u = cross(l, r)
    let z = -l / (4 * radius)
    lightProjection = simd_float4x4(rows: [
      SIMD4(r, -dot(r, center)), SIMD4(u, -dot(u, center)),
      SIMD4(z, 0.5 - dot(z, center)), SIMD4(0, 0, 0, 1),
    ])
    let extent = tan(Camera.fieldOfView / 2)
    eye = SIMD4(camera.eye, camera.orthographic ? camera.distance : 0)
    forward = SIMD4(camera.forward, 0)
    right = SIMD4(camera.right * (extent * aspect), 0)
    up = SIMD4(camera.up * extent, 0)
    light = SIMD4(l, 0)
    floor = SIMD4(center.x, bounds.minimum.y, center.z, radius)
    let spacing = pow(Float(10), floorf(log10(camera.distance * 0.09)))
    grid = SIMD4(showGrid ? spacing : 0, 0, 0, 0)
  }
}

/// Both the window and the PNG path use this immutable GPU snapshot.
public struct DrawMesh {
  let vertices: MTLBuffer
  let indices: MTLBuffer
  let indexCount: Int
  public let bounds: Bounds

  public init(model: Model, device: MTLDevice) throws {
    (vertices, indices) = try model.withBuffers { v, i in
      guard let vp = v.baseAddress, let ip = i.baseAddress,
        let vertices = device.makeBuffer(bytes: vp, length: v.count),
        let indices = device.makeBuffer(bytes: ip, length: i.count)
      else {
        throw Diagnostic("Could not allocate Metal mesh buffers")
      }
      return (vertices, indices)
    }
    indexCount = model.triangleCount * 3
    bounds = model.bounds
  }

  fileprivate func draw(_ encoder: MTLRenderCommandEncoder) {
    encoder.setVertexBuffer(vertices, offset: 0, index: 0)
    encoder.drawIndexedPrimitives(
      type: .triangle, indexCount: indexCount, indexType: .uint32,
      indexBuffer: indices, indexBufferOffset: 0)
  }
}

@MainActor public final class Renderer {
  public let device: MTLDevice
  public let samples: Int
  public let format: MTLPixelFormat = .bgra8Unorm_srgb
  public let depthFormat: MTLPixelFormat = .depth32Float
  private let queue: MTLCommandQueue
  private let surface, background, shadow: MTLRenderPipelineState
  private let depth: MTLDepthStencilState
  private let shadowMap: MTLTexture

  public init() throws {
    guard let gpu = MTLCreateSystemDefaultDevice(), let commands = gpu.makeCommandQueue() else {
      throw Diagnostic("No Metal device available. Run Quarry in a macOS graphics session.")
    }
    device = gpu
    queue = commands
    samples = gpu.supportsTextureSampleCount(4) ? 4 : 1
    guard let url = Bundle.module.url(forResource: "Shaders", withExtension: "metal") else {
      throw Diagnostic("Missing Metal shader resource. Rebuild Quarry with make.")
    }
    let source = try String(contentsOf: url, encoding: .utf8)
    let lib = try gpu.makeLibrary(source: source, options: nil)
    func pipeline(_ name: String, _ count: Int, _ color: MTLPixelFormat) throws
      -> MTLRenderPipelineState
    {
      let descriptor = MTLRenderPipelineDescriptor()
      descriptor.label = name
      descriptor.vertexFunction = lib.makeFunction(name: name + "Vertex")
      if color != .invalid {
        descriptor.fragmentFunction = lib.makeFunction(name: name + "Fragment")
        descriptor.colorAttachments[0].pixelFormat = color
      }
      descriptor.depthAttachmentPixelFormat = .depth32Float
      descriptor.rasterSampleCount = count
      return try gpu.makeRenderPipelineState(descriptor: descriptor)
    }
    surface = try pipeline("surface", samples, format)
    background = try pipeline("background", samples, format)
    shadow = try pipeline("shadow", 1, .invalid)

    let desc = MTLDepthStencilDescriptor()
    desc.depthCompareFunction = .less
    desc.isDepthWriteEnabled = true
    let texture = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: depthFormat, width: 1536, height: 1536, mipmapped: false)
    texture.usage = [.renderTarget, .shaderRead]
    texture.storageMode = .private
    guard let state = gpu.makeDepthStencilState(descriptor: desc),
      let map = gpu.makeTexture(descriptor: texture)
    else {
      throw Diagnostic("Could not allocate Metal depth resources")
    }
    depth = state
    shadowMap = map
  }

  /// The caller presents or reads the result after encoding. Metal retains
  /// the previous mesh until its command buffer has finished executing.
  public func encode(
    _ mesh: DrawMesh, camera: Camera, showGrid: Bool,
    pass: MTLRenderPassDescriptor
  ) throws -> MTLCommandBuffer {
    guard let target = pass.colorAttachments[0].texture, let commands = queue.makeCommandBuffer()
    else {
      throw Diagnostic("Metal framebuffer unavailable")
    }
    var frame = Frame(
      camera: camera, aspect: Float(target.width) / Float(target.height),
      bounds: mesh.bounds, showGrid: showGrid)
    let size = MemoryLayout<Frame>.stride
    let shadowPass = MTLRenderPassDescriptor()
    shadowPass.depthAttachment.texture = shadowMap
    shadowPass.depthAttachment.loadAction = .clear
    shadowPass.depthAttachment.clearDepth = 1
    shadowPass.depthAttachment.storeAction = .store
    guard let light = commands.makeRenderCommandEncoder(descriptor: shadowPass) else {
      throw Diagnostic("Could not start the Metal shadow pass")
    }
    light.setRenderPipelineState(shadow)
    light.setDepthStencilState(depth)
    light.setDepthBias(0, slopeScale: 1.5, clamp: 0.003)
    light.setVertexBytes(&frame, length: size, index: 1)
    mesh.draw(light)
    light.endEncoding()

    pass.depthAttachment.clearDepth = 1
    pass.depthAttachment.loadAction = .clear
    guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else {
      throw Diagnostic("Could not start the Metal color pass")
    }
    encoder.setFragmentBytes(&frame, length: size, index: 1)
    encoder.setFragmentTexture(shadowMap, index: 0)
    encoder.setRenderPipelineState(background)
    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    encoder.setRenderPipelineState(surface)
    encoder.setDepthStencilState(depth)
    encoder.setVertexBytes(&frame, length: size, index: 1)
    mesh.draw(encoder)
    encoder.endEncoding()
    return commands
  }
}
