import Foundation

enum IslandConcealment: Equatable { case visible, folded, hidden }
struct IslandPresentationSnapshot: Equatable {
  let expanded: Bool
  let pinned: Bool
  let pinStripVisible: Bool
  let selectedTab: Int
  var compactMusicPinned = false
}
/// Transient presentation only. No shelf, pins, drafts or reference files are copied/deleted.
struct IslandVisibilityState: Equatable {
  private(set) var mode: IslandConcealment = .visible
  private(set) var saved: IslandPresentationSnapshot?
  var isConcealed: Bool { mode != .visible }
  var hasTrigger: Bool { mode != .hidden }
  @discardableResult mutating func conceal(
    _ snapshot: IslandPresentationSnapshot,
    completely: Bool = false, blocked: Bool = false
  ) -> Bool {
    guard !blocked else { return false }
    if mode == .visible { saved = snapshot }
    mode = completely ? .hidden : .folded
    return true
  }
  mutating func restore() -> IslandPresentationSnapshot? {
    guard isConcealed else { return nil }
    let snapshot = saved
    saved = nil
    mode = .visible
    return snapshot
  }
}

enum NotchToggleClickPolicy {
  static func accepts(
    clickCount: Int, button: Int, hasModifiers: Bool,
    down: CGPoint?, up: CGPoint, bounds: CGRect, expectedClickCount: Int = 2
  ) -> Bool {
    guard clickCount == expectedClickCount, button == 0, !hasModifiers, let down,
      bounds.contains(down), bounds.contains(up)
    else { return false }
    return hypot(up.x - down.x, up.y - down.y) < 4
  }
}
