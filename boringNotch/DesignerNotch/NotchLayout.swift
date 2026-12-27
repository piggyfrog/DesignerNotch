import Foundation
import IslandCore

enum NotchPresentation {
  case compact, pinnedStrip, expanded, musicCard, musicCompact
  var isMusic: Bool { self == .musicCard || self == .musicCompact }
  var showsPinStrip: Bool { self == .pinnedStrip || self == .expanded }
  var usesMenuBarSeam: Bool { self == .pinnedStrip || self == .musicCompact }

  func showsToolbarCollapse(playback: AppleMusicPlayback?) -> Bool {
    switch self {
    case .pinnedStrip: playback == .playing
    case .expanded, .musicCard: true
    case .compact, .musicCompact: false
    }
  }
}

struct NotchLayout {
  let screen: CGRect
  let visible: CGRect
  let safeTop: CGFloat
  let hardwareWidth: CGFloat
  var hardwareMidX: CGFloat? = nil
  var backingScale: CGFloat = 1
  var virtualNotchSize: CGSize? = nil

  var showsRecentColor = false
  var showsPaste = false
  var terminalExpanded = false
  var expandedPinStrip = false
  var toolbarExpanded = false
  var toolbarPinnedCount = 0
  var showsMusicActivity = false
  var showsFoldControl = false
  var showsPausedMusicWithPins = false
  var musicCommandFailed = false
  var alignsWithMenuBar = false

  static let recoveryBand: CGFloat = 12
  var toggleHandleFrame: CGRect {
    if hasNotch {
      return CGRect(
        x: centerX - hardwareWidth / 2, y: screen.maxY - safeTop,
        width: hardwareWidth, height: safeTop)
    }
    if let size = virtualRegionSize {
      return CGRect(x: screen.midX - size.width / 2, y: contentTop, width: size.width, height: size.height)
    }
    let width = min(96, availableWidth)
    return CGRect(
      x: clampedX(width: width), y: min(contentTop, visible.maxY) - Self.recoveryBand, width: width,
      height: Self.recoveryBand)
  }
  var recoveryBandHeight: CGFloat { max(0, contentTop - toggleHandleFrame.minY) }
  var hasNotch: Bool { safeTop > 0 && hardwareWidth > 0 }
  var hasNotchRegion: Bool { hasNotch || virtualRegionSize != nil }
  var notchWidth: CGFloat { hasNotch ? hardwareWidth : virtualRegionSize?.width ?? 0 }
  var notchHeight: CGFloat { hasNotch ? safeTop : virtualRegionSize?.height ?? 0 }
  var centerX: CGFloat { virtualRegionSize == nil ? hardwareMidX ?? screen.midX : screen.midX }
  var topInset: CGFloat { hasNotch ? safeTop : 0 }
  var toolbarHeight: CGFloat { hasNotchRegion ? notchHeight : 32 }
  func toolbarSymbolSize(_ normal: CGFloat) -> CGFloat {
    // Keep the symbol inside the highlight on shorter menu bars without shrinking the button.
    let scale = (min(toolbarHeight, toolbarActionWidth) - 10) / 18
    return normal * min(1, max(0.5, scale))
  }
  private var virtualRegionSize: CGSize? {
    guard !hasNotch, let size = virtualNotchSize, size.width.isFinite, size.height.isFinite,
      size.width > 0, size.height > 0, screen.width >= 1, screen.height >= 1
    else { return nil }
    // visible.maxY is the bottom of this display's menu bar in AppKit coordinates.
    // A hidden menu bar may reserve only a hairline. Keep the entry usable then.
    let barHeight = screen.maxY - visible.maxY
    let height = barHeight > 1 && barHeight < screen.height ? barHeight : min(size.height, screen.height)
    let wing = min(height, availableWidth / 4)
    return CGSize(width: min(size.width, availableWidth - 2 * wing), height: height)
  }
  private var toolbarSurfaceHeight: CGFloat {
    guard hasNotch && alignsWithMenuBar else { return toolbarHeight }
    return max(toolbarHeight, screen.maxY - visible.maxY)
  }
  // The overlap uses the empty space above the thumbnails, not the thumbnail itself.
  var compactPinStripInset: CGFloat { max(0, toolbarHeight - 8) }
  /// Keep the square primary actions beside the notch; only their outer margin grows.
  var toolbarActionWidth: CGFloat {
    let availableWing = min(centerX - screen.minX, screen.maxX - centerX) - notchWidth / 2 - horizontalMargin
    let reservesTwoActions = showsFoldControl || showsPausedMusicWithPins
    let availableAction = reservesTwoActions ? (availableWing - NotchToolbarAction.spacing) / 2 : availableWing
    return min(toolbarHeight, max(0, availableAction))
  }
  private var horizontalMargin: CGFloat { min(12, max(0, (screen.width - 1) / 2)) }
  private var availableWidth: CGFloat { max(1, screen.width - 2 * horizontalMargin) }
  private var fullCompactToolbarWidth: CGFloat {
    let wing = showsMusicActivity || showsFoldControl ? 2 * toolbarActionWidth + NotchToolbarAction.spacing + 4
      : toolbarActionWidth
    return min(
      availableWidth,
      max(
        PinnedStripMetrics.preferredWidth(imageCount: 0),
        notchWidth + 2 * wing))
  }
  private var pausedMusicRightWingTrim: CGFloat {
    guard hasNotchRegion && showsPausedMusicWithPins else { return 0 }
    let spaceOutsidePinStrip = fullCompactToolbarWidth - PinnedStripMetrics.preferredWidth(imageCount: 0)
    return min(musicActionSpacing, max(0, spaceOutsidePinStrip))
  }
  private var compactToolbarWidth: CGFloat { fullCompactToolbarWidth - pausedMusicRightWingTrim }
  private func expandedBodyWidth(pinnedCount: Int) -> CGFloat {
    panelWidth(
      max(
        terminalExpanded ? 760 : 548,
        expandedPinStrip ? PinnedStripMetrics.preferredWidth(imageCount: pinnedCount) : 0))
  }
  private func clampedX(width: CGFloat, midpoint: CGFloat? = nil) -> CGFloat {
    min(max((midpoint ?? centerX) - width / 2, screen.minX + horizontalMargin),
      screen.maxX - width - horizontalMargin)
  }
  var wingWidth: CGFloat { toolbarFrame(left: true).width }
  var rightWingWidth: CGFloat { toolbarFrame(left: false).width }
  var musicActionSpacing: CGFloat { toolbarActionWidth + NotchToolbarAction.spacing }
  var canFitMusicBesideEyedropper: Bool {
    (showsMusicActivity || toolbarExpanded) && wingWidth >= musicActionSpacing + toolbarActionWidth
  }

  func musicActionFrame(in header: CGRect, trailingInset: CGFloat) -> CGRect {
    let leftWingEnd = hasNotchRegion ? max(header.minX, toggleHandleFrame.minX) : header.midX
    return CGRect(x: leftWingEnd - toolbarActionWidth - trailingInset, y: header.minY,
      width: toolbarActionWidth, height: header.height)
  }

  var toolbarWidth: CGFloat { toolbarContainerFrame.width }
  var usesHorizontalMusicCard: Bool { toolbarWidth >= 300 }
  var contentTop: CGFloat { toolbarTop - toolbarSurfaceHeight }
  private var toolbarTop: CGFloat { hasNotchRegion ? screen.maxY : visible.maxY }
  func toolbarFrame(left: Bool) -> CGRect {
    let surface = toolbarContainerFrame
    let split = hasNotchRegion ? centerX : surface.midX
    let gap = notchWidth / 2
    let x = left ? surface.minX : split + gap
    let right = left ? split - gap : surface.maxX
    return CGRect(x: x, y: contentTop, width: max(0, right - x), height: toolbarHeight)
  }
  func primaryActionFrame(left: Bool) -> CGRect {
    let wing = toolbarFrame(left: left)
    let width = min(toolbarActionWidth, wing.width)
    return CGRect(
      x: left ? wing.maxX - width : wing.minX, y: contentTop,
      width: width, height: toolbarHeight)
  }
  /// One continuous surface joins the side controls; its expanded edges match the body.
  var toolbarContainerFrame: CGRect {
    let width = toolbarExpanded ? expandedBodyWidth(pinnedCount: toolbarPinnedCount) : compactToolbarWidth
    let midpoint = toolbarExpanded ? centerX : centerX - pausedMusicRightWingTrim / 2
    return CGRect(x: clampedX(width: width, midpoint: midpoint), y: contentTop,
      width: width, height: toolbarSurfaceHeight)
  }
  var idleMusicHeaderFrame: CGRect {
    let width = min(availableWidth, notchWidth + 2 * (toolbarActionWidth + 4))
    return CGRect(x: clampedX(width: width), y: contentTop, width: width, height: toolbarHeight)
  }
  var musicToolsHoverRegion: CGRect {
    guard hasNotch else { return toggleHandleFrame }
    // The display cutout can route the pointer below the camera. Include its lower edge
    // for hover only, without creating a window or taking clicks from the app underneath.
    let handle = toggleHandleFrame
    return CGRect(x: handle.minX, y: handle.minY - 8, width: handle.width,
      height: handle.height + 8)
  }
  var toolbarFlareInset: CGFloat {
    min(
      6, max(0, toolbarContainerFrame.minX - screen.minX),
      max(0, screen.maxX - toolbarContainerFrame.maxX))
  }
  var toolbarWindowFrame: CGRect {
    toolbarContainerFrame.insetBy(dx: -toolbarFlareInset, dy: 0)
  }
  var outlineTopBleed: CGFloat { hasNotch ? 1 / max(1, backingScale) : 0 }

  /// Size the click-through paint window once per display geometry. Pixel-align the backing
  /// surface so a fractional animated height never moves its screen-top edge.
  var outlinePaintFrame: CGRect {
    var maximum = self
    maximum.terminalExpanded = true
    maximum.expandedPinStrip = true
    maximum.toolbarExpanded = true
    maximum.toolbarPinnedCount = PinnedStripMetrics.maximumVisibleSlots
    maximum.alignsWithMenuBar = false
    let extent = maximum.toolbarWindowFrame.union(maximum.frame(presentation: .expanded,
      pinnedCount: maximum.toolbarPinnedCount))
    let scale = max(1, backingScale)
    let x = floor(extent.minX * scale) / scale
    let y = floor(extent.minY * scale) / scale
    let right = ceil(extent.maxX * scale) / scale
    let top = ceil((extent.maxY + outlineTopBleed) * scale) / scale
    return CGRect(x: x, y: y, width: right - x, height: top - y)
  }

  func toolbarBottomFlare(presentation: NotchPresentation, pinnedCount: Int = 0) -> CGFloat {
    guard presentation != .compact else { return 0 }
    let lower = frame(presentation: presentation, pinnedCount: pinnedCount)
    return min(
      toolbarFlareInset,
      max(0, toolbarContainerFrame.minX - lower.minX),
      max(0, lower.maxX - toolbarContainerFrame.maxX))
  }
  private func panelWidth(_ preferred: CGFloat) -> CGFloat {
    max(1, min(max(preferred, compactToolbarWidth), availableWidth))
  }
  func lowerTopCornerRadius(presentation: NotchPresentation, pinnedCount: Int = 0) -> CGFloat {
    let lower = frame(presentation: presentation, pinnedCount: pinnedCount)
    let upper = toolbarContainerFrame
    return min(14, max(0, upper.minX - lower.minX), max(0, lower.maxX - upper.maxX))
  }
  func toolbarContainsControl(at point: CGPoint) -> Bool {
    toolbarFrame(left: true).contains(point) || toolbarFrame(left: false).contains(point)
  }
  func stripActionFrames(pinnedCount: Int, belowLyrics: Bool = false) -> (left: CGRect, right: CGRect) {
    let body = frame(presentation: .pinnedStrip, pinnedCount: pinnedCount)
    let width: CGFloat = 68
    let height: CGFloat = 36
    let gap: CGFloat = 8
    let leftX = body.minX - gap - width
    let rightX = body.maxX + gap
    let offset = belowLyrics ? compactPinStripInset : 0
    let y = body.midY - offset - height / 2
    if leftX >= visible.minX + gap, rightX + width <= visible.maxX - gap {
      return (CGRect(x: leftX, y: y, width: width, height: height),
        CGRect(x: rightX, y: y, width: width, height: height))
    }
    // On a narrow display the controls sit just below the two strip edges.
    let below = max(visible.minY, body.minY - offset - gap - height)
    return (CGRect(x: body.minX, y: below, width: width, height: height),
      CGRect(x: body.maxX - width, y: below, width: width, height: height))
  }
  func colorHistoryFrame(count: Int) -> CGRect {
    let width = min(204, max(1, visible.width - 24))
    let height = min(ColorHistoryRange.height(count: count), max(1, visible.height - 24))
    let wing = primaryActionFrame(left: true)
    let x = min(max(wing.midX - width / 2, visible.minX + 12), visible.maxX - width - 12)
    let top = min(wing.minY - 4, visible.maxY)
    return CGRect(x: x, y: max(visible.minY + 12, top - height), width: width, height: height)
  }

  /// Only defer retraction while traversing the short gap. This is never a click target.
  func crossesColorHistoryGap(_ point: CGPoint, history: CGRect) -> Bool {
    let picker = primaryActionFrame(left: true)
    return point.y >= history.maxY && point.y < picker.minY
      && point.x >= max(picker.minX, history.minX) && point.x < min(picker.maxX, history.maxX)
  }

  /// Ignore delayed enter events from overlapping controls during the toolbar transition.
  func shouldDismissColorHistoryForTool(at point: CGPoint) -> Bool {
    toolbarContainsControl(at: point) && !primaryActionFrame(left: true).contains(point)
  }

  var compactSize: CGSize {
    CGSize(
      width: min(hasNotchRegion ? notchWidth + 96 : 218, availableWidth),
      height: hasNotchRegion ? notchHeight + 3 : 32)
  }
  var expandedSize: CGSize {
    CGSize(
      width: expandedBodyWidth(pinnedCount: toolbarPinnedCount),
      height: max(
        1,
        min(
          (terminalExpanded ? 480 : 420) + (expandedPinStrip ? PinnedStripMetrics.height : 0)
            + recoveryBandHeight, contentTop - visible.minY - 16))
    )
  }
  func frame(expanded: Bool) -> CGRect {
    frame(presentation: expanded ? .expanded : .compact)
  }
  func frame(presentation: NotchPresentation, pinnedCount: Int = 0, compactPinsVisible: Bool = false) -> CGRect {
    let size: CGSize
    switch presentation {
    case .compact: size = compactSize
    case .expanded:
      var expanded = expandedSize
      expanded.width = expandedBodyWidth(pinnedCount: pinnedCount)
      size = expanded
    case .musicCard:
      let contentHeight: CGFloat = showsMusicActivity
        ? (usesHorizontalMusicCard ? MusicCardMetrics.coverSize : 142) : MusicCardMetrics.idleRowHeight
      let feedbackHeight: CGFloat = musicCommandFailed ? MusicCardMetrics.feedbackHeight : 0
      size = CGSize(
        width: toolbarContainerFrame.width,
        height: min(contentHeight + MusicCardMetrics.inset * 2 + feedbackHeight + recoveryBandHeight,
          max(1, contentTop - visible.minY - 16)))
    case .musicCompact:
      size = compactPinsVisible
        ? CGSize(width: panelWidth(PinnedStripMetrics.preferredWidth(imageCount: pinnedCount)),
          height: compactPinStripInset + recoveryBandHeight + PinnedStripMetrics.height)
        : CGSize(width: toolbarContainerFrame.width, height: toolbarHeight)
    case .pinnedStrip:
      // Four initial slots, growing to twelve; additional images scroll inside the same width.
      let width = panelWidth(PinnedStripMetrics.preferredWidth(imageCount: pinnedCount))
      size = CGSize(width: width, height: PinnedStripMetrics.height + recoveryBandHeight)
    }
    let top = presentation == .compact ? toolbarTop : contentTop
    let x = clampedX(width: size.width)
    return CGRect(x: x, y: top - size.height, width: size.width, height: size.height)
  }
}
