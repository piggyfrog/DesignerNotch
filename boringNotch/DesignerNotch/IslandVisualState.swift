import AppKit
import IslandCore
import SwiftUI

/// Every surface samples the same presentation geometry, including during a reversal.
struct IslandVisualState: Equatable {
  var outline: IslandOutlineGeometry
  var toolbarOpacity: CGFloat
  var toolsOpacity: CGFloat
  var musicOpacity: CGFloat
  var compactMusicOpacity: CGFloat
  var expandedMusicOpacity: CGFloat { max(0, musicOpacity - compactMusicOpacity) }
  var stripOpacity: CGFloat
  var pinStripOpacity: CGFloat
  var mainOpacity: CGFloat
  var extraToolbarOpacity: CGFloat
  var actionsOpacity: CGFloat
  var leftActions: CGRect
  var rightActions: CGRect

  init(
    layout: NotchLayout, presentation: NotchPresentation, pinnedCount: Int,
    toolbarShown: Bool, actionsShown: Bool, idleMusicShown: Bool = false,
    compactPinsVisible: Bool = false, showsBlackEntry: Bool = false
  ) {
    let header = layout.toolbarContainerFrame
    let visibleBody = presentation != .compact
    let toolsVisible = visibleBody || toolbarShown
    let toolbarVisible = toolsVisible || idleMusicShown
    let folded = layout.hasNotchRegion ? layout.toggleHandleFrame :
      CGRect(x: header.midX, y: header.minY, width: 0, height: header.height)
    let renderedHeader = toolsVisible ? header : idleMusicShown ? layout.idleMusicHeaderFrame : folded
    let body = visibleBody
      ? layout.frame(presentation: presentation, pinnedCount: pinnedCount, compactPinsVisible: compactPinsVisible) :
      CGRect(x: renderedHeader.minX, y: header.minY, width: renderedHeader.width, height: 0)
    outline = IslandOutlineGeometry(
      header: renderedHeader, body: body, flare: toolbarVisible ? layout.toolbarFlareInset : 0,
      bottomRadius: presentation == .expanded || presentation == .musicCard ? 24 : visibleBody ? 14 : 8,
      cameraFrame: layout.hasNotchRegion ? layout.toggleHandleFrame : nil,
      raisedShoulders: presentation.usesMenuBarSeam ? 1 : 0,
      blackEntryBlend: showsBlackEntry && !toolbarVisible ? 1 : 0)
    toolbarOpacity = toolbarVisible ? 1 : 0
    toolsOpacity = toolsVisible ? 1 : 0
    musicOpacity = presentation.isMusic ? 1 : 0
    compactMusicOpacity = presentation == .musicCompact ? 1 : 0
    stripOpacity = visibleBody ? 1 : 0
    let showsCompactPins = presentation == .musicCompact && compactPinsVisible
    pinStripOpacity = presentation.showsPinStrip || showsCompactPins ? 1 : 0
    mainOpacity = presentation == .expanded ? 1 : 0
    extraToolbarOpacity = mainOpacity
    let supportsStripActions = presentation == .pinnedStrip || showsCompactPins
    actionsOpacity = supportsStripActions && actionsShown ? 1 : 0
    let actions = layout.stripActionFrames(pinnedCount: pinnedCount, belowLyrics: presentation == .musicCompact)
    leftActions = actions.left
    rightActions = actions.right
  }

  var toolbarCanvas: CGRect {
    outline.header.insetBy(dx: -max(0, outline.flare), dy: 0)
  }

  var bodyCanvas: CGRect {
    let body = outline.body
    let height = max(1, body.height)
    return CGRect(x: body.minX, y: body.maxY - height, width: max(1, body.width), height: height)
  }

  func bodyContains(_ point: CGPoint) -> Bool {
    outline.body.contains(point) && outline.path(relativeTo: .zero).contains(point)
  }

  func pinStripTopInset(in layout: NotchLayout) -> CGFloat {
    layout.recoveryBandHeight + layout.compactPinStripInset * compactMusicOpacity
  }

  func pinStripFrame(in layout: NotchLayout, pinnedCount: Int) -> CGRect {
    let width = min(outline.body.width, PinnedStripMetrics.preferredWidth(imageCount: pinnedCount))
    return CGRect(x: outline.body.midX - width / 2,
      y: outline.body.maxY - pinStripTopInset(in: layout) - PinnedStripMetrics.height,
      width: width, height: PinnedStripMetrics.height)
  }

  func interpolated(to target: Self, progress: CGFloat) -> Self {
    let p = max(0, min(1, progress))
    func blend(_ start: CGFloat, _ end: CGFloat) -> CGFloat { start + (end - start) * p }
    func frame(_ start: CGRect, _ end: CGRect) -> CGRect {
      CGRect(x: blend(start.minX, end.minX), y: blend(start.minY, end.minY),
        width: blend(start.width, end.width), height: blend(start.height, end.height))
    }
    var value = self
    value.outline = outline.interpolated(to: target.outline, progress: p)
    value.toolbarOpacity = blend(toolbarOpacity, target.toolbarOpacity)
    value.toolsOpacity = blend(toolsOpacity, target.toolsOpacity)
    value.musicOpacity = blend(musicOpacity, target.musicOpacity)
    value.compactMusicOpacity = blend(compactMusicOpacity, target.compactMusicOpacity)
    value.stripOpacity = blend(stripOpacity, target.stripOpacity)
    value.pinStripOpacity = blend(pinStripOpacity, target.pinStripOpacity)
    value.mainOpacity = blend(mainOpacity, target.mainOpacity)
    value.extraToolbarOpacity = blend(extraToolbarOpacity, target.extraToolbarOpacity)
    value.actionsOpacity = blend(actionsOpacity, target.actionsOpacity)
    value.leftActions = frame(leftActions, target.leftActions)
    value.rightActions = frame(rightActions, target.rightActions)
    return value
  }

  func duration(to target: Self, hoverRetraction: Bool = false) -> TimeInterval {
    if hoverRetraction { return target.duration(to: self) }
    if mainOpacity != target.mainOpacity { return target.mainOpacity > mainOpacity ? 0.38 : 0.30 }
    if stripOpacity != target.stripOpacity { return target.stripOpacity > stripOpacity ? 0.31 : 0.26 }
    if pinStripOpacity != target.pinStripOpacity { return target.pinStripOpacity > pinStripOpacity ? 0.28 : 0.24 }
    return 0.22
  }

  static func easedProgress(_ elapsed: TimeInterval, duration: TimeInterval) -> CGFloat {
    guard duration > 0 else { return 1 }
    let t = CGFloat(max(0, min(1, elapsed / duration)))
    // Zero speed and acceleration at either end, with the most travel in the middle.
    return t * t * t * (10 + t * (-15 + 6 * t))
  }
}

struct IslandOutlineSlice: Shape {
  let outline: IslandOutlineGeometry
  let canvas: CGRect

  func path(in rect: CGRect) -> Path {
    var flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: canvas.height)
    return Path(outline.path(relativeTo: canvas).copy(using: &flip) ?? CGMutablePath())
  }
}

/// The visible background and both local and screen-space pointer checks share one outline.
enum IslandAccessoryShape: Shape {
  case stripActions, colorHistory

  func path(in rect: CGRect) -> Path {
    switch self {
    case .stripActions: Capsule().path(in: rect)
    case .colorHistory: RoundedRectangle(cornerRadius: 10).path(in: rect)
    }
  }

  func contains(_ point: CGPoint, in frame: CGRect) -> Bool {
    frame.contains(point) && path(in: frame).contains(point)
  }
}

struct IslandAccessoryHover: ViewModifier {
  let shape: IslandAccessoryShape
  let changed: (Bool) -> Void
  @State private var boundary = Path()
  @State private var inside = false

  func body(content: Content) -> some View {
    content.contentShape(shape)
      .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
        boundary = shape.path(in: CGRect(origin: .zero, size: size))
      }
      .onContinuousHover { phase in
        let hit: Bool
        switch phase {
        case .active(let point): hit = boundary.contains(point)
        case .ended: hit = false
        }
        guard hit != inside else { return }
        inside = hit
        changed(hit)
      }
      .onDisappear { inside = false }
  }
}

struct IslandMusicMaterial {
  static let gradientLocations: [NSNumber] = [0, 0.04, 0.30, 0.70, 1]
  private static let glassTransmission: [CGFloat] = [0, 0, 0.10, 0.31, 0.48]

  let strength: CGFloat

  init(musicOpacity: CGFloat, reduceTransparency: Bool) {
    strength = reduceTransparency ? 0 : min(1, max(0, musicOpacity))
  }

  var showsBackdrop: Bool { strength > 0 }
  var blackOpacities: [CGFloat] { Self.glassTransmission.map { 1 - $0 * strength } }
}

@MainActor final class IslandOutlineView: NSView {
  private let silhouette = CAShapeLayer()
  private let backplate = NSView()
  private let backdrop = NSView()
  private let glass: NSView
  private let glassMask = CAShapeLayer()
  private let blackGradient = CAGradientLayer()

  init() {
    if #available(macOS 26.0, *) {
      let effect = NSGlassEffectView()
      effect.style = .clear
      effect.tintColor = NSColor(white: 0.12, alpha: 0.16)
      effect.contentView = NSView()
      glass = effect
    } else {
      let effect = NSVisualEffectView()
      effect.material = .hudWindow
      effect.blendingMode = .behindWindow
      effect.state = .active
      glass = effect
    }
    super.init(frame: .zero)
    wantsLayer = true
    glass.appearance = NSAppearance(named: .darkAqua)
    glass.autoresizingMask = [.width, .height]
    backdrop.wantsLayer = true
    backdrop.layer?.mask = glassMask
    backdrop.addSubview(glass)
    backdrop.isHidden = true
    addSubview(backdrop)

    backplate.wantsLayer = true
    silhouette.fillColor = NSColor.black.cgColor
    backplate.layer?.addSublayer(silhouette)
    addSubview(backplate, positioned: .above, relativeTo: backdrop)
    blackGradient.locations = IslandMusicMaterial.gradientLocations
    setAccessibilityElement(false)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func render(
    _ outline: IslandOutlineGeometry, in canvas: CGRect, backingScale: CGFloat, topBleed: CGFloat,
    musicOpacity: CGFloat, reduceTransparency: Bool
  ) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let paintBounds = CGRect(origin: .zero, size: canvas.size)
    backplate.frame = paintBounds
    silhouette.frame = paintBounds
    silhouette.contentsScale = max(1, backingScale)
    silhouette.path = outline.path(relativeTo: canvas, topBleed: topBleed)
    let material = IslandMusicMaterial(musicOpacity: musicOpacity, reduceTransparency: reduceTransparency)
    if material.showsBackdrop && outline.body.height > 0 && outline.body.width > 0 {
      renderGlass(outline, canvas: canvas, material: material)
    } else {
      backdrop.isHidden = true
      silhouette.mask = nil
    }
    CATransaction.commit()
  }

  private func renderGlass(_ outline: IslandOutlineGeometry, canvas: CGRect, material: IslandMusicMaterial) {
    let body = outline.body
    // Extend the native material under the black header so its own top rim is hidden.
    let top = min(outline.header.maxY, body.maxY + outline.bottomRadius + 2)
    let glassFrame = CGRect(x: body.minX, y: body.minY, width: body.width, height: top - body.minY)
    backdrop.frame = glassFrame.offsetBy(dx: -canvas.minX, dy: -canvas.minY)
    glass.frame = backdrop.bounds
    if #available(macOS 26.0, *), let effect = glass as? NSGlassEffectView {
      effect.cornerRadius = outline.bottomRadius
    }
    glassMask.frame = backdrop.bounds
    glassMask.path = outline.path(relativeTo: glassFrame)
    glassMask.fillColor = NSColor.black.cgColor
    backdrop.isHidden = false

    blackGradient.frame = silhouette.bounds
    blackGradient.startPoint = CGPoint(x: 0.5, y: (body.maxY - canvas.minY) / canvas.height)
    blackGradient.endPoint = CGPoint(x: 0.5, y: (body.minY - canvas.minY) / canvas.height)
    blackGradient.colors = material.blackOpacities.map { NSColor(white: 0, alpha: $0).cgColor }
    silhouette.mask = blackGradient
  }
}
