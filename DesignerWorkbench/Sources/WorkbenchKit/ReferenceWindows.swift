import AppKit
import Combine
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
  func place(at point: CGPoint, in areas: [CGRect])
  func hide()
  func dismiss()
  func constrainToScreens()
  func setImageDescription(_ description: String?)
}

enum ReferenceWindowHideReason: Hashable { case screenLock, islandConcealed, screenshot }

enum ReferenceAction: Equatable {
  case open, show, full, hidden
  var available: Bool { self == .open || self == .show }

  var menuTitle: String {
    switch self {
    case .open: "打开悬浮参考图"
    case .show: "显示已打开的参考图"
    case .full: "悬浮参考图（已达 \(ReferenceWindowStore.openLimit) 张上限）"
    case .hidden: "悬浮参考图（暂不可用）"
    }
  }
  var unavailableReason: String? {
    switch self {
    case .open, .show: nil
    case .full: "已打开 \(ReferenceWindowStore.openLimit) 张参考图，请先关闭一张"
    case .hidden: "参考图暂时隐藏，恢复显示后可用"
    }
  }
}

@MainActor final class ReferenceWindowCoordinator {
  typealias Factory = (
    ReferenceWindowState, WorkbenchModel, ReferenceImageDetails,
    @escaping (ReferenceWindowState) -> Void, @escaping () -> Void
  ) -> any ReferenceWindowHosting
  private weak var model: WorkbenchModel?
  private let factory: Factory
  private let workAreas: () -> [CGRect]
  private var store: ReferenceWindowStore?
  private var records: [ReferenceWindowState] = []
  private var windows: [UUID: any ReferenceWindowHosting] = [:]
  private var imageTags: [UUID: [String]] = [:]
  private var saveTask: Task<Void, Never>?
  private var subscriptions = Set<AnyCancellable>()
  private var hiddenReasons: Set<ReferenceWindowHideReason> = []
  private var hidden: Bool { !hiddenReasons.isEmpty }
  private var stopped = false
  init(
    model: WorkbenchModel,
    workAreas: @escaping () -> [CGRect] = { ReferenceScreenAreas.current() },
    factory: @escaping Factory = { state, model, details, changed, closed in
      ReferenceImagePanel(state: state, model: model, details: details, changed: changed, closed: closed)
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
      guard self?.records.isEmpty == false else { return }
      Task { @MainActor [weak self] in self?.reconcile() }
    }.store(in: &subscriptions)
    publishCounts()
  }
  func action(for id: UUID, placement: Bool) -> ReferenceAction {
    // Only a deliberate placement can resume a folded island. Lock and capture still win.
    guard !stopped, !hidden || (placement && hiddenReasons == [.islandConcealed]) else { return .hidden }
    if windows[id] != nil { return .show }
    return windows.count < ReferenceWindowStore.openLimit ? .open : .full
  }

  @discardableResult func open(
    _ id: UUID, at point: CGPoint? = nil, restoring: Bool = false, preview: PinDragThumbnail? = nil
  ) -> Bool {
    guard let model, !stopped else { return false }
    if let point, !point.x.isFinite || !point.y.isFinite { return false }
    let action = action(for: id, placement: point != nil && !restoring)
    guard action != .hidden else {
      WorkbenchInteractionLog.record("reference-open-rejected hidden")
      return false
    }
    let resumesFromFold = hidden
    if let window = windows[id] {
      if let point { window.place(at: point, in: workAreas()) }
      if resumesFromFold {
        setHidden(false, reason: .islandConcealed)
      } else {
        window.show()
      }
      return true
    }
    guard action != .full else {
      WorkbenchInteractionLog.record("reference-open-rejected capacity")
      model.referenceNotice = action.unavailableReason
      return false
    }
    guard restoring || model.isPinned(id), let file = model.pinnedFile(id),
      let details = ReferenceImageDetails(file: file, revision: model.assetRevision, preview: preview)
    else {
      WorkbenchInteractionLog.record("reference-open-rejected source")
      model.referenceNotice = "无法打开参考图。请重新导入。"
      return false
    }
    let pixelSize = details.pixelSize
    var record =
      records.first(where: { $0.id == id })
      ?? ReferenceWindowState(id: id, frame: CGRect(x: 120, y: 160, width: 380, height: 360))
    let areas = workAreas()
    if let point {
      record.frame = ReferenceFrameGeometry.placed(record.frame, at: point, imageSize: pixelSize, in: areas)
    } else {
      record.frame = ReferenceFrameGeometry.fitted(record.frame, imageSize: pixelSize, to: areas)
      if !records.contains(where: { $0.id == id }), let area = areas.first {
        record.frame.origin = CGPoint(
          x: area.maxX - record.frame.width - 24, y: area.maxY - record.frame.height - 24)
        record.frame = ReferenceFrameGeometry.fitted(record.frame, imageSize: pixelSize, to: [area])
      }
    }
    record.isOpen = true
    let window = factory(
      record, model, details, { [weak self] in self?.changed($0) }, { [weak self] in self?.closed(id) })
    if resumesFromFold { setHidden(false, reason: .islandConcealed) }
    window.setImageDescription(badgeText(for: id))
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
  private func badgeText(for id: UUID) -> String? {
    guard let labels = imageTags[id], !labels.isEmpty else { return nil }
    return labels.prefix(3).joined(separator: PinnedImageDescriptionStore.labelSeparator)
  }

  func updateImageTags(_ tags: [UUID: [String]]) {
    guard !stopped else { return }
    // Share the immutable tag snapshot. Only open references need display strings.
    let old = imageTags
    imageTags = tags
    for (id, window) in windows where old[id]?.prefix(3) != tags[id]?.prefix(3) {
      window.setImageDescription(badgeText(for: id))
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
      while records.filter(\.isOpen).count >= ReferenceWindowStore.openLimit,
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
    guard !stopped, !records.isEmpty, let shelf = model?.store else { return }
    let missing = Set(records.lazy.map(\.id).filter { shelf.item(withID: $0) == nil })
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
    imageTags.removeAll()
    // Keep isOpen for explicit restoration next launch; close never touches shelf files.
    let existing = Array(windows.values)
    windows.removeAll()
    for window in existing { window.dismiss() }
    publishCounts()
  }
  private func publishCounts() {
    if windows.count < ReferenceWindowStore.openLimit,
      model?.referenceNotice == ReferenceAction.full.unavailableReason {
      model?.referenceNotice = nil
    }
    model?.referenceOpenCount = windows.count
    model?.referenceRestoreCount = records.filter { $0.isOpen && windows[$0.id] == nil }.count
  }
}

/// Exact source proportions (including EXIF orientation), without full-resolution decoding.
struct ReferenceImageDetails {
  let pixelSize: CGSize
  let thumbnail: PinDragThumbnail
  init?(file: URL, revision: UInt64, preview: PinDragThumbnail?) {
    guard let thumbnail = PinDragThumbnail.verified(for: file, revision: revision, reusing: preview),
      let pixelSize = Self.size(file), thumbnail.request.version?.matches(file) == true
    else { return nil }
    self.pixelSize = pixelSize
    self.thumbnail = thumbnail
  }
  static func size(_ file: URL) -> CGSize? {
    guard let metadata = ThumbnailLoader.metadata(file) else { return nil }
    return CGSize(width: metadata.pixelWidth, height: metadata.pixelHeight)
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
    state: ReferenceWindowState, model: WorkbenchModel, details: ReferenceImageDetails,
    changed: @escaping (ReferenceWindowState) -> Void, closed: @escaping () -> Void
  ) {
    record = state
    self.changed = changed
    self.closed = closed
    pixelSize = details.pixelSize
    super.init(
      contentRect: state.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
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
      model: model, id: state.id, pixelSize: pixelSize, preview: details.thumbnail,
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
  func place(at point: CGPoint, in areas: [CGRect]) {
    guard !closing, !correctingFrame else { return }
    surface.cancelInteraction(restore: false)
    apply(ReferenceFrameGeometry.placed(frame, at: point, imageSize: pixelSize, in: areas))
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
    if isVisible { surface.syncHover() }
  }
}

@MainActor private final class ReferenceCloseButton: NSButton {
  var hovering = false {
    didSet {
      guard hovering != oldValue else { return }
      toolTip = hovering ? "关闭参考图" : nil
      needsDisplay = true
    }
  }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func draw(_ dirtyRect: NSRect) {
    guard let c = NSGraphicsContext.current?.cgContext else { return }
    let fill = NSColor(white: isHighlighted ? 0.34 : hovering ? 0.22 : 0, alpha: 1)
    ReferenceBadgeDrawing.draw(.close, in: bounds, color: fill.cgColor, context: c)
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
    let style = ReferenceOverlayStyle()
    let inset = style.lineWidth / 2
    context.setStrokeColor(style.outline.cgColor)
    context.setLineWidth(style.lineWidth)
    context.strokeEllipse(in: rect.insetBy(dx: inset, dy: inset))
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

enum ReferenceOverlayState: Equatable {
  case hidden, details, closeHovered, moving

  var showsDetails: Bool { self == .details || self == .closeHovered }

  init(pointer: CGPoint?, in bounds: CGRect, gesture: ReferenceFrameGesture?) {
    if let gesture {
      self = gesture.showsPin ? .moving : .hidden
    } else if let pointer, ReferenceFrameGeometry.hit(pointer, in: bounds) != nil {
      self = ReferenceFrameGeometry.closeContains(pointer, in: bounds, visible: true)
        ? .closeHovered : .details
    } else {
      self = .hidden
    }
  }
}

@MainActor public enum ReferenceResizeCursor {
  public static func cursor(for edges: ReferenceResizeEdges) -> NSCursor {
    if #available(macOS 15, *), let position = position(for: edges) {
      return .frameResize(position: position, directions: .all)
    }
    return fallback(for: edges)
  }

  @available(macOS 15, *)
  static func position(for edges: ReferenceResizeEdges) -> NSCursor.FrameResizePosition? {
    switch edges {
    case [.top, .left]: .topLeft
    case [.top, .right]: .topRight
    case [.bottom, .left]: .bottomLeft
    case [.bottom, .right]: .bottomRight
    case .top: .top
    case .bottom: .bottom
    case .left: .left
    case .right: .right
    default: nil
    }
  }

  static func fallback(for edges: ReferenceResizeEdges) -> NSCursor {
    switch edges {
    case [.top, .left], [.bottom, .right]: descending
    case [.top, .right], [.bottom, .left]: ascending
    case .top, .bottom: .resizeUpDown
    case .left, .right: .resizeLeftRight
    default: .arrow
    }
  }

  private static let descending = diagonal(rising: false)
  private static let ascending = diagonal(rising: true)

  // The public frame-resize cursors aren't available on macOS 14.
  private static func diagonal(rising: Bool) -> NSCursor {
    let image = NSImage(size: CGSize(width: 20, height: 20), flipped: false) { _ in
      func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: rising ? y : 20 - y) }
      let path = NSBezierPath()
      path.move(to: point(4, 4))
      path.line(to: point(16, 16))
      path.move(to: point(4, 10))
      path.line(to: point(4, 4))
      path.line(to: point(10, 4))
      path.move(to: point(10, 16))
      path.line(to: point(16, 16))
      path.line(to: point(16, 10))
      path.lineJoinStyle = .round
      path.lineCapStyle = .round
      NSColor.white.setStroke()
      path.lineWidth = 4
      path.stroke()
      NSColor.black.setStroke()
      path.lineWidth = 2
      path.stroke()
      return true
    }
    return NSCursor(image: image, hotSpot: CGPoint(x: 10, y: 10))
  }
}

@MainActor final class ReferenceImageSurface: NSView, NSViewToolTipOwner {
  private weak var model: WorkbenchModel?
  private let id: UUID
  private var pixelSize: CGSize
  private let frameChanged: (CGRect) -> Void
  private let sizeChanged: (CGSize) -> Void
  private let closeAction: () -> Void
  private let closeButton = ReferenceCloseButton()
  private(set) var image: NSImage? {
    didSet { updateBadges() }
  }
  private var imageDescription: String?
  private var badges: [ReferenceDescriptionBadge.Layout] = []
  private var missingBadge: ReferenceMissingImageBadge?
  private var request: ThumbnailRequest?
  private var imageTask: Task<Void, Never>?
  private var subscription: AnyCancellable?
  private var tracking: NSTrackingArea?
  private var overlay = ReferenceOverlayState.hidden
  private var gesture: ReferenceFrameGesture?
  private var stopped = false
  var interacting: Bool { gesture != nil }
  init(
    model: WorkbenchModel, id: UUID, pixelSize: CGSize, preview: PinDragThumbnail? = nil,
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
    closeButton.isHidden = true
    addSubview(closeButton)
    setAccessibilityRole(.image)
    subscription = model.$items.combineLatest(model.$assetRevision).dropFirst().sink { [weak self] _ in
      Task { @MainActor [weak self] in self?.refresh() }
    }
    refresh(preview: preview)
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { updateTitle() }
  }
  private func updateTitle() {
    let title = model?.store?.item(withID: id)?.title ?? "图片"
    let label = "悬浮参考图：" + title
    if accessibilityLabel() != label { setAccessibilityLabel(label) }
    let caption = title + " · 悬浮参考"
    if let window, window.title != caption { window.title = caption }
  }
  override var acceptsFirstResponder: Bool { true }
  override var needsPanelToBecomeKey: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    closeButton.frame = ReferenceFrameGeometry.badgeRect(in: bounds)
    updateBadges()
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
    mouseMoved(with: event)
  }
  override func mouseExited(with event: NSEvent) {
    updateOverlay(at: nil)
  }
  override func mouseMoved(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    updateOverlay(at: point)
    updateCursor(point)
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
    case .resize(let edges): ReferenceResizeCursor.cursor(for: edges).set()
    case .move: NSCursor.openHand.set()
    case .none: NSCursor.arrow.set()
    }
  }
  func syncHover() {
    updateOverlay(at: window.map {
      convert($0.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
    })
  }
  func suspend() {
    cancelInteraction(restore: true)
    updateOverlay(at: nil)
  }
  private func updateOverlay(at point: CGPoint?) {
    let next = stopped ? .hidden : ReferenceOverlayState(pointer: point, in: bounds, gesture: gesture)
    guard next != overlay else { return }
    // Moving between the image and close button only repaints the button.
    let detailsChanged = overlay.showsDetails != next.showsDetails
    if detailsChanged || overlay == .moving || next == .moving {
      needsDisplay = true
    }
    overlay = next
    if detailsChanged { updateBadges() }
    closeButton.isHidden = !next.showsDetails
    closeButton.hovering = next == .closeHovered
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
    updateOverlay(at: nil)
  }
  override func mouseDragged(with event: NSEvent) {
    guard var current = gesture, let window else { return }
    WorkbenchInteractionLog.record("reference-pointer-dragged")
    let updated = current.update(
      pointer: window.convertPoint(toScreen: event.locationInWindow), areas: ReferenceScreenAreas.current())
    gesture = current
    updateOverlay(at: nil)
    if let updated { frameChanged(updated) }
    updateCursor(convert(event.locationInWindow, from: nil))
  }
  override func mouseUp(with event: NSEvent) {
    guard var current = gesture, let window else { return }
    WorkbenchInteractionLog.record("reference-pointer-up")
    let screenPoint = window.convertPoint(toScreen: event.locationInWindow)
    let frame = current.finish(cancelled: false, areas: ReferenceScreenAreas.current())
    gesture = nil
    frameChanged(frame)
    // Fitting the released window to a screen can move it away from the pointer.
    let point = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
    updateOverlay(at: point)
    updateCursor(point)
  }
  func cancelInteraction(restore: Bool) {
    guard var current = gesture else { return }
    gesture = nil
    if restore {
      frameChanged(current.finish(cancelled: true, areas: ReferenceScreenAreas.current()))
    }
    syncHover()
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
  @objc private func copyReferenceImage() {
    // A reference can stay open after the user removes its pin.
    guard !stopped, let model, let item = model.store?.item(withID: id) else { return }
    model.copyImage(item)
  }
  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = NSMenu()
    menu.autoenablesItems = false
    let copy = menu.addItem(withTitle: "复制图片", action: #selector(copyReferenceImage), keyEquivalent: "")
    copy.target = self
    copy.isEnabled = !stopped && image != nil && model?.pinnedFile(id) != nil
    menu.addItem(.separator())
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
    updateBadges()
    if overlay.showsDetails { needsDisplay = true }
  }
  private func updateBadges() {
    if !badges.isEmpty || missingBadge != nil {
      removeAllToolTips()
      badges.removeAll()
      missingBadge = nil
    }
    let missing = image == nil && imageTask == nil && !stopped
    let help = image != nil ? imageDescription : missing ? ReferenceMissingImageBadge.help : nil
    if accessibilityHelp() != help { setAccessibilityHelp(help) }
    if missing {
      missingBadge = ReferenceMissingImageBadge(in: bounds)
      if let missingBadge, overlay.showsDetails {
        addToolTip(missingBadge.frame, owner: self, userData: nil)
      }
      return
    }
    guard !stopped, overlay.showsDetails, image != nil, let imageDescription else { return }
    badges = ReferenceDescriptionBadge.layout(imageDescription, in: bounds)
    for chip in badges {
      if let rect = chip.helpRect(in: bounds) {
        addToolTip(rect, owner: self, userData: nil)
      }
    }
  }
  func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
    userData data: UnsafeMutableRawPointer?) -> String {
    guard overlay == .details else { return "" }
    if let missingBadge, missingBadge.frame.contains(point) { return missingBadge.hoverHelp }
    for chip in badges {
      if let label = chip.help(at: point, in: bounds) { return label }
    }
    return ""
  }
  func refresh(preview: PinDragThumbnail? = nil) {
    guard !stopped, let model else { return }
    updateTitle()
    let next = ThumbnailRequest(file: model.pinnedFile(id), revision: model.assetRevision)
    guard next != request else { return }
    // Reactivation bumps the library revision even when these pixels haven't changed.
    if let request, request.file == next.file, request.version == next.version,
      image != nil || imageTask != nil { return }
    request = next
    imageTask?.cancel()
    guard let file = next.file, let version = next.version else {
      imageTask = nil
      image = nil
      needsDisplay = true
      return
    }
    let hasPreview = preview?.request == next
    if let preview, hasPreview {
      image = NSImage(cgImage: preview.image, size: .zero)
    }
    if hasPreview || image == nil { needsDisplay = true }
    imageTask = Task { @MainActor [weak self] in
      let pixels = await ThumbnailPipeline.shared.load(file, maxPixelSize: 1600)
      guard !Task.isCancelled, let self, !self.stopped, self.request == next else { return }
      self.imageTask = nil
      guard version.matches(file) else {
        self.refresh()
        return
      }
      if let pixels {
        if !hasPreview, let size = ReferenceImageDetails.size(file), size != self.pixelSize {
          self.cancelInteraction(restore: false)
          self.pixelSize = size
          self.sizeChanged(size)
        }
        self.image = NSImage(cgImage: pixels, size: .zero)
      } else {
        self.image = nil
      }
      self.needsDisplay = true
    }
    if image == nil { updateBadges() }
  }
  func shutdown() {
    stopped = true
    gesture = nil
    imageTask?.cancel()
    subscription = nil
    updateOverlay(at: nil)
  }
  var imageFrame: CGRect {
    // Both resolutions use the source aspect ratio, independent of thumbnail rounding.
    let inner = bounds.insetBy(dx: ReferenceFrameGeometry.border, dy: ReferenceFrameGeometry.border)
    guard !inner.isEmpty, pixelSize.width > 0, pixelSize.height > 0 else { return .zero }
    let scale = min(inner.width / pixelSize.width, inner.height / pixelSize.height)
    let size = CGSize(width: pixelSize.width * scale, height: pixelSize.height * scale)
    return CGRect(x: inner.midX - size.width / 2, y: inner.midY - size.height / 2,
      width: size.width, height: size.height)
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
      image.draw(in: imageFrame)
      ReferenceDescriptionBadge.draw(badges)
    } else {
      NSColor.black.setFill()
      bounds.insetBy(dx: 4, dy: 4).fill()
      missingBadge?.draw()
    }
    c.restoreGState()
    if overlay == .moving {
      ReferenceBadgeDrawing.draw(
        .pin, in: ReferenceFrameGeometry.badgeRect(in: bounds), context: c)
    }
  }
}
