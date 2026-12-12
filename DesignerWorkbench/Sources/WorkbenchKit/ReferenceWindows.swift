import AppKit
import Combine
import ImageIO
import IslandCore

@MainActor enum ReferenceScreenAreas {
  static func current() -> [CGRect] {
    NSScreen.screens.map { screen in
      let visible = screen.visibleFrame
      let top = min(visible.maxY, screen.frame.maxY - screen.safeAreaInsets.top)
      return CGRect(
        x: visible.minX, y: visible.minY, width: visible.width,
        height: max(0, top - visible.minY))
    }
  }
}

@MainActor protocol ReferenceWindowHosting: AnyObject {
  func show()
  func hide()
  func dismiss()
  func constrainToScreens()
  func setImageDescription(_ description: String?)
}

enum ReferenceWindowHideReason: Hashable { case screenLock, islandConcealed, screenshot }

@MainActor final class ReferenceWindowCoordinator {
  typealias Factory = (
    ReferenceWindowState, WorkbenchModel,
    @escaping (ReferenceWindowState) -> Void, @escaping () -> Void
  ) -> any ReferenceWindowHosting
  private weak var model: WorkbenchModel?
  private let factory: Factory
  private let workAreas: () -> [CGRect]
  private var store: ReferenceWindowStore?
  private var records: [ReferenceWindowState] = []
  private var windows: [UUID: any ReferenceWindowHosting] = [:]
  private var imageDescriptions: [UUID: String] = [:]
  private var saveTask: Task<Void, Never>?
  private var subscriptions = Set<AnyCancellable>()
  private var hiddenReasons: Set<ReferenceWindowHideReason> = []
  private var hidden: Bool { !hiddenReasons.isEmpty }
  private var stopped = false
  init(
    model: WorkbenchModel,
    workAreas: @escaping () -> [CGRect] = { ReferenceScreenAreas.current() },
    factory: @escaping Factory = { state, model, changed, closed in
      ReferenceImagePanel(state: state, model: model, changed: changed, closed: closed)
    }
  ) {
    self.model = model
    self.workAreas = workAreas
    self.factory = factory
    do {
      let store = try ReferenceWindowStore(
        file: model.root.appendingPathComponent("reference-windows.json"),
        writeAccess: { [weak model] in model?.mayWrite == true })
      self.store = store
      records = store.items
    } catch { model.referenceNotice = "无法读取参考窗设置。" }
    model.$items.dropFirst().sink { [weak self] _ in
      Task { @MainActor [weak self] in self?.reconcile() }
    }.store(in: &subscriptions)
    publishCounts()
  }
  @discardableResult func open(_ id: UUID, at point: CGPoint? = nil, restoring: Bool = false)
    -> Bool
  {
    guard let model, !stopped else { return false }
    if let point, !point.x.isFinite || !point.y.isFinite { return false }
    // The island may be folded while its image row is available by hover. A completed
    // local pin placement may resume that UI concealment; screen lock still wins.
    let resumesFromFold = point != nil && !restoring && hiddenReasons == [.islandConcealed]
    guard !hidden || resumesFromFold else {
      WorkbenchInteractionLog.record("reference-open-rejected hidden")
      return false
    }
    if let window = windows[id] {
      if resumesFromFold {
        setHidden(false, reason: .islandConcealed)
      } else {
        window.show()
      }
      return true
    }
    guard windows.count < 4 else {
      WorkbenchInteractionLog.record("reference-open-rejected capacity")
      model.referenceNotice = "最多同时打开 4 个参考窗。"
      return false
    }
    guard restoring || model.isPinned(id), let file = model.pinnedFile(id),
      let pixelSize = ReferenceImageDetails.size(file), ThumbnailLoader.load(file) != nil
    else {
      WorkbenchInteractionLog.record("reference-open-rejected source")
      model.referenceNotice = "无法打开参考图。请重新导入。"
      return false
    }
    var record =
      records.first(where: { $0.id == id })
      ?? ReferenceWindowState(id: id, frame: CGRect(x: 120, y: 160, width: 380, height: 360))
    record.frame = ReferenceFrameGeometry.fitted(
      record.frame, imageSize: pixelSize, to: workAreas())
    if let point {
      record.frame.origin = CGPoint(
        x: point.x - record.frame.width / 2,
        y: point.y - record.frame.height / 2)
    } else if !records.contains(where: { $0.id == id }), let area = workAreas().first {
      record.frame.origin = CGPoint(
        x: area.maxX - record.frame.width - 24, y: area.maxY - record.frame.height - 24)
    }
    record.frame = ReferenceFrameGeometry.fitted(
      record.frame, imageSize: pixelSize, to: workAreas())
    record.isOpen = true
    let window = factory(
      record, model, { [weak self] in self?.changed($0) }, { [weak self] in self?.closed(id) })
    if resumesFromFold { setHidden(false, reason: .islandConcealed) }
    window.setImageDescription(imageDescriptions[id])
    windows[id] = window
    upsert(record)
    model.referenceNotice =
      store == nil || !model.mayWrite
      ? "无法保存参考窗位置。" : nil
    flush()
    publishCounts()
    window.show()
    return true
  }
  func updateImageDescriptions(_ descriptions: [UUID: String]) {
    guard !stopped else { return }
    let old = imageDescriptions
    imageDescriptions = descriptions
    for (id, window) in windows where old[id] != descriptions[id] {
      window.setImageDescription(descriptions[id])
    }
  }
  func restore() {
    guard !stopped else { return }
    let pending = records.filter(\.isOpen).map(\.id)
    for id in pending where windows[id] == nil { _ = open(id, restoring: true) }
  }
  private func upsert(_ record: ReferenceWindowState) {
    records.removeAll { $0.id == record.id }
    if record.isOpen {
      while records.filter(\.isOpen).count >= 4,
        let pending = records.firstIndex(where: { $0.isOpen && windows[$0.id] == nil })
      {
        records[pending].isOpen = false
      }
    }
    if records.count >= 24, let closed = records.firstIndex(where: { !$0.isOpen }) {
      records.remove(at: closed)
    }
    if records.count < 24 { records.append(record) }
  }
  private func changed(_ record: ReferenceWindowState) {
    guard windows[record.id] != nil, record.isValid else { return }
    upsert(record)
    saveTask?.cancel()
    saveTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(250))
      if !Task.isCancelled { self?.flush() }
    }
  }
  private func closed(_ id: UUID) {
    windows.removeValue(forKey: id)
    if let index = records.firstIndex(where: { $0.id == id }) { records[index].isOpen = false }
    flush()
    publishCounts()
  }
  @discardableResult func closeAllOpenWindows() -> Bool {
    guard !stopped, !windows.isEmpty else { return false }
    let closing = windows
    windows.removeAll()
    for index in records.indices where closing[records[index].id] != nil {
      records[index].isOpen = false
    }
    for window in closing.values { window.dismiss() }
    flush()
    publishCounts()
    return true
  }
  func reconcile() {
    guard !stopped, let model else { return }
    let current = Set(model.items.map(\.id))
    let missing = Set(records.map(\.id)).subtracting(current)
    guard !missing.isEmpty else { return }
    for id in missing {
      let window = windows.removeValue(forKey: id)
      window?.dismiss()
    }
    records.removeAll { missing.contains($0.id) }
    flush()
    publishCounts()
  }
  func setHidden(_ hidden: Bool, reason: ReferenceWindowHideReason = .screenLock) {
    let wasHidden = self.hidden
    if hidden { hiddenReasons.insert(reason) } else { hiddenReasons.remove(reason) }
    guard wasHidden != self.hidden else { return }
    for window in windows.values {
      if self.hidden {
        window.hide()
      } else {
        window.constrainToScreens()
        window.show()
      }
    }
  }
  func screensChanged() { for window in windows.values { window.constrainToScreens() } }
  func flush() {
    guard !stopped else { return }
    saveTask?.cancel()
    saveTask = nil
    guard let model, let store else { return }
    guard model.mayWrite else {
      if !records.isEmpty { model.referenceNotice = "无法保存参考窗设置。" }
      return
    }
    do { try store.save(records) } catch {
      model.referenceNotice = "无法保存参考窗设置。"
    }
  }
  func shutdown() {
    guard !stopped else { return }
    flush()
    stopped = true
    // Keep isOpen for explicit restoration next launch; close never touches shelf files.
    let existing = Array(windows.values)
    windows.removeAll()
    for window in existing { window.dismiss() }
    publishCounts()
  }
  private func publishCounts() {
    model?.referenceOpenCount = windows.count
    model?.referenceRestoreCount = records.filter { $0.isOpen && windows[$0.id] == nil }.count
  }
}

/// Exact source proportions (including EXIF orientation), without full-resolution decoding.
enum ReferenceImageDetails {
  static func size(_ file: URL) -> CGSize? {
    guard let version = ThumbnailFileVersion.read(file),
      let source = CGImageSourceCreateWithURL(
        file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
      let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let w = p[kCGImagePropertyPixelWidth] as? Double,
      let h = p[kCGImagePropertyPixelHeight] as? Double,
      w.isFinite, h.isFinite, w > 0, h > 0, w * h <= 64_000_000,
      ThumbnailFileVersion.read(file) == version
    else { return nil }
    let rotated = (5...8).contains(p[kCGImagePropertyOrientation] as? Int ?? 1)
    return CGSize(width: rotated ? h : w, height: rotated ? w : h)
  }
}

@MainActor
private final class ReferenceImagePanel: NSPanel, NSWindowDelegate, ReferenceWindowHosting {
  private var record: ReferenceWindowState
  private var pixelSize: CGSize
  private let changed: (ReferenceWindowState) -> Void
  private let closed: () -> Void
  private var surface: ReferenceImageSurface!
  private var correctingFrame = false
  private var closing = false
  init(
    state: ReferenceWindowState, model: WorkbenchModel,
    changed: @escaping (ReferenceWindowState) -> Void, closed: @escaping () -> Void
  ) {
    record = state
    self.changed = changed
    self.closed = closed
    pixelSize =
      model.pinnedFile(state.id).flatMap(ReferenceImageDetails.size)
      ?? CGSize(width: state.frame.width - 8, height: state.frame.height - 8)
    super.init(
      contentRect: state.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    title = (model.items.first(where: { $0.id == state.id })?.title ?? "参考图") + " · 悬浮参考"
    level = .floating
    isFloatingPanel = true
    hidesOnDeactivate = false
    becomesKeyOnlyIfNeeded = true
    isReleasedWhenClosed = false
    isOpaque = false
    backgroundColor = .clear
    alphaValue = 1
    isMovable = false
    isMovableByWindowBackground = false
    hasShadow = true
    acceptsMouseMovedEvents = true
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    WorkbenchAppearance.apply(to: self)
    surface = ReferenceImageSurface(
      model: model, id: state.id, pixelSize: pixelSize,
      frameChanged: { [weak self] frame in self?.apply(frame) },
      sizeChanged: { [weak self] size in
        self?.pixelSize = size
        self?.constrainToScreens()
      },
      close: { [weak self] in self?.performClose(nil) })
    contentView = surface
    delegate = self
  }
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
  override func performClose(_ sender: Any?) { close() }
  func show() {
    orderFrontRegardless()
    surface.syncHover()
  }
  func setImageDescription(_ description: String?) { surface.setImageDescription(description) }
  func hide() {
    surface.suspend()
    orderOut(nil)
  }
  func dismiss() {
    closing = true
    delegate = nil
    surface.shutdown()
    super.close()
  }
  private func apply(_ frame: CGRect) {
    guard !closing else { return }
    correctingFrame = true
    setFrame(frame, display: true)
    record.frame = frame
    changed(record)
    invalidateShadow()
    correctingFrame = false
  }
  func windowWillClose(_ notification: Notification) {
    guard !closing else { return }
    surface.cancelInteraction(restore: false)
    record.frame = ReferenceFrameGeometry.fitted(
      frame, imageSize: pixelSize, to: ReferenceScreenAreas.current())
    changed(record)
    closing = true
    surface.shutdown()
    closed()
  }
  func windowDidBecomeKey(_ notification: Notification) { surface.refresh() }
  func windowDidResignKey(_ notification: Notification) {
    WorkbenchInteractionLog.record("reference-resigned-key")
    surface.cancelInteraction(restore: true)
    surface.syncHover()
  }
  func windowDidMove(_ notification: Notification) {
    if !correctingFrame && !surface.interacting { constrainToScreens() }
  }
  func constrainToScreens() {
    guard !closing, !correctingFrame else { return }
    surface.cancelInteraction(restore: false)
    apply(
      ReferenceFrameGeometry.fitted(frame, imageSize: pixelSize, to: ReferenceScreenAreas.current())
    )
  }
}

@MainActor private final class ReferenceCloseButton: NSButton {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func draw(_ dirtyRect: NSRect) {
    guard let c = NSGraphicsContext.current?.cgContext else { return }
    ReferenceBadgeDrawing.draw(
      .close, in: bounds, color: isHighlighted ? NSColor.darkGray.cgColor : NSColor.black.cgColor,
      context: c)
  }
}

/// Shared by the floating surface and the native reference-placement drag preview.
@MainActor enum ReferenceBadgeDrawing {
  static func draw(
    _ icon: WorkbenchSymbol, in rect: CGRect, color: CGColor = NSColor.black.cgColor,
    context: CGContext
  ) {
    context.saveGState()
    defer { context.restoreGState() }
    context.setFillColor(color)
    context.fillEllipse(in: rect)
    let extent = min(rect.width, rect.height) * 0.56
    guard extent > 0, let image = icon.nativeImage(size: extent)?
      .withSymbolConfiguration(.init(paletteColors: [.white])),
      image.size.width > 0, image.size.height > 0 else { return }
    image.isTemplate = false
    let scale = min(extent / image.size.width, extent / image.size.height)
    let width = image.size.width * scale
    let height = image.size.height * scale
    let previous = NSGraphicsContext.current
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    defer { NSGraphicsContext.current = previous }
    image.draw(in: CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height))
  }
  static func dragPreview(_ pixels: CGImage) -> NSImage {
    let fit = min(110 / CGFloat(pixels.width), 110 / CGFloat(pixels.height))
    let size = CGSize(
      width: max(36, CGFloat(pixels.width) * fit + 6),
      height: max(36, CGFloat(pixels.height) * fit + 6))
    let c = CGContext(
      data: nil, width: Int(size.width * 2), height: Int(size.height * 2), bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: 2, y: 2)
    c.setFillColor(NSColor.black.cgColor)
    let bounds = CGRect(origin: .zero, size: size)
    c.addPath(ReferenceFrameGeometry.outerPath(in: bounds))
    c.fillPath()
    c.saveGState()
    c.addPath(ReferenceFrameGeometry.innerPath(in: bounds, borderWidth: 3))
    c.clip()
    c.clear(bounds)
    let imageSize = CGSize(width: CGFloat(pixels.width) * fit, height: CGFloat(pixels.height) * fit)
    c.draw(
      pixels,
      in: CGRect(
        x: (size.width - imageSize.width) / 2, y: (size.height - imageSize.height) / 2,
        width: imageSize.width, height: imageSize.height))
    c.restoreGState()
    draw(
      .pin, in: CGRect(x: size.width - 23, y: size.height - 23, width: 20, height: 20),
      context: c)
    return NSImage(cgImage: c.makeImage()!, size: size)
  }
}

@MainActor private final class ReferenceImageSurface: NSView {
  private weak var model: WorkbenchModel?
  private let id: UUID
  private var pixelSize: CGSize
  private let frameChanged: (CGRect) -> Void
  private let sizeChanged: (CGSize) -> Void
  private let closeAction: () -> Void
  private let closeButton = ReferenceCloseButton()
  private var image: NSImage?
  private var imageDescription: String?
  private var request: ThumbnailRequest?
  private var imageTask: Task<Void, Never>?
  private var subscription: AnyCancellable?
  private var tracking: NSTrackingArea?
  private var hovering = false
  private var gesture: ReferenceFrameGesture?
  private var stopped = false
  var interacting: Bool { gesture != nil }
  init(
    model: WorkbenchModel, id: UUID, pixelSize: CGSize,
    frameChanged: @escaping (CGRect) -> Void, sizeChanged: @escaping (CGSize) -> Void,
    close: @escaping () -> Void
  ) {
    self.model = model
    self.id = id
    self.pixelSize = pixelSize
    self.frameChanged = frameChanged
    self.sizeChanged = sizeChanged
    closeAction = close
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = ReferenceFrameGeometry.cornerRadius
    layer?.masksToBounds = true
    autoresizingMask = [.width, .height]
    closeButton.target = self
    closeButton.action = #selector(closeReference)
    closeButton.isBordered = false
    closeButton.setAccessibilityLabel("关闭悬浮参考图")
    closeButton.toolTip = "关闭参考图"
    addSubview(closeButton)
    setAccessibilityRole(.image)
    setAccessibilityLabel("悬浮参考图：" + (model.items.first(where: { $0.id == id })?.title ?? "图片"))
    subscription = model.objectWillChange.sink { [weak self] _ in
      Task { @MainActor [weak self] in self?.refresh() }
    }
    refresh()
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
  override var acceptsFirstResponder: Bool { true }
  override var needsPanelToBecomeKey: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    updateBadge()
    needsDisplay = true
  }
  override func updateTrackingAreas() {
    if let tracking { removeTrackingArea(tracking) }
    tracking = NSTrackingArea(
      rect: .zero,
      options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
      owner: self, userInfo: nil)
    addTrackingArea(tracking!)
    super.updateTrackingAreas()
  }
  override func mouseEntered(with event: NSEvent) {
    hovering = true
    updateBadge()
  }
  override func mouseExited(with event: NSEvent) {
    hovering = false
    updateBadge()
  }
  override func mouseMoved(with event: NSEvent) {
    hovering = true
    updateBadge()
    updateCursor(convert(event.locationInWindow, from: nil))
  }
  override func cursorUpdate(with event: NSEvent) {
    updateCursor(convert(event.locationInWindow, from: nil))
  }
  private func updateCursor(_ point: CGPoint) {
    if ReferenceFrameGeometry.closeContains(point, in: bounds, visible: !closeButton.isHidden) {
      NSCursor.arrow.set()
      return
    }
    if gesture?.showsPin == true {
      NSCursor.closedHand.set()
      return
    }
    let hit = gesture?.mode ?? ReferenceFrameGeometry.hit(point, in: bounds)
    switch hit {
    case .resize(let edges):
      if edges.contains(.left) || edges.contains(.right) {
        NSCursor.resizeLeftRight.set()
      } else {
        NSCursor.resizeUpDown.set()
      }
    case .move: NSCursor.openHand.set()
    case .none: NSCursor.arrow.set()
    }
  }
  func syncHover() {
    if let window {
      hovering = bounds.contains(
        convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil))
    } else {
      hovering = false
    }
    updateBadge()
  }
  func suspend() {
    cancelInteraction(restore: true)
    hovering = false
    updateBadge()
  }
  private func updateBadge() {
    closeButton.frame = ReferenceFrameGeometry.badgeRect(in: bounds)
    closeButton.isHidden = stopped || !hovering || gesture != nil
    needsDisplay = true
  }
  override func hitTest(_ point: NSPoint) -> NSView? {
    let local = convert(point, from: superview)
    guard ReferenceFrameGeometry.outerPath(in: bounds).contains(local) else { return nil }
    if ReferenceFrameGeometry.closeContains(local, in: bounds, visible: !closeButton.isHidden) {
      return closeButton
    }
    return self
  }
  override func mouseDown(with event: NSEvent) {
    guard let window,
      let mode = ReferenceFrameGeometry.hit(convert(event.locationInWindow, from: nil), in: bounds)
    else { return }
    WorkbenchInteractionLog.record("reference-pointer-down")
    window.makeKey()
    window.makeFirstResponder(self)
    gesture = ReferenceFrameGesture(
      frame: window.frame, pointer: window.convertPoint(toScreen: event.locationInWindow), mode: mode, imageSize: pixelSize)
    updateBadge()
  }
  override func mouseDragged(with event: NSEvent) {
    guard var current = gesture, let window else { return }
    WorkbenchInteractionLog.record("reference-pointer-dragged")
    let updated = current.update(
      pointer: window.convertPoint(toScreen: event.locationInWindow), areas: ReferenceScreenAreas.current())
    gesture = current
    if let updated { frameChanged(updated) }
    updateBadge()
    updateCursor(convert(event.locationInWindow, from: nil))
  }
  override func mouseUp(with event: NSEvent) {
    guard var current = gesture else { return }
    WorkbenchInteractionLog.record("reference-pointer-up")
    let frame = current.finish(cancelled: false, areas: ReferenceScreenAreas.current())
    gesture = nil
    frameChanged(frame)
    hovering = bounds.contains(convert(event.locationInWindow, from: nil))
    updateBadge()
    updateCursor(convert(event.locationInWindow, from: nil))
  }
  func cancelInteraction(restore: Bool) {
    guard var current = gesture else { return }
    gesture = nil
    if restore {
      frameChanged(current.finish(cancelled: true, areas: ReferenceScreenAreas.current()))
    }
    updateBadge()
  }
  override func cancelOperation(_ sender: Any?) {
    if gesture != nil { cancelInteraction(restore: true) } else { closeAction() }
  }
  override func keyDown(with event: NSEvent) {
    if event.keyCode == 53 { cancelOperation(nil) } else { super.keyDown(with: event) }
  }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.modifierFlags.contains(.command),
      event.charactersIgnoringModifiers?.lowercased() == "w"
    {
      closeAction()
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
  @objc private func closeReference() { closeAction() }
  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = NSMenu()
    let reload = menu.addItem(
      withTitle: "重新载入图片", action: #selector(reloadImage), keyEquivalent: "")
    reload.target = self
    let close = menu.addItem(
      withTitle: "关闭参考图", action: #selector(closeReference), keyEquivalent: "")
    close.target = self
    return menu
  }
  @objc private func reloadImage() {
    request = nil
    refresh()
  }
  func setImageDescription(_ description: String?) {
    guard description != imageDescription else { return }
    imageDescription = description
    needsDisplay = true
  }
  func refresh() {
    guard !stopped, let model else { return }
    let next = ThumbnailRequest(file: model.pinnedFile(id), revision: model.assetRevision)
    guard next != request else { return }
    request = next
    imageTask?.cancel()
    image = nil
    needsDisplay = true
    imageTask = Task { @MainActor [weak self] in
      let pixels: CGImage?
      if let file = next.file {
        pixels = await ThumbnailPipeline.shared.load(file, maxPixelSize: 1600)
      } else {
        pixels = nil
      }
      guard !Task.isCancelled, let self, !self.stopped, self.request == next else { return }
      if let pixels {
        self.image = NSImage(
          cgImage: pixels, size: CGSize(width: pixels.width, height: pixels.height))
        if let file = next.file, let size = ReferenceImageDetails.size(file), size != self.pixelSize
        {
          self.cancelInteraction(restore: false)
          self.pixelSize = size
          self.sizeChanged(size)
        }
      }
      self.needsDisplay = true
    }
  }
  func shutdown() {
    stopped = true
    gesture = nil
    imageTask?.cancel()
    subscription = nil
    closeButton.isHidden = true
  }
  override func draw(_ dirtyRect: NSRect) {
    guard let c = NSGraphicsContext.current?.cgContext else { return }
    c.clear(bounds)
    c.setFillColor(NSColor.black.cgColor)
    c.addPath(ReferenceFrameGeometry.outerPath(in: bounds))
    c.addPath(ReferenceFrameGeometry.innerPath(in: bounds))
    c.fillPath(using: .evenOdd)
    c.saveGState()
    c.addPath(ReferenceFrameGeometry.innerPath(in: bounds))
    c.clip()
    if let image {
      let inner = bounds.insetBy(
        dx: ReferenceFrameGeometry.border, dy: ReferenceFrameGeometry.border)
      let scale = min(inner.width / image.size.width, inner.height / image.size.height)
      let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
      image.draw(
        in: CGRect(
          x: inner.midX - size.width / 2, y: inner.midY - size.height / 2, width: size.width,
          height: size.height))
      if hovering, gesture == nil, !stopped, let imageDescription {
        ReferenceDescriptionBadge.draw(imageDescription, in: bounds)
      }
    } else {
      NSColor.black.setFill()
      bounds.insetBy(dx: 4, dy: 4).fill()
      let text = NSAttributedString(
        string: "图片暂不可用",
        attributes: [
          .foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: 11),
        ])
      text.draw(at: CGPoint(x: 12, y: max(8, bounds.midY - 6)))
    }
    c.restoreGState()
    if gesture?.showsPin == true {
      ReferenceBadgeDrawing.draw(
        .pin, in: ReferenceFrameGeometry.badgeRect(in: bounds), context: c)
    }
  }
}
