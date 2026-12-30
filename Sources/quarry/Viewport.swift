import AppKit
import MetalKit
import QuarryKit
import QuarryMetal

@MainActor final class Viewport: MTKView, MTKViewDelegate {
  private let renderer: Renderer
  private var mesh: DrawMesh?
  private var model: Model?
  private var camera = Camera()
  private var initial: LookRequest?
  private var showGrid = true
  private var overlays: [Overlay] = []
  private var selected: Int?
  private var lastSelection = 0
  private var fitsImage = false
  private var opacity = Overlay.defaultOpacity
  private var contour = false
  private var lastOpacity = Overlay.defaultOpacity
  private var lastContour = false
  var onSettingsChanged: ((Bool, Bool) -> Void)?
  var onReferenceChanged: (([String], Int?, Float, Bool) -> Void)?
  var onPixel: ((SIMD2<Float>?) -> Void)?
  var onError: ((String) -> Void)?

  private var currentOverlay: Overlay? {
    guard let selected else { return nil }
    var overlay = overlays[selected]
    overlay.opacity = opacity
    overlay.contour = contour
    return overlay
  }

  init(renderer: Renderer) {
    self.renderer = renderer
    super.init(frame: .zero, device: renderer.device)
    colorPixelFormat = renderer.format
    depthStencilPixelFormat = renderer.depthFormat
    sampleCount = renderer.samples
    clearColor = MTLClearColorMake(0.017, 0.019, 0.025, 1)
    isPaused = true
    enableSetNeedsDisplay = true
    delegate = self
    addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [
          .inVisibleRect, .mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow,
        ], owner: self, userInfo: nil))
  }

  required init(coder: NSCoder) { fatalError("Use init(renderer:)") }

  override var acceptsFirstResponder: Bool { true }
  private var aspect: Float { Float(max(bounds.width, 1) / max(bounds.height, 1)) }

  func resetDocument(request: LookRequest?) {
    initial = request
    isHidden = true
    mesh = nil
    model = nil
    camera = Camera()
    overlays = []
    selected = nil
    lastSelection = 0
    opacity = request?.opacity ?? Overlay.defaultOpacity
    contour = request?.contour == true
    lastContour = contour
    lastOpacity = opacity > 0 ? opacity : Overlay.defaultOpacity
    settingsChanged()
  }

  func display(_ model: Model) throws {
    // Prepare everything before publishing. Keep the previous mesh, image and
    // calibration together if a new source or image cannot be displayed.
    let first = mesh == nil
    let prior = currentOverlay?.reference
    let nextMesh: DrawMesh
    if let mesh, let current = self.model, model.sharesGeometry(with: current) {
      nextMesh = mesh
    } else {
      nextMesh = try DrawMesh(model: model, device: renderer.device)
    }
    var next: [Overlay] = []
    for reference in model.references {
      next.append(try Overlay(reference, device: renderer.device, reusing: overlays + next))
    }
    let requested = first ? initial?.reference : prior?.name
    if first, let requested { _ = try model.references.named(requested) }
    if first { try initial?.validateOverlay(active: !next.isEmpty) }
    let activate = !next.isEmpty && (first || overlays.isEmpty || selected != nil)
    let index = next.firstIndex { $0.reference.name == requested } ?? 0
    mesh = nextMesh
    self.model = model
    overlays = next
    selected = activate ? index : nil
    if activate { lastSelection = index }
    if first || (activate && prior?.sameCalibration(as: next[index].reference) != true) {
      resetCamera()
    } else {
      settingsChanged()
    }
  }

  func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
    if fitsImage, let selected, size.width > 0, size.height > 0 {
      camera.frameReference(overlays[selected].reference, aspect: Float(size.width / size.height))
    }
    needsDisplay = true
  }

  func draw(in view: MTKView) {
    guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable else { return }
    do {
      guard let mesh else { return }
      let commands = try renderer.encode(
        mesh, camera: camera, showGrid: showGrid,
        overlay: currentOverlay, pass: pass)
      commands.present(drawable)
      commands.commit()
    } catch {
      onError?((error as? Diagnostic)?.description ?? error.localizedDescription)
    }
  }

  func captureScene() throws -> CaptureScene {
    guard let model else { throw Diagnostic("No model loaded") }
    return CaptureScene(
      renderer: renderer, model: model, viewportCamera: camera, overlays: overlays,
      current: currentOverlay,
      width: Int(drawableSize.width), height: Int(drawableSize.height), grid: showGrid)
  }

  func capture(_ request: LookRequest, response: inout LookResponse) async throws {
    guard let mesh else { throw Diagnostic("No model loaded") }
    let view = try captureScene().prepare(request)
    let image = try await view.image(mesh, renderer: renderer)
    let url = try Session.captureURL()
    try await Task.detached(priority: .userInitiated) {
      try Renderer.savePNG(image, to: url)
    }.value
    response.camera = view.settings.camera
    response.grid = view.settings.grid
    response.frameMM = view.settings.frameMM
    response.reference = view.settings.reference
    response.opacity = view.settings.opacity
    response.contour = view.settings.contour
    response.mapping = view.settings.mapping
    response.width = view.settings.width
    response.height = view.settings.height
    response.image = url.path
  }

  private func resetCamera() {
    camera = Camera()
    fitsImage = selected != nil && initial?.frameMM == nil
    if let selected {
      camera.frameReference(overlays[selected].reference, aspect: aspect)
    } else if initial?.frameMM != nil {
      camera.yaw = 0
      camera.pitch = 0
    } else if let mesh {
      if model?.imported == true {
        camera.frameFront(mesh.bounds, aspect: aspect)
      } else {
        camera.frame(mesh.bounds, aspect: aspect, padding: Camera.openingPadding)
      }
    }
    if let frame = initial?.frameMM { camera.frameDetail(frame) }
    settingsChanged()
  }

  func fit() {
    guard let mesh else { return }
    fitsImage = false
    // An explicit fit can frame the current size more tightly than opening a document.
    camera.frame(mesh.bounds, aspect: aspect, padding: 1.16)
    needsDisplay = true
  }

  private func settingsChanged() {
    onSettingsChanged?(camera.orthographic, showGrid)
    onReferenceChanged?(overlays.map { $0.reference.name }, selected, opacity, contour)
    onPixel?(nil)
    needsDisplay = true
  }

  func selectReference(_ index: Int?) {
    if let index, overlays.indices.contains(index) {
      selected = index
      lastSelection = index
      resetCamera()
    } else {
      selected = nil
      fitsImage = false
      settingsChanged()
    }
  }

  func setOpacity(_ amount: Float, contour: Bool = false) {
    opacity = amount
    self.contour = contour
    if amount > 0 || contour {
      lastOpacity = amount
      lastContour = contour
    }
    settingsChanged()
  }

  func setProjection(orthographic: Bool) {
    if camera.orthographic != orthographic { performAction("p") }
  }

  func performAction(_ key: String) {
    switch key {
    case "f": fit()
    case "r":
      if selected == nil && !overlays.isEmpty {
        selectReference(min(lastSelection, overlays.count - 1))
      } else {
        resetCamera()
      }
      return
    case "g": showGrid.toggle()
    case "p":
      selected = nil
      fitsImage = false
      camera.orthographic.toggle()
    case "1", "3", "7":
      selected = nil
      fitsImage = false
      camera.orthographic = true
      camera.yaw = key == "3" ? .pi / 2 : 0
      camera.pitch = key == "7" ? .pi / 2 : 0
    case "o" where !overlays.isEmpty:
      if selected == nil {
        selectReference(min(lastSelection, overlays.count - 1))
        if opacity == 0 && !contour { setOpacity(lastOpacity, contour: lastContour) }
      } else if opacity > 0 || contour {
        setOpacity(0)
      } else {
        setOpacity(lastOpacity, contour: lastContour)
      }
      return
    case "c" where selected != nil:
      setOpacity(contour ? Overlay.defaultOpacity : 1, contour: !contour)
      return
    case "[", "]":
      guard !overlays.isEmpty else { return }
      selectReference((lastSelection + overlays.count + (key == "]" ? 1 : -1)) % overlays.count)
      return
    default: return
    }
    settingsChanged()
  }

  override func keyDown(with event: NSEvent) {
    guard let key = event.charactersIgnoringModifiers?.lowercased(),
      ["f", "r", "g", "p", "1", "3", "7", "o", "c", "[", "]"].contains(key)
    else {
      super.keyDown(with: event)
      return
    }
    performAction(key)
  }

  override func mouseMoved(with event: NSEvent) {
    guard let selected else { return }
    let reference = overlays[selected].reference
    let size = SIMD2(Float(bounds.width), Float(bounds.height))
    let p = convert(event.locationInWindow, from: nil)
    let point = SIMD2(Float(p.x), Float(isFlipped ? p.y : bounds.height - p.y))
    guard let mapping = try? camera.mapping(reference, size: size) else { return }
    let uv = mapping.pixel(at: point)
    onPixel?(uv.min() >= 0 && uv.x < reference.size.x && uv.y < reference.size.y ? uv : nil)
  }
  override func mouseExited(with event: NSEvent) { onPixel?(nil) }
  override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
  override func rightMouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
  override func mouseDragged(with event: NSEvent) {
    if event.modifierFlags.contains(.shift) {
      pan(event)
      return
    }
    if selected != nil { selectReference(nil) }
    camera.orbit(dx: Float(event.deltaX), dy: -Float(event.deltaY))
    needsDisplay = true
  }
  override func rightMouseDragged(with event: NSEvent) { pan(event) }
  private func pan(_ event: NSEvent) {
    fitsImage = false
    camera.pan(dx: Float(event.deltaX), dy: -Float(event.deltaY), height: Float(bounds.height))
    onPixel?(nil)
    needsDisplay = true
  }
  override func scrollWheel(with event: NSEvent) {
    fitsImage = false
    camera.scroll(Float(event.scrollingDeltaY), precise: event.hasPreciseScrollingDeltas)
    mouseMoved(with: event)
    needsDisplay = true
  }
  override func magnify(with event: NSEvent) {
    fitsImage = false
    camera.zoom(Float(event.magnification))
    mouseMoved(with: event)
    needsDisplay = true
  }
}
