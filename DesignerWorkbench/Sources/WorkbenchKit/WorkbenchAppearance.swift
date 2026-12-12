import AppKit

/// App-local appearance policy. Never changes the macOS appearance preference.
@MainActor public enum WorkbenchAppearance {
  public static var dark: NSAppearance { NSAppearance(named: .darkAqua)! }
  public static func apply(to application: NSApplication) { application.appearance = dark }
  public static func apply(to window: NSWindow) { window.appearance = dark }
  /// Resolve explicitly so reduced-transparency surfaces stay dark even in a light host.
  public static var opaqueBackground: NSColor {
    var result = NSColor(white: 0.12, alpha: 1)
    dark.performAsCurrentDrawingAppearance {
      result = NSColor.windowBackgroundColor.usingColorSpace(.deviceRGB) ?? result
    }
    return result
  }
}
