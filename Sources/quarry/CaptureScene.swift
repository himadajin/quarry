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

  @MainActor func image(_ mesh: DrawMesh, renderer: Renderer) throws -> CGImage {
    try renderer.capture(
      mesh, camera: camera, width: settings.width, height: settings.height,
      showGrid: settings.grid, overlay: overlay)
  }
}

/// Snapshot of the viewer at a single revision. Presets modify copies. In
/// particular, no candidate is ever framed using its own bounding box.
@MainActor struct CaptureScene {
  let renderer: Renderer
  let model: Model
  let camera: Camera
  let plates: [Overlay]
  let current: Overlay?
  let width, height: Int
  let grid: Bool

  static func standalone(_ model: Model, requests: [LookRequest]) throws -> Self {
    guard let request = requests.first else { throw Diagnostic("No views requested") }
    // A standalone capture only needs the requested textures. Keep the
    // default framing independent of the order of named reference views.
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
    let width = current?.reference.image.width ?? request.width ?? 1024
    let height = current?.reference.image.height ?? request.height ?? 768
    let (w, h) = try request.dimensions(defaultWidth: width, defaultHeight: height)
    let aspect = Float(w) / Float(h)
    var camera = Camera()
    if let current {
      camera.frameReference(current.reference, aspect: aspect)
    } else if request.frameMM != nil {
      camera.yaw = 0
      camera.pitch = 0
    } else {
      camera.frame(model.bounds, aspect: aspect, padding: 1.08)
    }
    return Self(
      renderer: renderer, model: model, camera: camera, plates: plates,
      current: current, width: width, height: height, grid: false)
  }

  func prepare(_ request: LookRequest) throws -> CaptureView {
    try request.validateCamera()
    if let path = request.outputPath {
      try model.references.validateOutput(URL(fileURLWithPath: path))
    }
    var pose = camera
    var overlay = current
    if let name = request.reference {
      _ = try model.references.named(name)
      guard let plate = plates.first(where: { $0.reference.name == name }) else {
        throw Diagnostic("No texture for reference '\(name)'")
      }
      overlay = plate
    } else if request.camera != .current {
      overlay = nil
      pose.orthographic = true
      pose.yaw = request.camera == .right ? .pi / 2 : 0
      pose.pitch = request.camera == .top ? .pi / 2 : 0
    }
    if request.opacity != nil || request.contour != nil {
      guard overlay != nil else { throw Diagnostic("--opacity requires an active reference") }
      overlay?.opacity = request.opacity ?? (request.contour == true ? 1 : Overlay.defaultOpacity)
      overlay?.contour = request.contour == true
    }
    let fixed = request.reference == nil ? nil : overlay?.reference
    let (w, h) = try request.dimensions(
      defaultWidth: fixed?.image.width ?? width,
      defaultHeight: fixed?.image.height ?? height)
    guard (1...8192).contains(w), (1...8192).contains(h), w * h <= 16_777_216 else {
      throw Diagnostic("Image dimensions must be 1...8192, up to 16 megapixels")
    }
    if let fixed { pose.frameReference(fixed, aspect: Float(w) / Float(h)) }
    if let frame = request.frameMM { pose.frameDetail(frame) }
    let settings = CaptureSettings(
      camera: request.camera, width: w, height: h, frameMM: request.frameMM,
      reference: overlay?.reference.name, opacity: overlay?.opacity, contour: overlay?.contour,
      mapping: try overlay?.mapping(camera: pose, width: w, height: h),
      targetMM: pose.target * 1000, distanceMM: pose.distance * 1000,
      yaw: pose.yaw, pitch: pose.pitch, orthographic: pose.orthographic, grid: grid)
    return CaptureView(camera: pose, overlay: overlay, settings: settings)
  }
}
