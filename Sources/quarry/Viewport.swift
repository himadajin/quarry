import AppKit
import MetalKit
import QuarryKit
import QuarryMetal

@MainActor final class Viewport: MTKView, MTKViewDelegate {
  private let renderer: Renderer
  private var mesh: DrawMesh?
  private var camera = Camera()
  private var imported = false
  private var initialFrame: DetailFrame?
  private var showGrid = true
  var onSettingsChanged: ((Bool, Bool) -> Void)?
  var onError: ((String) -> Void)?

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
  }

  required init(coder: NSCoder) { fatalError("Use init(renderer:)") }

  override var acceptsFirstResponder: Bool { true }

  func resetDocument(frame: DetailFrame?) {
    initialFrame = frame
    isHidden = true
    mesh = nil
    camera = Camera()
    onSettingsChanged?(camera.orthographic, showGrid)
  }

  func display(_ model: Model) throws {
    let isFirstModel = mesh == nil
    mesh = try DrawMesh(model: model, device: renderer.device)
    if isFirstModel {
      imported = model.imported
      resetCamera()
    }
    needsDisplay = true
  }

  func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
    needsDisplay = true
  }

  func draw(in view: MTKView) {
    guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable else { return }
    do {
      guard let mesh else { return }
      let commands = try renderer.encode(mesh, camera: camera, showGrid: showGrid, pass: pass)
      commands.present(drawable)
      commands.commit()
    } catch {
      onError?((error as? Diagnostic)?.description ?? error.localizedDescription)
    }
  }

  // Hold the published mesh, pose and grid as one snapshot. Presets and
  // output resolution never change the user's camera or drawable.
  func capture(_ request: LookRequest, response: inout LookResponse) async throws {
    guard let mesh else { throw Diagnostic("No model loaded") }
    var pose = camera
    if request.camera != .current {
      pose.orthographic = true
      pose.yaw = request.camera == .right ? .pi / 2 : 0
      pose.pitch = request.camera == .top ? .pi / 2 : 0
    }
    if let frame = request.frameMM { pose.frameDetail(frame) }
    let size = drawableSize
    guard size.width > 0, size.height > 0 else { throw Diagnostic("Viewport has no size") }
    for value in [request.width, request.height].compactMap({ $0 }) {
      guard (1...8192).contains(value) else { throw Diagnostic("Size must be in 1...8192") }
    }
    let aspect = size.width / size.height
    let width =
      request.width ?? request.height.map { Int((CGFloat($0) * aspect).rounded()) }
      ?? Int(size.width)
    let height =
      request.height ?? request.width.map { Int((CGFloat($0) / aspect).rounded()) }
      ?? Int(size.height)
    let image = try renderer.capture(
      mesh, camera: pose, width: width, height: height, showGrid: showGrid)
    let url = try Session.captureURL()
    try await Task.detached(priority: .userInitiated) {
      try Renderer.savePNG(image, to: url)
    }.value
    response.camera = request.camera
    response.frameMM = request.frameMM
    response.width = width
    response.height = height
    response.image = url.path
  }

  private func resetCamera() {
    camera = Camera()
    if let initialFrame {
      camera.yaw = 0
      camera.pitch = 0
      camera.frameDetail(initialFrame)
      needsDisplay = true
    } else if imported, let mesh {
      let aspect = Float(max(bounds.width, 1) / max(bounds.height, 1))
      camera.frameFront(mesh.bounds, aspect: aspect)
      needsDisplay = true
    } else {
      fit(padding: Camera.openingPadding)
    }
    onSettingsChanged?(camera.orthographic, showGrid)
  }

  func fit(padding: Float = 1.16) {
    guard let mesh else { return }
    let aspect = Float(max(bounds.width, 1) / max(bounds.height, 1))
    camera.frame(mesh.bounds, aspect: aspect, padding: padding)
    needsDisplay = true
  }

  func setProjection(orthographic: Bool) {
    if camera.orthographic != orthographic { performAction("p") }
  }

  func performAction(_ key: String) {
    switch key {
    case "f": fit()
    case "r":
      resetCamera()
    case "g": showGrid.toggle()
    case "p": camera.orthographic.toggle()
    case "1", "3", "7":
      camera.orthographic = true
      camera.yaw = key == "3" ? .pi / 2 : 0
      camera.pitch = key == "7" ? .pi / 2 : 0
    default: return
    }
    onSettingsChanged?(camera.orthographic, showGrid)
    needsDisplay = true
  }

  override func keyDown(with event: NSEvent) {
    guard let key = event.charactersIgnoringModifiers?.lowercased(),
      ["f", "r", "g", "p", "1", "3", "7"].contains(key)
    else {
      super.keyDown(with: event)
      return
    }
    performAction(key)
  }

  override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
  override func rightMouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
  override func mouseDragged(with event: NSEvent) {
    if event.modifierFlags.contains(.shift) {
      pan(event)
      return
    }
    camera.orbit(dx: Float(event.deltaX), dy: -Float(event.deltaY))
    needsDisplay = true
  }
  override func rightMouseDragged(with event: NSEvent) { pan(event) }
  private func pan(_ event: NSEvent) {
    camera.pan(dx: Float(event.deltaX), dy: -Float(event.deltaY), height: Float(bounds.height))
    needsDisplay = true
  }
  override func scrollWheel(with event: NSEvent) {
    camera.scroll(Float(event.scrollingDeltaY), precise: event.hasPreciseScrollingDeltas)
    needsDisplay = true
  }
  override func magnify(with event: NSEvent) {
    camera.zoom(Float(event.magnification))
    needsDisplay = true
  }
}
