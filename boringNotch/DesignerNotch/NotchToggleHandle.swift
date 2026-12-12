import AppKit
import WorkbenchKit

/// A local window inside the camera reservation; no global event tap or click replay.
@MainActor final class NotchToggleHandle: NSView {
  var usesHardwareRegion = false { didSet { needsDisplay = true } }
  var hoverChanged: ((Bool) -> Void)?
  weak var workbenchSession: WorkbenchSession?
  var dropEntered: (() -> Void)?
  var toggle: () -> Bool
  var singleClick: (() -> Bool)?
  var canSingleClick: (() -> Bool)?
  var musicCard: (() -> Bool)?
  private var pendingSingleClick: Task<Void, Never>?
  private var down: CGPoint?
  private var hovering = false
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
    return NativeWorkbenchDrop.accept(sender.draggingPasteboard, session: workbenchSession, pinImages: true)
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
    hovering = true
    needsDisplay = true
    hoverChanged?(true)
  }
  override func mouseExited(with event: NSEvent) {
    hovering = false
    needsDisplay = true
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
    if usesHardwareRegion {
      // A tiny nonzero alpha keeps native window hit-testing without a visible recovery bar.
      // Hardware visibility and physical input still need real-device confirmation.
      NSColor.black.withAlphaComponent(0.01).setFill()
      bounds.fill()
      return
    }
    NSColor.black.setFill()
    NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
    if hovering {
      NSColor.white.withAlphaComponent(0.45).setFill()
      NSBezierPath(
        roundedRect: CGRect(x: bounds.midX - 14, y: bounds.midY - 1, width: 28, height: 2),
        xRadius: 1, yRadius: 1
      ).fill()
    }
  }
}
