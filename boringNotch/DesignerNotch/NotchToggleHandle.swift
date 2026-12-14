import AppKit
import WorkbenchKit

/// The persistent entry for a physical or virtual notch.
@MainActor final class NotchToggleHandle: NSView {
  var showsBlackNotch = false {
    didSet {
      guard showsBlackNotch != oldValue else { return }
      setAccessibilityLabel(showsBlackNotch ? "设计岛入口" : "刘海控制")
      setAccessibilityHelp(showsBlackNotch ? "悬停显示灵感条，双击打开工作台" : "单击显示图钉栏工具")
      needsDisplay = true
    }
  }
  var hoverChanged: ((Bool) -> Void)?
  weak var workbenchSession: WorkbenchSession?
  var dropEntered: (() -> Void)?
  var toggle: () -> Bool
  var singleClick: (() -> Bool)?
  var canSingleClick: (() -> Bool)?
  var musicCard: (() -> Bool)?
  private var pendingSingleClick: Task<Void, Never>?
  private var down: CGPoint?
  private var tracking: NSTrackingArea?
  init(toggle: @escaping () -> Bool) {
    self.toggle = toggle
    super.init(frame: .zero)
    setAccessibilityRole(.button)
    setAccessibilityLabel("刘海控制")
    setAccessibilityHelp("单击显示图钉栏工具")
    setAccessibilityCustomActions([
      NSAccessibilityCustomAction(name: "双击收起或展开设计岛", target: self,
        selector: #selector(accessibilityToggle)),
      NSAccessibilityCustomAction(name: "打开音乐播放卡", target: self,
        selector: #selector(accessibilityMusic))
    ])
    registerForDraggedTypes(NativeWorkbenchDrop.types)
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func isAccessibilityElement() -> Bool { true }
  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    guard sender.draggingSource == nil, NativeWorkbenchDrop.canRead(sender.draggingPasteboard),
      workbenchSession != nil else { return [] }
    dropEntered?()
    return .copy
  }
  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    sender.draggingSource == nil && NativeWorkbenchDrop.canRead(sender.draggingPasteboard) ? .copy : []
  }
  override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    draggingUpdated(sender) == .copy
  }
  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    guard sender.draggingSource == nil, let workbenchSession else { return false }
    return NativeWorkbenchDrop.accept(sender.draggingPasteboard, session: workbenchSession,
      pinImages: true, chromeNotchTarget: true)
  }
  override func updateTrackingAreas() {
    if let tracking { removeTrackingArea(tracking) }
    tracking = NSTrackingArea(
      rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self,
      userInfo: nil)
    addTrackingArea(tracking!)
    super.updateTrackingAreas()
  }
  override func mouseEntered(with event: NSEvent) {
    hoverChanged?(true)
  }
  override func mouseExited(with event: NSEvent) {
    hoverChanged?(false)
  }
  override func mouseDown(with event: NSEvent) { down = convert(event.locationInWindow, from: nil) }
  override func mouseUp(with event: NSEvent) {
    let start = down
    down = nil
    let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
    let point = convert(event.locationInWindow, from: nil)
    let clickCount = event.clickCount
    guard (1...2).contains(clickCount), NotchToggleClickPolicy.accepts(
      clickCount: clickCount, button: event.buttonNumber,
      hasModifiers: !modifiers.isEmpty, down: start, up: point,
      bounds: bounds, expectedClickCount: clickCount)
    else { return }
    pendingSingleClick?.cancel()
    pendingSingleClick = nil
    if clickCount == 2 {
      _ = toggle()
    } else if canSingleClick?() == true {
      // Wait for a possible double click so the side tools never flash before folding.
      pendingSingleClick = Task { @MainActor [weak self] in
        do { try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval)) } catch { return }
        guard let self else { return }
        self.pendingSingleClick = nil
        _ = self.singleClick?()
      }
    }
  }

  func cancelPendingClick() {
    pendingSingleClick?.cancel()
    pendingSingleClick = nil
  }

  override func accessibilityPerformPress() -> Bool {
    canSingleClick?() == true ? (singleClick?() ?? false) : toggle()
  }

  @objc private func accessibilityToggle() -> Bool { toggle() }
  @objc private func accessibilityMusic() -> Bool { musicCard?() ?? false }

  override func draw(_ dirtyRect: NSRect) {
    if !showsBlackNotch {
      // A small alpha keeps the physical notch's native hit region active.
      NSColor.black.withAlphaComponent(0.01).setFill()
      bounds.fill()
      return
    }
    guard let context = NSGraphicsContext.current?.cgContext else { return }
    context.setFillColor(NSColor.black.cgColor)
    context.addPath(IslandOutlineGeometry.blackEntryPath(in: bounds))
    context.fillPath()
  }
}
