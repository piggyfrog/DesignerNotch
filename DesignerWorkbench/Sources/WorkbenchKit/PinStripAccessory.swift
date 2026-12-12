import AppKit
import Combine
import IslandCore
import SwiftUI

extension WorkbenchSession {
  /// The shell supplies AppKit global coordinates. Storage and drag validation stay in WorkbenchKit.
  public func configurePinStripAccessory(frame: CGRect?, level: Int) {
    if model.pinStripAccessory == nil {
      guard frame != nil else { return }
      model.pinStripAccessory = PinStripAccessoryCoordinator(model: model)
    }
    model.pinStripAccessory?.configure(frame: frame, level: level)
  }
  public func pinStripAccessoryContains(_ point: CGPoint) -> Bool {
    model.pinStripAccessory?.contains(point) == true
  }
}

@MainActor final class PinStripAccessoryCoordinator {
  private weak var model: WorkbenchModel?
  private var panel: PinStripAccessoryPanel?
  private var targetView: PinDropView?
  private var host: NSHostingView<PinStripAccessoryContent>?
  private var configuredFrame: CGRect?
  private var windowLevel = NSWindow.Level.floating.rawValue
  private var subscriptions = Set<AnyCancellable>()
  private(set) var mode: PinStripAccessoryMode = .hidden

  init(model: WorkbenchModel) {
    self.model = model
    Publishers.CombineLatest4(
      model.$activePinDrag, model.$clipboardIntents, model.$clipboardNow,
      model.$clipboardPasteOfferRevision
    )
    .sink { [weak self] _, _, _, _ in
      // Published values arrive before the stored properties commit.
      Task { @MainActor [weak self] in self?.refresh() }
    }.store(in: &subscriptions)
  }
  func configure(frame: CGRect?, level: Int) {
    guard configuredFrame != frame || windowLevel != level else { return }
    configuredFrame = frame
    windowLevel = level
    refresh()
  }
  func contains(_ point: CGPoint) -> Bool {
    guard let panel, panel.isVisible, mode != .hidden else { return false }
    let local = CGPoint(x: point.x - panel.frame.minX, y: point.y - panel.frame.minY)
    return PinStripAccessoryPolicy.contains(
      local, in: CGRect(origin: .zero, size: panel.frame.size))
  }
  func refresh() {
    guard let model else {
      panel?.orderOut(nil)
      return
    }
    let pending = model.clipboardIntents.last(where: { $0.phase == .pending })
    let previousMode = mode
    mode = PinStripAccessoryPolicy.mode(
      dragIntent: model.activePinDrag?.intent,
      hasPendingClipboard: pending != nil, pasteOffered: model.clipboardPasteOfferRevision != nil,
      stripVisible: configuredFrame != nil)
    guard let frame = configuredFrame, mode != .hidden else {
      targetView?.resetDragTarget()
      panel?.orderOut(nil)
      return
    }
    if mode == .dragTrash, previousMode == .dragTrash, let panel, panel.isVisible,
      panel.frame == frame, panel.level.rawValue == windowLevel
    { return }
    if panel == nil {
      let window = PinStripAccessoryPanel(
        contentRect: frame,
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      window.isOpaque = false
      window.backgroundColor = .clear
      window.hasShadow = true
      window.hidesOnDeactivate = false
      window.isReleasedWhenClosed = false
      window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
      window.title = "图钉栏操作"
      let target = PinDropView(model: model, target: { _ in .trash })
      target.isFloatingTrashWell = true
      let hosting = NSHostingView(
        rootView: PinStripAccessoryContent(
          mode: .hidden, seconds: 0, pendingID: nil, perform: {}))
      target.setContent(hosting)
      window.contentView = target
      targetView = target
      host = hosting
      panel = window
    }
    let seconds =
      pending.map { max(0, Int(ceil($0.deadline.timeIntervalSince(model.clipboardNow)))) } ?? 0
    let pendingID = pending?.id
    if mode != previousMode || panel?.frame != frame { targetView?.resetDragTarget() }
    targetView?.toolTip =
      mode == .dragTrash
      ? "拖入以取消固定" : mode == .paste ? "粘贴到剪贴板库" : "取消固定"
    let actionMode = mode
    host?.rootView = PinStripAccessoryContent(
      mode: mode, seconds: seconds, pendingID: pendingID,
      perform: { [weak self, weak model] in
        guard let self, let model else { return }
        let currentPending = model.clipboardIntents.last(where: { $0.phase == .pending })
        let currentMode = PinStripAccessoryPolicy.mode(
          dragIntent: model.activePinDrag?.intent, hasPendingClipboard: currentPending != nil,
          pasteOffered: model.clipboardPasteOfferRevision != nil, stripVisible: self.configuredFrame != nil)
        guard currentMode == actionMode else { return }
        if actionMode == .paste {
          model.pauseClipboard(false, reason: "concealed")
          model.importClipboard { message in
            Self.showPasteProblem(message, model: model)
          }
        } else if let pendingID,
          PinStripAccessoryPolicy.canCancelPending(pendingID, latestIntent: currentPending, at: Date())
        {
          model.cancelClipboardPin(pendingID)
        }
      })
    guard let panel else { return }
    panel.level = NSWindow.Level(rawValue: windowLevel)
    if panel.frame != frame { panel.setFrame(frame, display: false) }
    if !panel.isVisible { panel.orderFrontRegardless() }
    if mode == .dragTrash && previousMode != .dragTrash {
      targetView?.displayIfNeeded()
      WorkbenchInteractionLog.record("pin-trash-target-visible")
    }
  }

  private static func showPasteProblem(_ message: String, model: WorkbenchModel) {
    model.clipboardNotice = message
    let wasPresenting = model.presentingDialog
    model.presentingDialog = true
    defer { model.presentingDialog = wasPresenting }
    let alert = NSAlert()
    alert.messageText = "无法粘贴"
    alert.informativeText = message
    alert.alertStyle = .warning
    alert.addButton(withTitle: "关闭")
    WorkbenchAppearance.apply(to: alert.window)
    NSApp.activate(ignoringOtherApps: true)
    alert.runModal()
  }
}

@MainActor private final class PinStripAccessoryPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

private struct PinStripAccessoryContent: View {
  let mode: PinStripAccessoryMode
  let seconds: Int
  let pendingID: UUID?
  let perform: () -> Void
  var body: some View {
    Group {
      if mode == .dragTrash {
        WorkbenchGlyph(.trash, size: 17).frame(width: 21, height: 21)
          .accessibilityLabel("拖入以取消固定")
      } else if mode == .paste {
        Button(action: perform) {
          WorkbenchGlyph(.paste, size: 17).frame(width: 21, height: 21)
            .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Circle())
        }.buttonStyle(.plain).accessibilityLabel("粘贴到剪贴板库")
      } else if mode == .clipboardCancel {
        Button(action: perform) {
          VStack(spacing: 1) {
            WorkbenchGlyph(.trash, size: 14).frame(width: 17, height: 17)
            Text("\(seconds) 秒").font(.system(size: 9, weight: .medium, design: .monospaced))
          }.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Circle())
        }.buttonStyle(.plain)
          .accessibilityLabel("取消固定，剩余 \(seconds) 秒")
          .id(pendingID)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .foregroundStyle(.white)
    .preferredColorScheme(.dark)
  }
}
