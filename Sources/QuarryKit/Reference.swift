import CQuarry
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

/// A decoded, immutable source image. Rows and calibration both start at the
/// top-left of the original pixels, independent of DPI and window backing scale.
public final class ReferenceImage: Sendable {
  public let file: URL
  public let width: Int
  public let height: Int
  public let pixels: Data  // sRGB, RGBA8, premultiplied
  let encoded: Data

  init(file: URL, data: Data, remainingPixels: Int) throws {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let type = CGImageSourceGetType(source) as String?,
      type == UTType.png.identifier || type == UTType.jpeg.identifier,
      CGImageSourceGetCount(source) == 1,
      CGImageSourceGetStatus(source) == .statusComplete,
      let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let w = info[kCGImagePropertyPixelWidth] as? Int,
      let h = info[kCGImagePropertyPixelHeight] as? Int
    else { throw Diagnostic("Expected a complete PNG or JPEG reference image") }
    guard (info[kCGImagePropertyOrientation] as? Int ?? 1) == 1 else {
      throw Diagnostic("Bake the image orientation before calibrating pixel coordinates")
    }
    guard (1...8192).contains(w), (1...8192).contains(h), w * h <= 16_777_216 else {
      throw Diagnostic("Reference dimensions must be 1...8192, up to 16 megapixels")
    }
    guard w * h <= remainingPixels else {
      throw Diagnostic("Reference images exceed the 64 megapixel budget")
    }
    guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      image.width == w, image.height == h,
      let space = CGColorSpace(name: CGColorSpace.sRGB)
    else { throw Diagnostic("Could not decode reference image") }
    var rgba = Data(count: w * h * 4)
    try rgba.withUnsafeMutableBytes { bytes in
      guard
        let context = CGContext(
          data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8,
          bytesPerRow: w * 4, space: space,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            | CGBitmapInfo.byteOrder32Big.rawValue)
      else { throw Diagnostic("Could not allocate reference image") }
      context.setBlendMode(.copy)
      context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    self.file = file
    width = w
    height = h
    pixels = rgba
    encoded = data
  }
}

/// The calibrated axes come directly from the same Rust values used in .qr.
public struct Reference: Sendable {
  public let name: String
  public let image: ReferenceImage
  public let direction, right, up: SIMD3<Float>
  public let origin: SIMD2<Float>
  public let scale: Float
  public var size: SIMD2<Float> { SIMD2(Float(image.width), Float(image.height)) }

  init(_ raw: QrReference, assets: Assets?) throws {
    name = String(
      decoding: UnsafeBufferPointer(start: raw.name, count: raw.name_length), as: UTF8.self)
    let path = String(
      decoding: UnsafeBufferPointer(start: raw.path, count: raw.path_length), as: UTF8.self)
    direction = SIMD3(raw.direction.0, raw.direction.1, raw.direction.2)
    right = SIMD3(raw.right.0, raw.right.1, raw.right.2)
    up = SIMD3(raw.up.0, raw.up.1, raw.up.2)
    origin = SIMD2(raw.origin.0, raw.origin.1)
    scale = raw.scale
    do {
      guard let assets else { throw Diagnostic("A source file is required for image paths") }
      image = try assets.image(path)
      let span = SIMD2(Float(image.width), Float(image.height)) * scale
      guard span.min() >= 1e-6, span.max() <= 1e7, (abs(origin) * scale).max() <= 1e7 else {
        throw Diagnostic("Reference calibration outside preview range")
      }
    } catch {
      throw Diagnostic("\(raw.line):\(raw.column): \(path): \(error)")
    }
  }

  public func project(_ point: SIMD3<Float>) -> SIMD2<Float> {
    origin + SIMD2(dot(point, right), -dot(point, up)) / scale
  }

  public func unproject(_ pixel: SIMD2<Float>, depth: Float = 0) -> SIMD3<Float> {
    let local = (pixel - origin) * scale
    return right * local.x - up * local.y - direction * depth
  }

  public func sameCalibration(as other: Self) -> Bool {
    origin == other.origin && scale == other.scale && direction == other.direction
      && size == other.size
  }
}

/// Source pixel = topLeft + output pixel * step. Both use continuous corner
/// coordinates, so the first pixel center in a capture is (0.5, 0.5).
public struct ReferenceMapping: Codable, Sendable {
  public let topLeft: SIMD2<Float>
  public let step: Float
  public let size: SIMD2<Float>
  public let origin: SIMD2<Float>
  public let direction: SIMD3<Float>
  public let metersPerPixel: Float

  public init(_ reference: Reference, topLeft: SIMD2<Float>, step: Float) {
    self.topLeft = topLeft
    self.step = step
    size = reference.size
    origin = reference.origin
    direction = reference.direction
    metersPerPixel = reference.scale
  }

  public func pixel(at point: SIMD2<Float>) -> SIMD2<Float> { topLeft + point * step }
  public func screen(at pixel: SIMD2<Float>) -> SIMD2<Float> { (pixel - topLeft) / step }
}

extension Array where Element == Reference {
  public func named(_ name: String) throws -> Reference {
    guard let reference = first(where: { $0.name == name }) else {
      let options =
        isEmpty ? "no references defined" : "available: " + map(\.name).joined(separator: ", ")
      throw Diagnostic("Unknown reference '\(name)' (\(options))")
    }
    return reference
  }

  public func validateOutput(_ file: URL) throws {
    let output = file.standardizedFileURL.resolvingSymlinksInPath()
    // Case-insensitive volumes can resolve distinct path spellings to one file.
    let id = try? output.resourceValues(forKeys: [.fileResourceIdentifierKey])
      .fileResourceIdentifier
    for reference in self {
      let input = reference.image.file.resolvingSymlinksInPath()
      if input == output
        || (id != nil
          && id?.isEqual(
            try? input.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
          ) == true)
      {
        throw Diagnostic("Cannot overwrite a reference image with --output")
      }
    }
  }
}
