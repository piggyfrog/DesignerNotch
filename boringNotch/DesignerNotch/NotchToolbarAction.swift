import Foundation
import WorkbenchKit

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
    let hasCollapse = !left && showsCollapse
    let primary: [Self] = left ? [.eyedropper] : hasCollapse ? [.screenshot, .collapse] : [.screenshot]
    guard expanded, buttonWidth > 0 else { return primary }
    let navigationWidth = availableWidth - (hasCollapse ? buttonWidth + spacing : 0)
    if !left && navigationWidth >= 3 * buttonWidth + 2 * spacing {
      return primary + [.clipboard, .terminal]
    }
    if navigationWidth >= 2 * buttonWidth + spacing {
      return left ? [.library] + primary : primary + [.clipboard]
    }
    return primary
  }
  var title: String {
    switch self {
    case .library: "灵感库"
    case .eyedropper: "取色"
    case .screenshot: "区域截屏"
    case .collapse: "折叠设计岛"
    case .playPause: "播放或暂停"
    case .clipboard: "剪贴板"
    case .terminal: "终端"
    }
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
