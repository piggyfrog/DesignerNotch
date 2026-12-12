import AppKit
import IslandCore
import SwiftUI
import UniformTypeIdentifiers

/// Local placement is an explicit drag destination, never inferred from a failed external drop.
@MainActor final class PinDragCoordinator {
  private weak var model: WorkbenchModel?
  private var overlays: [NSPanel] = []
  private var watchdog: Task<Void, Never>?
  init(model: WorkbenchModel) { self.model = model }
  func start(_ transaction: PinDragTransaction) {
    stop()
    guard let model else { return }
    if transaction.intent == .reference {
      for area in ReferenceScreenAreas.current() {
        let panel = NSPanel(
          contentRect: area, styleMask: [.borderless, .nonactivatingPanel],
          backing: .buffered, defer: false)
        panel.level = .floating + 1
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = PinDropView(model: model, target: { .reference($0) }, overlay: true)
        panel.orderFrontRegardless()
        overlays.append(panel)
      }
    }
    watchdog = Task { @MainActor [weak self, weak model] in
      for _ in 0..<120 {
        try? await Task.sleep(for: .milliseconds(500))
        guard !Task.isCancelled else { return }
        if NSEvent.pressedMouseButtons == 0 {
          model?.cancelPinDrag(nonce: transaction.nonce)
          return
        }
      }
      model?.cancelPinDrag(nonce: transaction.nonce)
      self?.stop()
    }
  }
  func stop() {
    watchdog?.cancel()
    watchdog = nil
    let panels = overlays
    overlays.removeAll()
    for panel in panels {
      panel.orderOut(nil)
      Task { @MainActor in panel.close() }
    }
  }
}

@MainActor struct PinDragTile<Content: View>: NSViewRepresentable {
  let model: WorkbenchModel
  let id: UUID
  let title: String
  let click: () -> Void
  @ViewBuilder let content: () -> Content
  func makeNSView(context: Context) -> PinDragSourceView {
    let view = PinDragSourceView(model: model, id: id, title: title, click: click)
    view.setContent(NSHostingView(rootView: content()))
    return view
  }
  func updateNSView(_ view: PinDragSourceView, context: Context) {
    view.click = click
    view.updateTitle(title)
    (view.subviews.first as? NSHostingView<Content>)?.rootView = content()
  }
}

@MainActor final class PinDragSourceView: PinDropView, NSDraggingSource {
  let id: UUID
  private(set) var itemTitle: String
  var click: () -> Void
  private var down: NSEvent?
  private var dragging = false
  private var transaction: PinDragTransaction?
  private var exportDelegate: ShelfCopyPromise?
  init(model: WorkbenchModel, id: UUID, title: String, click: @escaping () -> Void) {
    self.id = id
    itemTitle = title
    self.click = click
    super.init(model: model, target: { _ in .pin(id) })
    registerForDraggedTypes(registeredDraggedTypes + NativeWorkbenchDrop.imageTypes)
    setAccessibilityRole(.button)
    updateTitle(title)
  }
  func updateTitle(_ title: String) {
    guard toolTip != title else { return }
    itemTitle = title
    setAccessibilityLabel("固定图片：" + title)
    toolTip = title
    setAccessibilityHelp(toolTip)
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
  override func isAccessibilityElement() -> Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? {
    bounds.contains(convert(point, from: superview)) ? self : nil
  }
  override func accessibilityPerformPress() -> Bool {
    click()
    return true
  }
  // Matching native thumbnail targets can receive an external image as well as reorder a pin.
  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    if NativeWorkbenchDrop.canReceiveImage(sender, model: model) { return .copy }
    return super.draggingEntered(sender)
  }
  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    if NativeWorkbenchDrop.canReceiveImage(sender, model: model) { return .copy }
    return super.draggingUpdated(sender)
  }
  override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    NativeWorkbenchDrop.canReceiveImage(sender, model: model)
      || super.prepareForDragOperation(sender)
  }
  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    if NativeWorkbenchDrop.canReceiveImage(sender, model: model) {
      return NativeWorkbenchDrop.pinImage(sender, model: model)
    }
    return super.performDragOperation(sender)
  }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) {
    down = event
    dragging = false
  }
  override func mouseDragged(with event: NSEvent) {
    guard !dragging, let down, let model else { return }
    let dx = event.locationInWindow.x - down.locationInWindow.x
    let dy = event.locationInWindow.y - down.locationInWindow.y
    guard hypot(dx, dy) >= 4 else { return }
    let intent: PinDragIntent = down.modifierFlags.contains(.option) ? .exportCopy : .reference
    guard let file = model.pinnedFile(id), let transaction = model.beginPinDrag(id, intent: intent)
    else { return }
    self.transaction = transaction
    WorkbenchInteractionLog.record("pin-drag-start")
    dragging = true
    let writer: any NSPasteboardWriting
    if intent == .exportCopy {
      let delegate = ShelfCopyPromise(file: file, title: itemTitle)
      exportDelegate = delegate
      writer = RetainedShelfPromiseProvider(
        fileType: (UTType(filenameExtension: file.pathExtension) ?? .data).identifier,
        exporter: delegate, payload: transaction.payload)
    } else {
      let item = NSPasteboardItem()
      item.setData(transaction.payload, forType: PinDropView.type)
      writer = item
    }
    let drag = NSDraggingItem(pasteboardWriter: writer)
    let location = convert(down.locationInWindow, from: nil)
    let image: NSImage
    if let pixels = ThumbnailLoader.load(file) {
      if intent == .reference {
        image = ReferenceBadgeDrawing.dragPreview(pixels)
      } else {
        let scale = min(44 / CGFloat(pixels.width), 44 / CGFloat(pixels.height))
        image = NSImage(
          cgImage: pixels,
          size: CGSize(
            width: CGFloat(pixels.width) * scale,
            height: CGFloat(pixels.height) * scale))
      }
    } else {
      image = NSImage(size: CGSize(width: 44, height: 44))
    }
    drag.setDraggingFrame(
      CGRect(
        x: location.x - image.size.width / 2,
        y: location.y - image.size.height / 2, width: image.size.width, height: image.size.height),
      contents: image)
    let session = beginDraggingSession(with: [drag], event: down, source: self)
    session.animatesToStartingPositionsOnCancelOrFail = intent == .exportCopy
  }
  override func mouseUp(with event: NSEvent) {
    if down != nil, !dragging, model?.isPinned(id) == true,
      bounds.contains(convert(event.locationInWindow, from: nil))
    {
      click()
    }
    down = nil
  }
  override func rightMouseDown(with event: NSEvent) {
    guard let model else { return }
    let menu = NSMenu()
    for (title, selector) in [
      ("打开悬浮参考图", #selector(openReference)), ("向左移", #selector(shiftPinLeft)),
      ("向右移", #selector(shiftPinRight)), ("取消固定", #selector(unpin)),
    ] {
      let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: "")
      item.target = self
      item.isEnabled = title == "打开悬浮参考图" || model.mayWrite
    }
    NSMenu.popUpContextMenu(menu, with: event, for: self)
  }
  @objc private func openReference() { _ = model?.openReference(id) }
  @objc private func shiftPinLeft() { model?.movePin(id, by: -1) }
  @objc private func shiftPinRight() { model?.movePin(id, by: 1) }
  @objc private func unpin() { model?.unpin(id) }
  func draggingSession(
    _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation {
    transaction?.intent == .exportCopy ? .copy : context == .withinApplication ? .generic : []
  }
  func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
  func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
    guard let model, let transaction else { return }
    if model.pinDragCoordinator == nil {
      model.pinDragCoordinator = PinDragCoordinator(model: model)
    }
    model.pinDragCoordinator?.start(transaction)
  }
  func draggingSession(
    _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
  ) {
    WorkbenchInteractionLog.record("pin-drag-end operation=\(operation.rawValue)")
    // A .none result can mean Escape, an invalid destination or a failed external receiver: never create here.
    if let transaction { model?.cancelPinDrag(nonce: transaction.nonce) }
    transaction = nil
    down = nil
    dragging = false
    exportDelegate = nil
  }
}

@MainActor class PinDropView: NSView {
  static let type = NSPasteboard.PasteboardType(PinnedImageDrag.typeIdentifier)
  weak var model: WorkbenchModel?
  private let target: (CGPoint) -> PinDropTarget
  private let overlay: Bool
  private(set) var targeted = false
  var isFloatingTrashWell = false
  func resetDragTarget() {
    targeted = false
    needsDisplay = true
  }
  init(model: WorkbenchModel, target: @escaping (CGPoint) -> PinDropTarget, overlay: Bool = false) {
    self.model = model
    self.target = target
    self.overlay = overlay
    super.init(frame: .zero)
    registerForDraggedTypes([Self.type])
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
  func setContent(_ child: NSView) {
    child.frame = bounds
    child.autoresizingMask = [.width, .height]
    addSubview(child)
  }
  private func payload(_ sender: NSDraggingInfo) -> (Data, PinDropTarget)? {
    guard let source = sender.draggingSource as? PinDragSourceView, source.model === model,
      let data = sender.draggingPasteboard.data(forType: Self.type), data.count <= 80,
      let point = window?.convertPoint(toScreen: sender.draggingLocation)
    else { return nil }
    if isFloatingTrashWell {
      let local = convert(sender.draggingLocation, from: nil)
      guard PinStripAccessoryPolicy.contains(local, in: bounds) else { return nil }
    }
    return (data, target(point))
  }
  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }
  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }
  private func update(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard let model else { return [] }
    targeted =
      payload(sender).map { model.pinDropAction($0.0, target: $0.1) != PinDropAction.none } ?? false
    needsDisplay = true
    return targeted ? .generic : []
  }
  override func draggingExited(_ sender: NSDraggingInfo?) {
    targeted = false
    needsDisplay = true
  }
  override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
    let accepted = update(sender) == .generic
    if accepted { sender.animatesToDestination = false }
    return accepted
  }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    guard let (data, target) = payload(sender) else { return false }
    targeted = false
    needsDisplay = true
    let accepted = model?.completePinDrop(data, target: target) == true
    WorkbenchInteractionLog.record("pin-drop accepted=\(accepted)")
    return accepted
  }
  override func draw(_ dirtyRect: NSRect) {
    if isFloatingTrashWell {
      (targeted ? NSColor.systemRed : NSColor.black).setFill()
      let well = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
      well.fill()
      NSColor.white.withAlphaComponent(targeted ? 0.5 : 0.2).setStroke()
      well.lineWidth = 1
      well.stroke()
    } else if overlay {
      NSColor.white.withAlphaComponent(0.015).setFill()
      bounds.fill()
      if targeted {
        NSColor.controlAccentColor.withAlphaComponent(0.35).setStroke()
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 8, dy: 8), xRadius: 12, yRadius: 12)
        path.lineWidth = 2
        path.stroke()
      }
    } else if targeted {
      NSColor.controlAccentColor.withAlphaComponent(0.3).setFill()
      NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).fill()
    }
  }
}

/// File promise export always stages a regular COPY and never exposes an in-place source URL.
final class ShelfCopyPromise: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
  let file: URL
  let title: String
  private let expectedVersion: ThumbnailFileVersion?
  private let queue: OperationQueue = {
    let q = OperationQueue()
    q.maxConcurrentOperationCount = 1
    return q
  }()
  init(file: URL, title: String) {
    self.file = file
    expectedVersion = ThumbnailFileVersion.read(file)
    self.title = String(title.prefix(160)).replacingOccurrences(of: "/", with: "-")
      .replacingOccurrences(of: "\0", with: "-")
  }
  func filePromiseProvider(
    _ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String
  ) -> String {
    let base = title.isEmpty || title == "." || title == ".." ? "参考图" : title
    return (base as NSString).pathExtension.isEmpty ? base + "." + file.pathExtension : base
  }
  func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { queue }
  func filePromiseProvider(
    _ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
    completionHandler: @escaping (Error?) -> Void
  ) {
    do {
      try exportCopy(to: url)
      completionHandler(nil)
    } catch { completionHandler(error) }
  }
  func exportCopy(to destination: URL) throws {
    guard let version = ThumbnailFileVersion.read(file), version == expectedVersion,
      (try? file.resourceValues(forKeys: [.isAliasFileKey]))?.isAliasFile != true,
      !(try LocalStateIO.itemExists(destination))
    else { throw CocoaError(.fileReadNoPermission) }
    let stage = FileManager.default.temporaryDirectory.appendingPathComponent(
      "designer-reference-export-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: stage) }
    try FileManager.default.copyItem(at: file, to: stage)
    guard ThumbnailFileVersion.read(file) == version, let staged = ThumbnailFileVersion.read(stage),
      staged.bytes == version.bytes
    else { throw CocoaError(.fileReadCorruptFile) }
    try FileManager.default.copyItem(at: stage, to: destination)
  }
}

/// Foundation may fulfill the promise after drag-ended; retain its immutable delegate with the provider.
private final class RetainedShelfPromiseProvider: NSFilePromiseProvider {
  private let exporter: ShelfCopyPromise
  private let payload: Data
  init(fileType: String, exporter: ShelfCopyPromise, payload: Data) {
    self.payload = payload
    self.exporter = exporter
    super.init(fileType: fileType, delegate: exporter)
  }
  override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
    super.writableTypes(for: pasteboard) + [
      NSPasteboard.PasteboardType(PinnedImageDrag.typeIdentifier)
    ]
  }
  override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
    if type.rawValue == PinnedImageDrag.typeIdentifier { return payload }
    return super.pasteboardPropertyList(forType: type)
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}
