import AppKit
import CoreText
import QuarryKit

/// A bounded contact sheet assembled as each Metal readback arrives. Source
/// PNGs stay unannotated. The ring marks a projected end, not a visibility test.
@MainActor final class ComparisonSheet {
  private let context: CGContext
  private let views: [CaptureSettings]
  private let columns: Int
  private let width, height, blockHeight: CGFloat
  private let rowHeights: [CGFloat]
  private let tile: CGFloat = 512
  private let gap: CGFloat = 16
  private let margin: CGFloat = 28
  private let ink = NSColor(srgbRed: 0.08, green: 0.12, blue: 0.20, alpha: 1)
  private let muted = NSColor(srgbRed: 0.31, green: 0.36, blue: 0.44, alpha: 1)
  private let accent = NSColor(srgbRed: 0.03, green: 0.34, blue: 0.68, alpha: 1)

  init(report: VariantReport, values: [VariantValue]) throws {
    views = report.views
    columns = min(4, values.count)
    let rows = (values.count + columns - 1) / columns
    let cell = tile
    rowHeights = views.map {
      max(160, min(620, (cell * CGFloat($0.height) / CGFloat($0.width)).rounded()))
    }
    blockHeight = 64 + rowHeights.reduce(0, +) + CGFloat(views.count) * 52
    width = 2 * margin + CGFloat(columns) * (tile + gap) - gap
    height = 80 + CGFloat(rows) * blockHeight + 8
    let scale = min(1, 8192 / height, sqrt(12_000_000 / (width * height)))
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let canvas = CGContext(
        data: nil, width: Int(ceil(width * scale)), height: Int(ceil(height * scale)),
        bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw Diagnostic("Could not allocate comparison sheet") }
    context = canvas
    canvas.scaleBy(x: scale, y: scale)
    canvas.setFillColor(NSColor(srgbRed: 0.96, green: 0.97, blue: 0.985, alpha: 1).cgColor)
    canvas.fill(CGRect(x: 0, y: 0, width: width + 2, height: height + 2))
    canvas.interpolationQuality = .high
    let file = URL(fileURLWithPath: report.file).deletingPathExtension().lastPathComponent
    text(
      file + "   /   " + report.parameter, x: margin, baseline: 50,
      size: 29, color: ink, limit: width - 2 * margin - 156, bold: true)
    text(
      "QUARRY", x: width - margin, baseline: 48, size: 18, color: muted,
      limit: 150, right: true, bold: true)
    for (i, value) in values.enumerated() {
      let (x, y) = origin(i)
      canvas.setFillColor(NSColor(srgbRed: 0.78, green: 0.82, blue: 0.88, alpha: 1).cgColor)
      canvas.fill(CGRect(x: x, y: height - y, width: tile, height: 1))
      var label = value.input
      for suffix in ["mm", "cm", "deg"] where label.hasSuffix(suffix) {
        label.insert(" ", at: label.index(label.endIndex, offsetBy: -suffix.count))
      }
      if label.hasPrefix("-") { label.replaceSubrange(...label.startIndex, with: "−") }
      text(label, x: x, baseline: y + 42, size: 26, color: accent, limit: 238, bold: true)
      text(
        String(format: "%02d", i + 1), x: x + tile, baseline: y + 40,
        size: 17, color: muted, limit: 60, right: true)
    }
  }

  func markEnd(_ endMM: SIMD3<Float>, at index: Int) {
    let (x, y) = origin(index)
    text(
      String(format: "Tip world Z  %.2f mm", endMM.z), x: x + tile - 52, baseline: y + 40,
      size: 17, color: muted, limit: 210, right: true)
  }

  private func origin(_ index: Int) -> (CGFloat, CGFloat) {
    (margin + CGFloat(index % columns) * (tile + gap), 80 + CGFloat(index / columns) * blockHeight)
  }

  private func panel(_ index: Int, _ row: Int) -> CGRect {
    let (x, y) = origin(index)
    let top = y + 64 + rowHeights.prefix(row).reduce(0, +) + 52 * CGFloat(row)
    return CGRect(x: x, y: height - top - rowHeights[row], width: tile, height: rowHeights[row])
  }

  func draw(_ image: CGImage, at index: Int, view row: Int, end: SIMD2<Float>?) {
    let view = views[row]
    let panel = panel(index, row)
    let scale = min(panel.width / CGFloat(image.width), panel.height / CGFloat(image.height))
    let w = CGFloat(image.width) * scale
    let h = CGFloat(image.height) * scale
    let rect = CGRect(x: panel.midX - w / 2, y: panel.midY - h / 2, width: w, height: h)
    context.saveGState()
    context.addPath(CGPath(roundedRect: rect, cornerWidth: 7, cornerHeight: 7, transform: nil))
    context.clip()
    context.draw(image, in: rect)
    if let end, let point = view.mapping?.screen(at: end) {
      let x = rect.minX + CGFloat(point.x) * scale
      let y = rect.maxY - CGFloat(point.y) * scale
      if rect.contains(CGPoint(x: x, y: y)) {
        let marker = CGRect(x: x - 8, y: y - 8, width: 16, height: 16)
        context.setStrokeColor(NSColor.white.cgColor)
        context.setLineWidth(6)
        context.strokeEllipse(in: marker)
        context.setStrokeColor(accent.cgColor)
        context.setLineWidth(3)
        context.strokeEllipse(in: marker)
      }
    }
    context.restoreGState()
    let baseline = height - panel.minY + 30
    text(
      view.label, x: panel.minX, baseline: baseline, size: 20, color: ink,
      limit: end == nil ? tile : 194, bold: true)
    if let end {
      let caption = String(format: "Tip in source  (%.2f, %.2f) px", end.x, end.y)
      text(
        caption, x: panel.maxX, baseline: baseline, size: 17, color: muted, limit: 310, right: true)
    }
  }

  func failure(_ index: Int, error: String) {
    for row in views.indices {
      let rect = panel(index, row)
      context.setFillColor(NSColor(srgbRed: 1, green: 0.93, blue: 0.92, alpha: 1).cgColor)
      context.fill(rect)
      let mid = height - rect.midY
      text(
        "Evaluation error", x: rect.minX + 18, baseline: mid - 6, size: 22,
        color: ink, limit: tile - 36, bold: true)
      text(error, x: rect.minX + 18, baseline: mid + 28, size: 17, color: muted, limit: tile - 36)
    }
  }

  private func text(
    _ string: String, x: CGFloat, baseline: CGFloat, size: CGFloat,
    color: NSColor, limit: CGFloat, right: Bool = false, bold: Bool = false
  ) {
    let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: bold ? .semibold : .medium)
    func line(_ value: String) -> CTLine {
      CTLineCreateWithAttributedString(
        NSAttributedString(
          string: value, attributes: [.font: font, .foregroundColor: color]))
    }
    let original = line(string)
    let rendered = CTLineCreateTruncatedLine(original, limit, .end, line("…")) ?? original
    let offset = right ? CTLineGetTypographicBounds(rendered, nil, nil, nil) : 0
    context.textPosition = CGPoint(x: x - offset, y: height - baseline)
    CTLineDraw(rendered, context)
  }

  func image() throws -> CGImage {
    guard let image = context.makeImage() else {
      throw Diagnostic("Could not create comparison image")
    }
    return image
  }
}
