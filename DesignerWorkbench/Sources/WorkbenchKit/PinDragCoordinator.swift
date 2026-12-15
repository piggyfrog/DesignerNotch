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

struct PinDragThumbnail {
  let request: ThumbnailRequest
  let image: CGImage

  static func verified(for file: URL, revision: UInt64, reusing preview: Self?) -> Self? {
    let request = ThumbnailRequest(file: file, revision: revision)
    guard let version = request.version else { return nil }
    if let preview, preview.request == request { return preview }
    guard let image = ThumbnailLoader.load(file), version.matches(file) else { return nil }
    return Self(request: request, image: image)
  }
}

@MainActor struct PinDragTile<Content: View>: NSViewRepresentable {
  let model: WorkbenchModel
  let id: UUID
  let title: String
  let expand: () -> Void
  @ViewBuilder let content: (PinDragSourceView) -> Content
  func makeNSView(context: Context) -> PinDragSourceView {
    let view = PinDragSourceView(model: model, id: id, title: title, click: expand)
    view.setContent(NSHostingView(rootView: content(view)))
    return view
  }
  func updateNSView(_ view: PinDragSourceView, context: Context) {
    view.expand = expand
    if model.activePinDrag == nil { view.resetDragTarget() }
    view.updateTitle(title)
    (view.subviews.first as? NSHostingView<Content>)?.rootView = content(view)
  }
}

@MainActor final class PinDragSourceView: PinDropView, NSDraggingSource {
  let id: UUID
  private(set) var itemTitle = ""
  private var referenceIssue: String?
  private var imageState = PinImageState.loading
  var thumbnail: PinDragThumbnail? { imageState.thumbnail }
  private var issue: String? { imageState.problem ?? referenceIssue }
  var expand: () -> Void
  private var down: NSEvent?
  private var insertionMark: PinInsertionMark?
  private var dragging = false {
    didSet { if dragging != oldValue { refreshToolTip() } }
  }
  private var transaction: PinDragTransaction?
  private var exportDelegate: ShelfCopyPromise?
  init(model: WorkbenchModel, id: UUID, title: String, click: @escaping () -> Void) {
    self.id = id
    self.expand = click
    super.init(model: model, target: { _ in .pin(id) })
    registerForDraggedTypes(registeredDraggedTypes + NativeWorkbenchDrop.imageTypes)
    setAccessibilityRole(.button)
    updateTitle(title)
  }
  func updateTitle(_ title: String) {
    let issue = model?.referenceAction(for: id, placement: true).unavailableReason
    guard itemTitle != title || referenceIssue != issue else { return }
    itemTitle = title
    referenceIssue = issue
    setAccessibilityLabel("固定图片：" + title)
    refreshHelp()
  }
  func updateImage(_ state: PinImageState) {
    let oldProblem = imageState.problem
    imageState = state
    if oldProblem != state.problem { refreshHelp() }
  }
  private func refreshHelp() {
    setAccessibilityHelp(issue ?? "点按预览，拖出悬浮参考图，按住 Option 拖出副本")
    refreshToolTip()
  }
  private func refreshToolTip() {
    let hint = issue.map { itemTitle + "\n" + $0 } ?? itemTitle
    let value = dragging || targeted ? nil : hint
    if toolTip != value { toolTip = value }
  }
  override func targetChanged() {
    refreshToolTip()
    insertionMark?.removeFromSuperview()
    insertionMark = nil
    guard targeted, let model, let source = model.activePinDrag?.itemID,
      let pins = model.pinsStore?.items,
      let from = pins.firstIndex(where: { $0.id == source }),
      let to = pins.firstIndex(where: { $0.id == id }), from != to else { return }
    // The store removes the source and inserts it at the target's original index.
    let mark = PinInsertionMark(frame: bounds)
    mark.after = from < to
    mark.autoresizingMask = [.width, .height]
    addSubview(mark, positioned: .above, relativeTo: nil)
    insertionMark = mark
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
  override func isAccessibilityElement() -> Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? {
    bounds.contains(convert(point, from: superview)) ? self : nil
  }
  override func accessibilityPerformPress() -> Bool {
    openPreview()
  }
  @discardableResult private func openPreview() -> Bool {
    guard let model, model.isPinned(id), !dragging, !targeted, model.activePinDrag == nil else { return false }
    expand()
    model.previewPinnedImage(id, preview: thumbnail)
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
    guard !dragging, imageState.problem == nil, let down, let model else { return }
    let dx = event.locationInWindow.x - down.locationInWindow.x
    let dy = event.locationInWindow.y - down.locationInWindow.y
    guard hypot(dx, dy) >= 4 else { return }
    let intent: PinDragIntent = down.modifierFlags.contains(.option) ? .exportCopy : .reference
    guard let start = model.beginPinDrag(id, intent: intent, thumbnail: thumbnail)
    else { return }
    let (transaction, file, pixels) = start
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
    if intent == .reference {
      image = ReferenceBadgeDrawing.dragPreview(pixels)
    } else {
      let scale = min(44 / CGFloat(pixels.width), 44 / CGFloat(pixels.height))
      image = NSImage(cgImage: pixels,
        size: CGSize(width: CGFloat(pixels.width) * scale, height: CGFloat(pixels.height) * scale))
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
    if down != nil, bounds.contains(convert(event.locationInWindow, from: nil)) {
      openPreview()
    }
    down = nil
  }
  override func rightMouseDown(with event: NSEvent) {
    guard let menu = pinMenu() else { return }
    NSMenu.popUpContextMenu(menu, with: event, for: self)
  }
  func pinMenu() -> NSMenu? {
    guard let model, let pins = model.pinsStore?.items,
      let index = pins.firstIndex(where: { $0.id == id }) else { return nil }
    let menu = NSMenu()
    menu.autoenablesItems = false
    let writable = model.mayWrite
    let reference = model.referenceAction(for: id)
    let reason = imageState.problem ?? (model.pinnedFile(id) == nil ? "无法读取图片" : reference.unavailableReason)
    for (title, selector, enabled) in [
      ("复制图片", #selector(copyPinnedImage), imageState.problem == nil && model.pinnedFile(id) != nil),
      (reference.menuTitle, #selector(openReference), reason == nil),
      ("向左移", #selector(shiftPinLeft), writable && index > 0),
      ("向右移", #selector(shiftPinRight), writable && index + 1 < pins.count),
      ("取消固定", #selector(unpin), writable),
    ] {
      let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: "")
      item.target = self
      item.isEnabled = enabled
      if selector == #selector(openReference) { item.toolTip = reason }
    }
    return menu
  }
  @objc private func copyPinnedImage() { model?.copyPinnedImage(id) }
  @objc private func openReference() { _ = model?.openReference(id, preview: thumbnail) }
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

/// Draw above the hosted thumbnail, with a dark keyline for light photographs.
@MainActor private final class PinInsertionMark: NSView {
  var after = false
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func draw(_ dirtyRect: NSRect) {
    let rect = CGRect(x: after ? bounds.maxX - 6 : bounds.minX + 3,
      y: bounds.minY + 7, width: 3, height: max(0, bounds.height - 14))
    NSColor.black.withAlphaComponent(0.64).setFill()
    NSBezierPath(roundedRect: rect.insetBy(dx: -1, dy: -1), xRadius: 2.5, yRadius: 2.5).fill()
    NSColor.white.setFill()
    NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
  }
}

@MainActor class PinDropView: NSView {
  static let type = NSPasteboard.PasteboardType(PinnedImageDrag.typeIdentifier)
  weak var model: WorkbenchModel?
  private let target: (CGPoint) -> PinDropTarget
  private let overlay: Bool
  private(set) var targeted = false {
    didSet { if targeted != oldValue { targetChanged() } }
  }
  func targetChanged() { needsDisplay = true }
  var isFloatingTrashWell = false
  func resetDragTarget() { targeted = false }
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
  override func hitTest(_ point: NSPoint) -> NSView? {
    if isFloatingTrashWell,
      !PinStripAccessoryPolicy.contains(convert(point, from: superview), in: bounds)
    { return nil }
    return super.hitTest(point)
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
    guard let model else {
      resetDragTarget()
      return []
    }
    targeted =
      payload(sender).map { model.pinDropAction($0.0, target: $0.1) != PinDropAction.none } ?? false
    return targeted ? .generic : []
  }
  override func draggingExited(_ sender: NSDraggingInfo?) { resetDragTarget() }
  override func draggingEnded(_ sender: NSDraggingInfo) { resetDragTarget() }
  override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
    let accepted = update(sender) == .generic
    if accepted { sender.animatesToDestination = false }
    return accepted
  }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    resetDragTarget()
    guard let (data, target) = payload(sender) else { return false }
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
