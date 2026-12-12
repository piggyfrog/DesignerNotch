import AppKit

public enum WorkbenchApplicationSupport {
  @MainActor public static func statusBarIcon() -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 15), flipped: true) { _ in
      NSColor.black.setFill()
      let island = NSBezierPath(roundedRect: NSRect(x: 1, y: 2, width: 16, height: 6),
        xRadius: 3, yRadius: 3)
      let notch = NSBezierPath(roundedRect: NSRect(x: 6.25, y: 0, width: 5.5, height: 5.1),
        xRadius: 1.5, yRadius: 1.5)
      NSGraphicsContext.saveGraphicsState()
      island.addClip()
      island.append(notch)
      island.windingRule = .evenOdd
      island.fill()
      NSGraphicsContext.restoreGraphicsState()

      NSBezierPath(ovalIn: NSRect(x: 7.65, y: 10.2, width: 2.7, height: 2.7)).fill()
      return true
    }
    image.isTemplate = true
    image.accessibilityDescription = "设计岛"
    return image
  }

  /// Standard responder-chain editing actions, invoked only by the user's keyboard/menu action.
  @MainActor public static func installEditingMenu(applicationName: String) {
    let main = NSMenu()
    let appItem = NSMenuItem()
    let app = NSMenu()
    app.addItem(
      withTitle: "退出 " + applicationName, action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q")
    appItem.submenu = app
    main.addItem(appItem)
    let editItem = NSMenuItem()
    let edit = NSMenu(title: "编辑")
    edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
    let redo = edit.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "z")
    redo.keyEquivalentModifierMask = [.command, .shift]
    edit.addItem(.separator())
    for (title, action, key) in [
      ("剪切", "cut:", "x"), ("复制", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a"),
    ] {
      edit.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
    }
    editItem.submenu = edit
    main.addItem(editItem)
    let windowItem = NSMenuItem()
    let window = NSMenu(title: "窗口")
    window.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    window.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    window.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
    window.addItem(.separator())
    windowItem.submenu = window
    main.addItem(windowItem)
    NSApp.mainMenu = main
    NSApp.windowsMenu = window
  }
}
