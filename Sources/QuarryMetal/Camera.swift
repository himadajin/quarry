import QuarryKit
import simd

/// Right-handed world, Y up, zero azimuth looking toward -Z.
public struct Camera: Sendable {
  public private(set) var target = SIMD3<Float>.zero
  public var yaw: Float = 0.62
  public var pitch: Float = 0.40
  public private(set) var distance: Float = 1
  public var orthographic = false
  // Leave room for the first edits to roughly double the dimensions of a
  // procedural model. Saving preserves the camera until the user requests a fit.
  public static let openingPadding: Float = 2.08
  public static let fieldOfView = Float.pi / 4
  private var fitDistance: Float = 1

  public init() {}

  var forward: SIMD3<Float> {
    -SIMD3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch))
  }
  var right: SIMD3<Float> { SIMD3(cos(yaw), 0, -sin(yaw)) }
  var up: SIMD3<Float> { cross(right, forward) }
  var eye: SIMD3<Float> { target - forward * distance }

  public mutating func frame(_ bounds: Bounds, aspect: Float, padding: Float = 1.24) {
    target = bounds.center
    let radius = max(1e-6, length(bounds.size) * 0.5)
    fitDistance = padding * radius / sin(Self.fieldOfView / 2) / min(1, max(aspect, 0.01))
    distance = fitDistance
  }

  /// Preserve the entire frontal silhouette, including wide T-poses.
  public mutating func frameFront(_ bounds: Bounds, aspect: Float) {
    target = bounds.center
    yaw = 0
    pitch = 0
    orthographic = true
    let height = max(bounds.size.y, bounds.size.x / max(0.01, aspect))
    fitDistance = max(1e-6, bounds.size.z, 1.12 * height / (2 * tan(Self.fieldOfView / 2)))
    distance = fitDistance
  }

  /// Keep the orientation, independently fix the center and vertical field.
  public mutating func frameDetail(_ detail: DetailFrame) {
    target = detail.center
    setHeight(detail.height)
  }

  private mutating func setHeight(_ height: Float) {
    orthographic = true
    fitDistance = height / (2 * tan(Self.fieldOfView / 2))
    distance = fitDistance
  }

  /// Fit the image, never the model. Letterboxing is symmetric in either axis.
  public mutating func frameReference(_ reference: Reference, aspect: Float) {
    let d = reference.direction
    yaw = atan2(-d.x, -d.z)
    pitch = atan2(-d.y, hypot(d.x, d.z))
    target = reference.unproject(reference.size / 2)
    setHeight(max(reference.size.y, reference.size.x / aspect) * reference.scale)
  }

  public func mapping(_ reference: Reference, size: SIMD2<Float>) throws -> ReferenceMapping {
    guard orthographic, length(forward - reference.direction) < 1e-5,
      length(right - reference.right) < 1e-5, size.min() > 0
    else { throw Diagnostic("Camera is not aligned with reference '\(reference.name)'") }
    let step = 2 * distance * tan(Self.fieldOfView / 2) / (size.y * reference.scale)
    let topLeft = reference.project(target) - size * (step * 0.5)
    return ReferenceMapping(reference, topLeft: topLeft, step: step)
  }

  public mutating func orbit(dx: Float, dy: Float) {
    yaw -= 0.008 * dx
    pitch = min(1.56, max(-1.56, pitch - 0.008 * dy))
  }

  public mutating func pan(dx: Float, dy: Float, height: Float) {
    let scale = 2 * distance * tan(Self.fieldOfView / 2) / max(height, 1)
    target -= (dx * right + dy * up) * scale
  }

  public mutating func scroll(_ amount: Float, precise: Bool) {
    let sensitivity: Float = precise ? 0.0016 : 0.07
    zoom(min(0.25, max(-0.25, amount * sensitivity)))
  }

  public mutating func zoom(_ delta: Float) {
    distance = min(fitDistance * 100, max(fitDistance * 0.01, distance * exp(-delta)))
  }

  func viewProjection(aspect: Float, bounds: Bounds) -> simd_float4x4 {
    let r = right
    let u = up
    let b = -forward
    let e = eye
    let view = simd_float4x4(rows: [
      SIMD4(r, -dot(r, e)), SIMD4(u, -dot(u, e)), SIMD4(b, -dot(b, e)), SIMD4(0, 0, 0, 1),
    ])
    // Metal clips z in [0,w]. Keep depth precision when units vary.
    let near = distance * 0.001
    let far = max(12 * distance, length(e - bounds.center) + length(bounds.size) * 2)
    let y = 1 / tan(Self.fieldOfView / 2)
    let x = y / aspect
    if orthographic {
      // Close inspection may put the nominal eye inside the model. The
      // orthographic depth interval must still cover the front surface.
      let near = min(near, dot(bounds.center - e, forward) - length(bounds.size) * 0.5)
      return simd_float4x4(rows: [
        SIMD4(x / distance, 0, 0, 0), SIMD4(0, y / distance, 0, 0),
        SIMD4(0, 0, 1 / (near - far), near / (near - far)), SIMD4(0, 0, 0, 1),
      ]) * view
    }
    let z = far / (near - far)
    return simd_float4x4(rows: [
      SIMD4(x, 0, 0, 0), SIMD4(0, y, 0, 0), SIMD4(0, 0, z, z * near), SIMD4(0, 0, -1, 0),
    ]) * view
  }
}
