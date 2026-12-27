import AppKit
import QuarryMetal

/// Presentation controls only. The registered axes, origin and scale stay in .qr.
@MainActor final class ReferenceBar: NSStackView {
  private let selector = NSPopUpButton()
  private let modes = NSSegmentedControl(
    labels: ["Model", "Overlay", "Image", "Contour"],
    trackingMode: .selectOne, target: nil, action: nil)
  private let slider = NSSlider()
  private let percent = NSTextField(labelWithString: "")
  private let coordinates = NSTextField(labelWithString: "")
  private var names: [String] = []
  private var blend: Float = Overlay.defaultOpacity
  weak var viewport: Viewport?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    alignment = .centerY
    spacing = 8
    isHidden = true
    let label = NSImageView()
    label.image = NSImage(
      systemSymbolName: "photo.on.rectangle", accessibilityDescription: "Reference")
    label.contentTintColor = .secondaryLabelColor
    selector.setAccessibilityLabel("Reference")
    selector.target = self
    selector.action = #selector(choose)
    selector.toolTip = "Choose a calibrated view  ( [ / ] )"
    modes.target = self
    modes.action = #selector(mode)
    modes.toolTip = "Compare the model and reference in the same camera  (O)   Contour (C)"
    slider.minValue = 0
    slider.maxValue = 1
    slider.isContinuous = true
    slider.target = self
    slider.action = #selector(fade)
    slider.toolTip = "Reference opacity"
    slider.setAccessibilityLabel("Reference opacity")
    for field in [percent, coordinates] {
      field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
      field.alignment = .right
      field.textColor = .secondaryLabelColor
    }
    coordinates.toolTip = "Pointer in original image pixels from the top-left corner"
    for view in [label, selector, modes, slider, percent, coordinates] as [NSView] {
      addArrangedSubview(view)
    }
    NSLayoutConstraint.activate([
      selector.widthAnchor.constraint(equalToConstant: 112),
      slider.widthAnchor.constraint(equalToConstant: 94),
      percent.widthAnchor.constraint(equalToConstant: 35),
      coordinates.widthAnchor.constraint(equalToConstant: 124),
    ])
  }

  required init(coder: NSCoder) { fatalError("Use init(frame:)") }

  func update(_ options: [String], selection: Int?, opacity: Float, contour: Bool) {
    if names != options {
      names = options
      selector.removeAllItems()
      selector.addItem(withTitle: "Free orbit")
      for name in options {
        let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
        selector.menu?.addItem(item)
      }
    }
    isHidden = names.isEmpty
    guard !names.isEmpty else { return }
    selector.selectItem(at: (selection ?? -1) + 1)
    modes.isEnabled = selection != nil
    slider.isEnabled = selection != nil
    modes.selectedSegment =
      selection == nil ? -1 : (contour ? 3 : opacity == 0 ? 0 : opacity == 1 ? 2 : 1)
    if opacity > 0, opacity < 1 { blend = opacity }
    slider.floatValue = opacity
    percent.stringValue = selection == nil ? "" : String(format: "%.0f%%", opacity * 100)
    showPixel(nil)
  }

  func showPixel(_ uv: SIMD2<Float>?) {
    coordinates.stringValue = uv.map { String(format: "%.1f, %.1f px", $0.x, $0.y) } ?? "—, — px"
  }

  @objc private func choose() {
    let index = selector.indexOfSelectedItem
    viewport?.selectReference(index > 0 ? index - 1 : nil)
    window?.makeFirstResponder(viewport)
  }
  @objc private func mode() {
    let index = modes.selectedSegment
    guard (0...3).contains(index) else { return }
    viewport?.setOpacity([0, blend, 1, 1][index], contour: index == 3)
    window?.makeFirstResponder(viewport)
  }
  @objc private func fade() {
    viewport?.setOpacity(slider.floatValue, contour: modes.selectedSegment == 3)
    window?.makeFirstResponder(viewport)
  }
}
