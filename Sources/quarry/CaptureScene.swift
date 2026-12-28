import CoreGraphics
import Foundation
import QuarryKit
import QuarryMetal

/// Store the actual camera once per angle, not once per candidate.
struct CaptureSettings: Codable, Sendable {
  let camera: ViewAngle
  let width, height: Int
  let frameMM: DetailFrame?
  let reference: String?
  let opacity: Float?
  let contour: Bool?
  let mapping: ReferenceMapping?
  let targetMM: SIMD3<Float>
  let distanceMM, yaw, pitch: Float
  let orthographic, grid: Bool

  var label: String { reference ?? camera.rawValue }
}

struct CaptureView {
  let camera: Camera
  let overlay: Overlay?
  let settings: CaptureSettings

  @MainActor func image(_ mesh: DrawMesh, renderer: Renderer) async throws -> CGImage {
    try await renderer.capture(
      mesh, camera: camera, width: settings.width, height: settings.height,
      showGrid: settings.grid, overlay: overlay)
  }
}

/// Snapshot of the viewer at a single revision. Presets modify copies. In
/// particular, no candidate is ever framed using its own bounding box.
@MainActor struct CaptureScene {
  let renderer: Renderer
  let model: Model
  let viewportCamera: Camera?
  let plates: [Overlay]
  let current: Overlay?
  let width, height: Int
  let grid: Bool

  static func standalone(_ model: Model, requests: [LookRequest]) throws -> Self {
    guard !requests.isEmpty else { throw Diagnostic("No views requested") }
    // Load only the requested textures. Each view chooses its own framing.
    let fallback =
      requests.contains { $0.camera == .current && $0.reference == nil }
      ? model.references.first?.name : nil
    let names = Set(requests.compactMap(\.reference))
    for name in names { _ = try model.references.named(name) }
    let renderer = try Renderer()
    var plates: [Overlay] = []
    for ref in model.references where ref.name == fallback || names.contains(ref.name) {
      plates.append(try Overlay(ref, device: renderer.device, reusing: plates))
    }
    let current = plates.first { $0.reference.name == fallback }
    return Self(
      renderer: renderer, model: model, viewportCamera: nil, plates: plates,
      current: current, width: 1024, height: 768, grid: false)
  }

  func prepare(_ request: LookRequest) throws -> CaptureView {
    try request.validateCamera()
    if let path = request.outputPath {
      try model.references.validateOutput(URL(fileURLWithPath: path))
    }
    let useCurrent = request.camera == .current && request.reference == nil
    var overlay = useCurrent ? current : nil
    if let name = request.reference {
      _ = try model.references.named(name)
      guard let plate = plates.first(where: { $0.reference.name == name }) else {
        throw Diagnostic("No texture for reference '\(name)'")
      }
      overlay = plate
    }
    if request.opacity != nil || request.contour != nil {
      guard overlay != nil else { throw Diagnostic("--opacity requires an active reference") }
      overlay?.opacity = request.opacity ?? (request.contour == true ? 1 : Overlay.defaultOpacity)
      overlay?.contour = request.contour == true
    }
    let fixed = viewportCamera == nil || request.reference != nil ? overlay?.reference : nil
    let (w, h) = try request.dimensions(
      defaultWidth: fixed?.image.width ?? width,
      defaultHeight: fixed?.image.height ?? height)
    guard (1...8192).contains(w), (1...8192).contains(h), w * h <= 16_777_216 else {
      throw Diagnostic("Image dimensions must be 1...8192, up to 16 megapixels")
    }
    let aspect = Float(w) / Float(h)
    var pose = viewportCamera ?? Camera()
    if let fixed {
      pose.frameReference(fixed, aspect: aspect)
    } else if viewportCamera == nil {
      if request.frameMM == nil {
        pose.frame(model.bounds, aspect: aspect, padding: 1.08)
      } else {
        pose.yaw = 0
        pose.pitch = 0
      }
    }
    if request.camera != .current {
      pose.orthographic = true
      pose.yaw = request.camera == .right ? .pi / 2 : 0
      pose.pitch = request.camera == .top ? .pi / 2 : 0
    }
    if let frame = request.frameMM { pose.frameDetail(frame) }
    let settings = CaptureSettings(
      camera: request.camera, width: w, height: h, frameMM: request.frameMM,
      reference: overlay?.reference.name, opacity: overlay?.opacity, contour: overlay?.contour,
      mapping: try overlay?.mapping(camera: pose, width: w, height: h),
      targetMM: pose.target * 1000, distanceMM: pose.distance * 1000,
      yaw: pose.yaw, pitch: pose.pitch, orthographic: pose.orthographic,
      grid: request.grid ?? (useCurrent && grid))
    return CaptureView(camera: pose, overlay: overlay, settings: settings)
  }
}
