import AppKit
import QuarryKit
import QuarryMetal
import UniformTypeIdentifiers

@MainActor final class Viewer: NSObject, NSApplicationDelegate {
  private let initialFile: URL?
  private let initialRequest: LookRequest?
  private let viewport: Viewport
  private let window: NSWindow
  private let status = NSTextField(labelWithString: "Loading…")
  private let detail = NSTextField(labelWithString: "")
  private let diagnostic = NSTextField(wrappingLabelWithString: "")
  private let projection = NSSegmentedControl(
    labels: ["Perspective", "Ortho"],
    trackingMode: .selectOne, target: nil, action: nil)
  private let referenceBar = ReferenceBar(frame: .zero)
  private let hint = NSTextField(labelWithString: "")
  private var viewportBottom: NSLayoutConstraint!
  private let grid = NSButton()
  private let openButton = NSButton()
  private var source: LiveSource?
  private var displayedRevision: Int?
  private var session: SessionServer?
  private var lastFailure: String?

  static func run(file: URL?, request: LookRequest? = nil) throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.appearance = NSAppearance(named: .darkAqua)
    let viewer = try Viewer(file: file, request: request)
    app.delegate = viewer
    withExtendedLifetime(viewer) { app.run() }
  }

  init(file: URL?, request: LookRequest?) throws {
    self.initialRequest = request
    self.initialFile = file
    viewport = try Viewport(renderer: Renderer())
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1000, height: 760),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered, defer: false)
    super.init()
    window.isReleasedWhenClosed = false
    window.contentMinSize = NSSize(width: 670, height: 420)
    window.backgroundColor = NSColor(srgbRed: 0.085, green: 0.098, blue: 0.125, alpha: 1)
    window.acceptsMouseMovedEvents = true
    layout()
    referenceBar.viewport = viewport
    viewport.onReferenceChanged = { [weak self] names, selection, opacity, contour in
      guard let self else { return }
      self.referenceBar.update(names, selection: selection, opacity: opacity, contour: contour)
      self.viewportBottom.constant = names.isEmpty ? -30 : -68
      self.hint.stringValue =
        names.isEmpty
        ? "Drag to orbit     ⇧ Drag to pan     Scroll to zoom     F Frame     R Reset"
        : "[ / ] Switch view     O Toggle image     C Contour     ⇧ Drag to pan     Scroll to zoom     Drag to orbit     R Reset"
    }
    viewport.onPixel = { [weak self] pixel in self?.referenceBar.showPixel(pixel) }
    viewport.onSettingsChanged = { [weak self] ortho, showGrid in
      self?.projection.selectedSegment = ortho ? 1 : 0
      self?.grid.state = showGrid ? .on : .off
    }
    viewport.onError = { [weak self] message in self?.showError(message) }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    let bar = NSMenu()
    let appItem = bar.addItem(withTitle: "Quarry", action: nil, keyEquivalent: "")
    let menu = NSMenu()
    menu.addItem(
      withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    menu.addItem(
      withTitle: "Quit Quarry", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    appItem.submenu = menu
    let files = NSMenu(title: "File")
    files.addItem(withTitle: "Open Model…", action: #selector(chooseFile), keyEquivalent: "o")
      .target = self
    bar.addItem(withTitle: "File", action: nil, keyEquivalent: "").submenu = files
    NSApp.mainMenu = bar
    NSApp.activate(ignoringOtherApps: true)
    window.title = "Quarry"
    window.center()
    window.makeKeyAndOrderFront(nil)
    if let initialFile {
      do { try open(initialFile, request: initialRequest) } catch {
        log(String(describing: error))
        exit(1)
      }
    } else {
      status.stringValue = "No model open"
      viewport.isHidden = true
      window.makeFirstResponder(openButton)
    }
  }

  @objc private func chooseFile() {
    guard window.attachedSheet == nil else { return }
    let panel = NSOpenPanel()
    panel.title = "Open Quarry Model"
    panel.allowedContentTypes = [
      UTType(filenameExtension: "qr") ?? .plainText, UTType(filenameExtension: "glb") ?? .data,
    ]
    panel.beginSheetModal(for: window) { [weak self] response in
      if response == .OK, let file = panel.url {
        do { try self?.open(file) } catch { self?.showError(String(describing: error)) }
      }
    }
  }

  private func open(_ url: URL, request: LookRequest? = nil) throws {
    let info = SessionInfo(file: url)
    let file = URL(fileURLWithPath: info.file)
    if window.representedURL == file { return }
    let next = LiveSource(file: file) { [weak self] update in
      self?.publish(update, file: file)
    }
    let compare: SessionServer.Compare = { [weak self, weak next] request in
      var reply = VariantReply(info)
      do {
        guard let self, let next else { throw Diagnostic("Session closed") }
        let revision = try await next.refresh()
        reply.revision = revision
        reply.displayedRevision = self.displayedRevision
        try self.checkRevision(next, revision)
        let scene = try self.viewport.captureScene()
        let id = UUID()
        _ = try await scene.compare(request, in: Session.runDirectory(id), live: reply)
        reply.run = id
      } catch {
        reply.error = (error as? Diagnostic)?.description ?? error.localizedDescription
      }
      return reply
    }
    let server = try SessionServer(info: info, compare: compare) { [weak self, weak next] request in
      var response = LookResponse(info)
      do {
        guard let self, let next else { throw Diagnostic("Session closed") }
        let revision = try await next.refresh()
        response.revision = revision
        response.displayedRevision = self.displayedRevision
        try self.checkRevision(next, revision)
        try await self.viewport.capture(request, response: &response)
      } catch {
        response.error = (error as? Diagnostic)?.description ?? error.localizedDescription
      }
      return response
    }
    source?.stop()
    source = next
    session = server
    lastFailure = nil
    displayedRevision = nil
    status.stringValue = "Loading…"
    status.textColor = .labelColor
    detail.stringValue = ""
    diagnostic.isHidden = true
    openButton.isHidden = true
    viewport.resetDocument(request: request)
    window.title = "Quarry — " + file.lastPathComponent
    window.representedURL = file
    next.start()
    log("Session \(info.session) for \(info.file)")
  }

  private func checkRevision(_ document: LiveSource, _ revision: Int) throws {
    guard source === document, document.revision == revision else {
      throw Diagnostic("Session changed during capture")
    }
    guard revision == displayedRevision else {
      throw Diagnostic(lastFailure ?? "No model for this revision")
    }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
  func applicationWillTerminate(_ notification: Notification) {
    session = nil
    source?.stop()
  }

  private func publish(_ update: Update, file: URL) {
    do {
      let model = try update.result.get()
      try viewport.display(model)
      if displayedRevision == nil {
        viewport.isHidden = false
        window.makeFirstResponder(viewport)
      }
      displayedRevision = update.revision
      lastFailure = nil
      status.stringValue = "●  Live   r\(update.revision)"
      status.textColor = NSColor.systemMint
      let time = String(format: "%.2f ms", update.milliseconds)
      detail.stringValue = "\(model.triangleCount.formatted()) triangles    ·    \(time)"
      detail.toolTip =
        "Model update time after reading the main file, excluding file notifications and drawing"
      diagnostic.isHidden = true
      let side = model.bounds.size * 1000
      log(
        "r\(update.revision)  \(model.triangleCount) triangles  \(side.x) × \(side.y) × \(side.z) mm  \(time)"
      )
    } catch {
      let text = (error as? Diagnostic)?.description ?? error.localizedDescription
      lastFailure = text
      let previous = displayedRevision.map { "Showing r\($0)" } ?? "No model yet"
      status.stringValue = "●  \(previous)"
      status.textColor = .systemOrange
      showError("r\(update.revision)   \(file.lastPathComponent):\(text)")
    }
  }

  private func showError(_ text: String) {
    diagnostic.stringValue = text
    diagnostic.toolTip = text
    diagnostic.isHidden = false
    log(text)
  }

  private func log(_ message: String) {
    FileHandle.standardError.write(Data("[Quarry] \(message)\n".utf8))
  }

  @objc private func toggleProjection() {
    viewport.setProjection(orthographic: projection.selectedSegment == 1)
    window.makeFirstResponder(viewport)
  }
  @objc private func toggleGrid() {
    viewport.performAction("g")
    window.makeFirstResponder(viewport)
  }
  @objc private func fit() {
    viewport.fit()
    window.makeFirstResponder(viewport)
  }

  private func layout() {
    let root = NSView()
    window.contentView = root
    openButton.title = "Open Quarry Model…   ⌘O"
    openButton.bezelStyle = .rounded
    openButton.controlSize = .large
    openButton.target = self
    openButton.action = #selector(chooseFile)
    let fitButton = NSButton()
    for (button, icon, label, action) in [
      (grid, "grid", "Grid (G)", #selector(toggleGrid)),
      (fitButton, "viewfinder", "Frame model (F)", #selector(fit)),
    ] {
      button.image = NSImage(systemSymbolName: icon, accessibilityDescription: label)
      button.toolTip = label
      button.target = self
      button.action = action
      button.bezelStyle = .accessoryBarAction
      button.imagePosition = .imageOnly
      button.widthAnchor.constraint(equalToConstant: 34).isActive = true
    }
    grid.setButtonType(.pushOnPushOff)
    grid.state = .on
    projection.selectedSegment = 0
    projection.target = self
    projection.action = #selector(toggleProjection)
    projection.toolTip = "Toggle projection (P)   Front (1)   Right (3)   Top (7)"
    let tools = NSStackView(views: [projection, grid, fitButton])
    tools.spacing = 6

    hint.font = .systemFont(ofSize: 11, weight: .medium)
    hint.textColor = .secondaryLabelColor
    status.font = .systemFont(ofSize: 12, weight: .semibold)
    detail.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    detail.textColor = .secondaryLabelColor
    diagnostic.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
    diagnostic.textColor = .systemOrange
    diagnostic.maximumNumberOfLines = 3
    diagnostic.isSelectable = true
    diagnostic.isHidden = true
    diagnostic.drawsBackground = true
    diagnostic.backgroundColor = window.backgroundColor
    for view in [viewport, tools, status, detail, hint, referenceBar, diagnostic, openButton]
      as [NSView]
    {
      view.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(view)
    }
    viewportBottom = viewport.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -30)
    NSLayoutConstraint.activate([
      openButton.centerXAnchor.constraint(equalTo: root.centerXAnchor),
      openButton.centerYAnchor.constraint(equalTo: root.centerYAnchor),
      viewport.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      viewport.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      viewport.topAnchor.constraint(equalTo: root.topAnchor, constant: 44),
      viewportBottom,
      referenceBar.centerXAnchor.constraint(equalTo: root.centerXAnchor),
      referenceBar.centerYAnchor.constraint(equalTo: root.bottomAnchor, constant: -46),
      status.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      status.centerYAnchor.constraint(equalTo: root.topAnchor, constant: 22),
      detail.leadingAnchor.constraint(equalTo: status.trailingAnchor, constant: 16),
      detail.centerYAnchor.constraint(equalTo: status.centerYAnchor),
      tools.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
      tools.centerYAnchor.constraint(equalTo: status.centerYAnchor),
      hint.centerXAnchor.constraint(equalTo: root.centerXAnchor),
      hint.centerYAnchor.constraint(equalTo: root.bottomAnchor, constant: -15),
      diagnostic.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      diagnostic.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
      diagnostic.bottomAnchor.constraint(equalTo: viewport.bottomAnchor, constant: -12),
    ])
  }
}
