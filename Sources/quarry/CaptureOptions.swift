import Foundation
import QuarryKit

extension Quarry {
  /// Share framing, reference calibration and overlay settings. A viewer uses
  /// its drawable size. Captures and each variant view may override size and camera.
  static func options(_ command: String, file: URL, args: ArraySlice<String>) throws -> LookRequest
  {
    var request = LookRequest(file: file)
    var options = args
    while let flag = options.popFirst() {
      if flag == "--contour" {
        request.contour = true
        continue
      }
      guard let value = options.popFirst() else { throw Diagnostic(usage) }
      switch flag {
      case "--frame-mm": request.frameMM = try DetailFrame(value)
      case "--width" where command != "view": request.width = Int(value) ?? 0
      case "--height" where command != "view": request.height = Int(value) ?? 0
      case "--reference": request.reference = value
      case "--opacity":
        guard let amount = Float(value), (0...1).contains(amount) else {
          throw Diagnostic("Expected --opacity in 0...1")
        }
        request.opacity = amount
      case "--grid" where command != "view":
        guard value == "on" || value == "off" else { throw Diagnostic("Expected --grid on or off") }
        request.grid = value == "on"
      case "--camera" where command != "view":
        guard let angle = ViewAngle(rawValue: value) else { throw Diagnostic(usage) }
        request.camera = angle
      case "--output" where command != "view":
        let url = URL(fileURLWithPath: value).standardizedFileURL
        guard url.pathExtension.lowercased() == "png",
          url.resolvingSymlinksInPath().path != request.file
        else { throw Diagnostic("Specify a separate PNG file with --output") }
        request.outputPath = url.path
      default: throw Diagnostic(usage)
      }
    }
    if request.contour == true, request.opacity == nil { request.opacity = 1 }
    try request.validateCamera()
    return request
  }
}

extension LookRequest {
  func validateCamera() throws {
    if camera != .current && (reference != nil || opacity != nil || contour == true) {
      throw Diagnostic("A reference fixes the view direction. Omit --camera or use current.")
    }
  }

  func validateOverlay(active: Bool) throws {
    if !active, contour == true || opacity != nil {
      let option = contour == true ? "--contour" : "--opacity"
      throw Diagnostic("\(option) requires an active reference")
    }
  }

  func dimensions(defaultWidth: Int, defaultHeight: Int) throws -> (Int, Int) {
    for n in [width, height].compactMap({ $0 }) {
      guard (1...8192).contains(n) else { throw Diagnostic("Size must be in 1...8192") }
    }
    guard defaultWidth > 0, defaultHeight > 0 else { throw Diagnostic("Viewport has no size") }
    let aspect = Double(defaultWidth) / Double(defaultHeight)
    let w = width ?? height.map { max(1, Int((Double($0) * aspect).rounded())) } ?? defaultWidth
    let h = height ?? width.map { max(1, Int((Double($0) / aspect).rounded())) } ?? defaultHeight
    return (w, h)
  }
}
