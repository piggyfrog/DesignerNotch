import AppKit

public enum WorkbenchApplicationSupport {
  @MainActor public static func statusBarIcon() -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 15), flipped: true) { _ in
      NSColor.black.setFill()
      // The notch and signal paths from DesignerNotchIcon.svg, without its tile.
      let scale: CGFloat = 16 / 616
      func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
        NSPoint(x: 9 + (x - 512) * scale, y: 7.5 + (y - 544) * scale)
      }
      let island = NSBezierPath()
      island.move(to: point(320, 356))
      island.line(to: point(372, 356))
      island.curve(to: point(468, 460), controlPoint1: point(420, 356), controlPoint2: point(384, 460))
      island.line(to: point(556, 460))
      island.curve(to: point(652, 356), controlPoint1: point(640, 460), controlPoint2: point(604, 356))
      island.line(to: point(704, 356))
      island.appendArc(withCenter: point(704, 472), radius: 116 * scale, startAngle: -90, endAngle: 90)
      island.line(to: point(320, 588))
      island.appendArc(withCenter: point(320, 472), radius: 116 * scale, startAngle: 90, endAngle: 270)
      island.close()
      island.fill()
      NSBezierPath(ovalIn: NSRect(origin: point(464, 636),
        size: NSSize(width: 96 * scale, height: 96 * scale))).fill()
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
