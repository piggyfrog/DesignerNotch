import AppKit
import SwiftUI

@MainActor final class InspirationLibraryWindow: NSWindowController, NSWindowDelegate {
  private let prompts: ImagePromptCoordinator
  private var previousPolicy: NSApplication.ActivationPolicy?

  init(session: WorkbenchSession) {
    prompts = session.imagePrompts
    let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame.size
    let frame = NSRect(x: 0, y: 0, width: min(1180, (visible?.width ?? 1240) - 60),
      height: min(764, (visible?.height ?? 824) - 60))
    let window = NSWindow(contentRect: frame,
      styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    WorkbenchAppearance.apply(to: window)
    window.title = "灵感库"
    window.identifier = NSUserInterfaceItemIdentifier("inspiration-library")
    window.contentMinSize = NSSize(width: 820, height: 500)
    window.isReleasedWhenClosed = false
    window.collectionBehavior = [.managed, .fullScreenPrimary]
    window.titlebarAppearsTransparent = true
    window.titlebarSeparatorStyle = .none
    window.backgroundColor = NSColor(LibraryStyle.chrome)
    let host = PromiseAwareHostingView(rootView: InspirationLibraryView(
      model: session.model, prompts: session.imagePrompts, folders: session.inspirationFolders,
      management: session.libraryManagement, openGuide: session.onRequestGuide))
    host.workbenchSession = session
    host.sizingOptions = []
    window.contentView = host
    super.init(window: window)
    window.delegate = self
    if !window.setFrameUsingName("DesignerNotch.InspirationLibrary") { window.center() }
    window.setFrameAutosaveName("DesignerNotch.InspirationLibrary")
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func bringToFront() {
    guard let window else { return }
    if previousPolicy == nil {
      previousPolicy = NSApp.activationPolicy()
      NSApp.setActivationPolicy(.regular)
    }
    if window.isMiniaturized { window.deminiaturize(nil) }
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
  }

  func windowWillClose(_ notification: Notification) {
    if prompts.showing && prompts.editingInLibraryWindow { prompts.dismiss() }
    if let previousPolicy { NSApp.setActivationPolicy(previousPolicy) }
    previousPolicy = nil
  }
}
