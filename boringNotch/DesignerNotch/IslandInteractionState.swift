import Foundation

enum IslandInteractionMode: Equatable {
  case closed, strip, expanded, music, musicCompact
  var isMusic: Bool { self == .music || self == .musicCompact }
}

/// Display state only: never removes images, pins, drafts or reference records.
struct IslandInteractionState: Equatable {
  static let exitDelay: TimeInterval = 1.5
  static let clipboardRevealDuration: TimeInterval = 4
  private(set) var mode: IslandInteractionMode = .closed
  private(set) var toolbarShown = false
  private(set) var exitDeadline: TimeInterval?
  private var clipboardRevealDeadline: TimeInterval?
  private(set) var showsStripActions = false
  private(set) var waitsForPointerExit = false
  private(set) var compactMusicPinned = false
  private(set) var compactPinsVisible = false
  var hasImages: Bool

  init(hasImages: Bool = false) {
    self.hasImages = hasImages
  }

  var needsIdleTransition: Bool {
    if mode == .musicCompact { return compactPinsVisible }
    return mode != .music && (waitsForPointerExit || toolbarShown || mode != .closed)
  }

  var cameraDoubleClickOpensMain: Bool { mode == .closed }

  mutating func pointerEntered() {
    guard !waitsForPointerExit else { return }
    if mode == .closed && hasImages { mode = .strip }
    if mode == .musicCompact { compactPinsVisible = true }
    toolbarShown = true
    exitDeadline = nil
    clipboardRevealDeadline = nil
  }

  mutating func pointerExited(at time: TimeInterval) {
    waitsForPointerExit = false
    if mode == .music || (mode == .musicCompact && !compactPinsVisible) { return }
    if mode == .closed {
      toolbarShown = false
      exitDeadline = nil
      return
    }
    if exitDeadline == nil {
      exitDeadline = max(time + Self.exitDelay, clipboardRevealDeadline ?? time)
    }
  }

  mutating func cancelExit() { exitDeadline = nil }

  @discardableResult mutating func advance(to time: TimeInterval) -> Bool {
    guard let deadline = exitDeadline, time >= deadline else { return false }
    dismissToRestingMode()
    return true
  }

  mutating func openMain() { reveal(.expanded) }
  mutating func showStrip() { reveal(.strip) }
  mutating func openMusic() { reveal(.music) }
  mutating func closeMusic() {
    guard mode.isMusic else { return }
    if mode == .musicCompact { compactMusicPinned = false }
    reveal(compactMusicPinned ? .musicCompact : .strip)
  }

  mutating func toggleMusicSize() {
    guard mode.isMusic else { return }
    if mode == .music { reveal(.musicCompact, showCompactPins: true) }
    else { reveal(.music) }
  }

  @discardableResult mutating func foldFromToolbar() -> Bool {
    guard mode != .closed else { return false }
    close()
    return true
  }

  @discardableResult mutating func revealClipboardOffer(at time: TimeInterval) -> Bool {
    guard mode == .closed || (mode == .musicCompact && !compactPinsVisible) else { return false }
    reveal(mode == .musicCompact ? .musicCompact : .strip, showCompactPins: true)
    clipboardRevealDeadline = time + Self.clipboardRevealDuration
    return true
  }

  mutating func dragEntered() {
    if mode == .musicCompact {
      pointerEntered()
      return
    }
    reveal(mode == .expanded ? .expanded : .strip)
  }

  mutating func imageAdded(hasImages: Bool) {
    self.hasImages = hasImages
    if hasImages && !mode.isMusic { reveal(mode == .expanded ? .expanded : .strip) }
  }

  mutating func close() {
    compactMusicPinned = false
    reveal(.closed)
  }

  @discardableResult mutating func closeOnOutsideClick() -> Bool {
    guard mode != .closed, mode != .musicCompact else { return false }
    if mode == .music { closeMusic() } else { dismissToRestingMode() }
    return true
  }

  @discardableResult mutating func cameraSingleClick() -> Bool {
    guard mode != .closed else { return false }
    showsStripActions.toggle()
    exitDeadline = nil
    return true
  }

  mutating func cameraDoubleClick() {
    if cameraDoubleClickOpensMain {
      openMain()
    } else {
      close()
      // A double-click must visibly close the island while the pointer remains on the camera.
      waitsForPointerExit = true
    }
  }

  mutating func stripBlankDoubleClick() { if mode == .strip { openMain() } }

  mutating func settle() { reveal(compactMusicPinned ? .musicCompact : hasImages ? .strip : .closed) }

  mutating func restore(expanded: Bool, stripVisible: Bool, compactMusicPinned: Bool = false) {
    self.compactMusicPinned = compactMusicPinned
    if expanded { reveal(.expanded) }
    else if compactMusicPinned { reveal(.musicCompact, showCompactPins: stripVisible) }
    else { reveal(stripVisible ? .strip : .closed) }
  }

  private mutating func dismissToRestingMode() {
    reveal(compactMusicPinned ? .musicCompact : .closed)
  }

  private mutating func reveal(_ destination: IslandInteractionMode, showCompactPins: Bool = false) {
    let showPins = destination == .musicCompact && showCompactPins
    if mode != destination || (compactPinsVisible && !showPins) { showsStripActions = false }
    if destination == .musicCompact { compactMusicPinned = true }
    compactPinsVisible = showPins
    mode = destination
    toolbarShown = destination != .closed
    exitDeadline = nil
    clipboardRevealDeadline = nil
    waitsForPointerExit = false
  }
}
