import AppKit
import Combine
import SwiftUI
import WorkbenchKit

@main enum DesignerIslandApp {
  @MainActor static func main() {
    let application = NSApplication.shared
    let delegate = IslandDelegate()
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
  }
}

@MainActor final class IslandDelegate: NSObject, NSApplicationDelegate {
  var panel: IslandPanel!
  var statusItem: NSStatusItem!
  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.accessory)
    WorkbenchAppearance.apply(to: NSApp)
    WorkbenchApplicationSupport.installEditingMenu(applicationName: "设计岛")
    let session = WorkbenchSession(root: WorkbenchSession.dataRoot())
    session.startClipboardServices()
    panel = IslandPanel(session: session)
    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    statusItem.button?.image = WorkbenchApplicationSupport.statusBarIcon()
    statusItem.button?.target = self
    statusItem.button?.action = #selector(toggle)
    panel.showCompact()
  }
  func applicationWillTerminate(_ notification: Notification) { panel?.session.shutdown() }
  @objc func toggle() { panel.toggleExpanded() }
}

@MainActor final class IslandPanel: NSPanel, ObservableObject {
  @Published var expanded = false
  let session: WorkbenchSession
  private var subscriptions = Set<AnyCancellable>()
  init(session: WorkbenchSession) {
    self.session = session
    super.init(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    WorkbenchAppearance.apply(to: self)
    title = "设计岛"
    isReleasedWhenClosed = false
    isFloatingPanel = true
    level = .statusBar
    backgroundColor = .clear
    isOpaque = false
    hasShadow = true
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    isMovable = false
    hidesOnDeactivate = false
    contentView = NSHostingView(rootView: IslandView(panel: self, session: session))
    session.$isCapturing.dropFirst().sink { [weak self] capturing in
      Task { @MainActor [weak self] in
        guard let self, self.session.isCapturing == capturing else { return }
        if capturing {
          self.orderOut(nil)
        } else {
          self.expanded = true
          self.reposition()
          self.orderFrontRegardless()
        }
      }
    }.store(in: &subscriptions)
    NotificationCenter.default.addObserver(
      self, selector: #selector(reposition),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
  }
  override var canBecomeKey: Bool { true }
  func showCompact() {
    reposition()
    orderFrontRegardless()
  }
  func toggleExpanded() {
    expanded.toggle()
    reposition()
    if expanded {
      NSApp.activate(ignoringOtherApps: true)
      makeKeyAndOrderFront(nil)
    }
  }
  func collapse() {
    expanded = false
    reposition()
  }
  @objc func reposition() {
    guard
      let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main
        ?? NSScreen.screens.first
    else { return }
    let height: CGFloat = expanded ? min(420, screen.visibleFrame.height - 20) : 32
    let width: CGFloat = expanded ? min(520, screen.frame.width - 32) : 220
    let top =
      screen.frame.maxY
      - max(screen.safeAreaInsets.top, screen.frame.maxY - screen.visibleFrame.maxY)
    setFrame(
      NSRect(x: screen.frame.midX - width / 2, y: top - height, width: width, height: height),
      display: true)
  }
}

struct IslandView: View {
  @ObservedObject var panel: IslandPanel
  @ObservedObject var session: WorkbenchSession
  var body: some View {
    VStack(spacing: 0) {
      Button {
        panel.toggleExpanded()
      } label: {
        HStack(spacing: 8) {
          Text("设计岛").font(.system(size: 12, weight: .semibold))
          Image(systemName: panel.expanded ? "chevron.up" : "chevron.down").font(
            .system(size: 9, weight: .bold))
        }.frame(maxWidth: .infinity).frame(height: 32).contentShape(Rectangle())
      }.buttonStyle(.plain)
      if panel.expanded {
        DesignerWorkbenchView(session: session)
        Button("退出") {
          session.shutdown()
          NSApp.terminate(nil)
        }.font(.caption2).buttonStyle(.plain).padding(.bottom, 10)
      }
    }
    .foregroundStyle(.white).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(Color(white: 0.045)).clipShape(
      RoundedRectangle(cornerRadius: panel.expanded ? 24 : 16)
    ).preferredColorScheme(.dark)
  }
}
