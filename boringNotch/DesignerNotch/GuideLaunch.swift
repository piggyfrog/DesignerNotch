import AppKit
import WorkbenchKit

/// Read the old installation markers before WorkbenchSession creates its lease
/// and shelf. Never inspect a user's documents or use a library as a flag file.
@MainActor enum GuideLaunch {
  private static let presented = "DesignerNotch.DidPresentGuide"

  static func prepare(root: URL, defaults: UserDefaults = .standard,
    arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
    if defaults.object(forKey: presented) == nil {
      let existing = defaults.object(forKey: NotchDisplaySet.hardwareSizeKey) != nil
        || defaults.object(forKey: AppUpdateController.historyKey) != nil
        || [".writer-lock", "Shelf"].contains {
          FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path)
        }
      // Keep a first launch pending across background saves or library recovery.
      defaults.set(existing, forKey: presented)
    }
    return pending(defaults: defaults) && !arguments.contains(DesignerNotchChromeHost.captureLaunchArgument)
  }

  static func pending(defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: presented) != nil && !defaults.bool(forKey: presented)
  }

  static func didPresent(defaults: UserDefaults = .standard) {
    defaults.set(true, forKey: presented)
  }

  static func canPresent(in session: WorkbenchSession?, application: NSApplication) -> Bool {
    handoffIssue(in: session, application: application) == nil
  }

  static func handoffIssue(in session: WorkbenchSession?, application: NSApplication) -> String? {
    guard let session else { return "资料库正在准备中，请稍后再试。" }
    if session.isScreenInteracting { return "请先结束截图或取色，再打开灵感库。" }
    if session.isPresentingDialog || application.modalWindow != nil ||
        application.windows.contains(where: { $0.attachedSheet != nil }) {
      return "请先处理已打开的对话框，再打开灵感库。"
    }
    return nil
  }

  /// Use the screen of the keyboard command, or the menu the user clicked.
  static func targetScreen(in app: NSApplication) -> NSScreen? {
    if app.currentEvent?.type == .keyDown, let screen = app.keyWindow?.screen { return screen }
    let point = NSEvent.mouseLocation
    return NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
  }

  /// The library becomes a regular Mac app while its window is open. Put
  /// replay in Help as well as the status item, without a global key monitor.
  static func helpMenu(target: AnyObject, action: Selector) -> NSMenu {
    let menu = NSMenu(title: "帮助")
    let replay = menu.addItem(withTitle: "使用指南…", action: action, keyEquivalent: "/")
    replay.keyEquivalentModifierMask = .command
    replay.target = target
    return menu
  }
}
