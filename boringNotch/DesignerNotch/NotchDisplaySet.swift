import AppKit
import CoreGraphics

struct NotchDisplay {
  let id: CGDirectDisplayID
  var mirrorSource: CGDirectDisplayID = kCGNullDirectDisplay
  var isMirrored = false
  var layout: NotchLayout

  var showsBlackNotch: Bool { !layout.hasNotch || isMirrored }
}

struct NotchDisplaySet {
  static let hardwareSizeKey = "HardwareNotchSize"
  static let defaultNotchSize = CGSize(width: 185, height: 32)
  let displays: [NotchDisplay]
  let notchSize: CGSize

  init(connected: [NotchDisplay], rememberedSize: CGSize? = nil) {
    let hardware = connected.first { $0.layout.hasNotch }?.layout
    notchSize = hardware.map { CGSize(width: $0.hardwareWidth, height: $0.safeTop) }
      ?? rememberedSize ?? Self.defaultNotchSize

    let ids = Set(connected.map(\.id))
    var primaryIDs = Set<CGDirectDisplayID>()
    var available: [NotchDisplay] = []
    for var display in connected {
      let primary = display.mirrorSource == kCGNullDirectDisplay ? display.id : display.mirrorSource
      // Prefer the primary NSScreen when AppKit also lists its mirror.
      guard primary == display.id || !ids.contains(primary) else { continue }
      guard primaryIDs.insert(primary).inserted,
        !available.contains(where: { $0.layout.screen == display.layout.screen })
      else { continue }
      if !display.layout.hasNotch { display.layout.virtualNotchSize = notchSize }
      available.append(display)
    }
    displays = available
  }

  func preferredDisplay(retaining id: CGDirectDisplayID?) -> NotchDisplay? {
    displays.first { $0.id == id } ?? displays.first { $0.layout.hasNotch } ?? displays.first
  }

  @MainActor static func current() -> Self {
    let connected = NSScreen.screens.compactMap { screen -> NotchDisplay? in
      guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
      else { return nil }
      let id = number.uint32Value
      let left = screen.auxiliaryTopLeftArea
      let right = screen.auxiliaryTopRightArea
      let width = left.flatMap { left in right.map { max(0, $0.minX - left.maxX) } } ?? 0
      let midpoint = left.flatMap { left in right.map { ($0.minX + left.maxX) / 2 } }
      return NotchDisplay(id: id, mirrorSource: CGDisplayMirrorsDisplay(id),
        isMirrored: CGDisplayIsInMirrorSet(id) != 0,
        layout: NotchLayout(screen: screen.frame, visible: screen.visibleFrame,
          safeTop: screen.safeAreaInsets.top, hardwareWidth: width,
          hardwareMidX: midpoint, backingScale: screen.backingScaleFactor))
    }
    let preferences = UserDefaults.standard
    let stored = preferences.array(forKey: hardwareSizeKey) as? [Double]
    let rememberedSize: CGSize? = if let stored, stored.count == 2,
      (1...500).contains(stored[0]), (1...100).contains(stored[1]) {
      CGSize(width: stored[0], height: stored[1])
    } else { nil }
    let configuration = Self(connected: connected, rememberedSize: rememberedSize)
    if connected.contains(where: { $0.layout.hasNotch }), configuration.notchSize != rememberedSize {
      preferences.set([Double(configuration.notchSize.width), Double(configuration.notchSize.height)], forKey: hardwareSizeKey)
    }
    return configuration
  }
}
