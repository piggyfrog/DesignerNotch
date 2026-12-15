import AppKit
import Combine
import IslandCore
import SwiftUI

extension PinStripAccessoryMode {
  var actionHelp: String? {
    switch self {
    case .hidden: nil
    case .paste: "粘贴到剪贴板库"
    case .dragTrash: "拖入以取消固定，素材保留在灵感库"
    case .clipboardCancel: "取消固定和入库，保留剪贴板副本"
    }
  }
}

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
    let pending = model.latestClipboardCountdown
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
    let seconds = pending?.secondsRemaining(at: model.clipboardNow) ?? 0
    let pendingID = pending?.id
    if mode != previousMode || panel?.frame != frame { targetView?.resetDragTarget() }
    // Countdown ticks should not restart a tooltip already under the pointer.
    if targetView?.toolTip != mode.actionHelp { targetView?.toolTip = mode.actionHelp }
    let actionMode = mode
    host?.rootView = PinStripAccessoryContent(
      mode: mode, seconds: seconds, pendingID: pendingID,
      perform: { [weak self, weak model] in
        guard let self, let model else { return }
        let currentPending = model.latestClipboardCountdown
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
          .accessibilityLabel("拖入以取消固定，素材保留在灵感库")
      } else if mode == .paste {
        Button(action: perform) {
          WorkbenchGlyph(.paste, size: 17).frame(width: 21, height: 21)
        }.accessibilityLabel("粘贴到剪贴板库")
      } else if mode == .clipboardCancel {
        Button(action: perform) {
          VStack(spacing: 1) {
            WorkbenchGlyph(.trash, size: 14).frame(width: 17, height: 17)
            Text("\(seconds) 秒").font(.system(size: 9, weight: .medium, design: .monospaced))
          }
        }
          .accessibilityLabel("取消固定和入库，保留剪贴板副本，剩余 \(seconds) 秒")
          .disabled(seconds == 0)
          .id(pendingID)
      }
    }
    .buttonStyle(PinAccessoryButtonStyle())
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .foregroundStyle(.white)
    .preferredColorScheme(.dark)
  }
}

private struct PinAccessoryButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    PinAccessoryButtonFace(configuration: configuration)
  }
}

private struct PinAccessoryButtonFace: View {
  let configuration: ButtonStyleConfiguration
  @State private var hovering = false
  @Environment(\.isEnabled) private var enabled
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let shape = Circle().inset(by: 1)
    let highlight = configuration.isPressed ? 0.28 : contrast == .increased ? 0.22 : 0.14
    let active = enabled && (hovering || configuration.isPressed)
    configuration.label
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(shape.fill(.white.opacity(active ? highlight : 0)))
      .contentShape(shape)
      .onHover { hovering = $0 }
      .onDisappear { hovering = false }
  }
}
