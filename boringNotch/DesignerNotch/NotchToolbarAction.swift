import Foundation
import WorkbenchKit

struct NotchToolInformation {
  let label: String
  let help: String?
  let enabled: Bool

  init(_ label: String, help: String?, unavailable: String?) {
    self.label = label
    enabled = unavailable == nil
    self.help = unavailable.map { label + "\n" + $0 } ?? help
  }

  static func playback(_ state: AppleMusicPlayback?, busy: Bool, unavailable: String?) -> Self {
    guard let state, state != .stopped else {
      return Self("播放或暂停", help: nil, unavailable: unavailable ?? "当前没有可控制的曲目")
    }
    return musicControl(state.playPauseLabel, busy: busy, unavailable: unavailable)
  }

  static func musicControl(_ label: String, busy: Bool, unavailable: String? = nil) -> Self {
    Self(label, help: label, unavailable: unavailable ?? (busy ? "正在更新播放状态" : nil))
  }
}

/// Expanded navigation only exposes existing local workbench functions.
enum NotchToolbarAction: String, Identifiable {
  case library, eyedropper, screenshot, collapse, playPause, clipboard, terminal
  var id: Self { self }
  static let spacing: CGFloat = 8
  static func visible(
    left: Bool, expanded: Bool, availableWidth: CGFloat, buttonWidth: CGFloat,
    showsCollapse: Bool = false, compactMusic: Bool = false
  ) -> [Self] {
    if !left && compactMusic { return [.screenshot, .playPause] }
    if left {
      return expanded && buttonWidth > 0 && availableWidth >= 2 * buttonWidth + spacing
        ? [.library, .eyedropper] : [.eyedropper]
    }
    var actions: [Self] = [.screenshot]
    if expanded && buttonWidth > 0 {
      let navigationWidth = availableWidth - (showsCollapse ? buttonWidth + spacing : 0)
      if navigationWidth >= 2 * buttonWidth + spacing { actions.append(.clipboard) }
      if navigationWidth >= 3 * buttonWidth + 2 * spacing { actions.append(.terminal) }
    }
    if showsCollapse { actions.append(.collapse) }
    return actions
  }

  /// Clip the navigation tools as the wing retracts. Keep the camera-side button in place.
  static func toolsWidth(for actions: [Self], wingWidth: CGFloat, buttonWidth: CGFloat) -> CGFloat {
    guard actions.last == .collapse else { return wingWidth }
    let slot = buttonWidth + spacing
    let required = CGFloat(actions.count) * slot - spacing
    let outerInset = min(4, max(0, wingWidth - required))
    return max(buttonWidth, wingWidth - slot - outerInset)
  }
  var title: String {
    switch self {
    case .library: "灵感库"
    case .eyedropper: "取色"
    case .screenshot: ScreenshotFeedback.Action.capture.rawValue
    case .collapse: "折叠设计岛"
    case .playPause: "播放或暂停"
    case .clipboard: "剪贴板"
    case .terminal: "终端"
    }
  }
  func information(
    screenshot: ScreenshotFeedback.Action, hasRecentColors: Bool, unavailable: String?,
    terminalPhase: EmbeddedTerminalSession.Phase = .idle
  ) -> NotchToolInformation {
    let label = self == .screenshot ? screenshot.rawValue : title
    var help: String? = label
    var reason = unavailable
    // The history opens under the pointer before the system tooltip would cover its first row.
    if self == .eyedropper && hasRecentColors { help = nil }
    if self == .screenshot && screenshot == .capture { help = "区域截图并保存到灵感库" }
    if self == .terminal {
      switch terminalPhase {
      case .idle: break
      case .running: help = "聚焦当前终端"
      case .ending: reason = reason ?? "正在结束会话"
      case .exited, .failed: help = "重新打开终端"
      }
    }
    return NotchToolInformation(label, help: help, unavailable: reason)
  }

  var symbol: WorkbenchSymbol {
    switch self {
    case .library: .library
    case .eyedropper: .eyedropper
    case .screenshot: .screenshot
    case .collapse: .collapse
    case .playPause: .play
    case .clipboard: .clipboard
    case .terminal: .terminal
    }
  }
  var symbolSize: CGFloat {
    switch self {
    case .screenshot: 12
    case .eyedropper: 13
    default: 14
    }
  }
  var tab: Int? {
    switch self {
    case .library: 1
    case .clipboard: 4
    case .terminal: 3
    case .eyedropper, .screenshot, .collapse, .playPause: nil
    }
  }
}
