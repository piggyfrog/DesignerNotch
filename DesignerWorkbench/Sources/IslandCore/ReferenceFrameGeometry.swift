import CoreGraphics
import Foundation

public struct ReferenceResizeEdges: OptionSet, Sendable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }
  public static let left = Self(rawValue: 1)
  public static let right = Self(rawValue: 2)
  public static let top = Self(rawValue: 4)
  public static let bottom = Self(rawValue: 8)
}
public enum ReferenceFrameHit: Equatable, Sendable {
  case move
  case resize(ReferenceResizeEdges)
}

public enum ReferenceFrameGeometry {
  public static let border: CGFloat = 4
  public static let cornerRadius: CGFloat = 8
  public static func outerPath(in bounds: CGRect) -> CGPath {
    let radius = min(cornerRadius, min(bounds.width, bounds.height) / 2)
    return CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
  }
  public static func innerPath(in bounds: CGRect, borderWidth: CGFloat = border) -> CGPath {
    let inner = bounds.insetBy(dx: borderWidth, dy: borderWidth)
    let radius = max(0, min(cornerRadius - borderWidth, min(inner.width, inner.height) / 2))
    return CGPath(roundedRect: inner, cornerWidth: radius, cornerHeight: radius, transform: nil)
  }
  public static let edgeHitWidth: CGFloat = 7
  private static func validSize(_ size: CGSize) -> CGSize {
    size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
      ? size : CGSize(width: 1, height: 1)
  }
  private static func dimensions(scale: CGFloat, image: CGSize) -> CGSize {
    // A very thin panorama retains a minimal close target; its pixels still fit without distortion.
    CGSize(width: max(32, image.width * scale + 8), height: max(32, image.height * scale + 8))
  }
  public static func fitted(_ frame: CGRect, imageSize: CGSize, to areas: [CGRect]) -> CGRect {
    let image = validSize(imageSize)
    let safe =
      ReferenceWindowLayout.bestArea(frame, areas)?.insetBy(dx: 12, dy: 12)
      ?? CGRect(x: frame.midX - 600, y: frame.midY - 600, width: 1200, height: 1200)
    let maximum = max(
      0.00000001,
      min(
        (safe.width - 8) / image.width, (safe.height - 8) / image.height,
        1192 / image.width, 1192 / image.height))
    let minimum = min(maximum, 96 / max(image.width, image.height))
    let scale = min(
      max(min((frame.width - 8) / image.width, (frame.height - 8) / image.height), minimum), maximum
    )
    let size = dimensions(scale: scale, image: image)
    return CGRect(
      x: min(max(frame.midX - size.width / 2, safe.minX), safe.maxX - size.width),
      y: min(max(frame.midY - size.height / 2, safe.minY), safe.maxY - size.height),
      width: size.width, height: size.height)
  }
  /// At a seam between displays, the pointer can be on a different screen than most of the window.
  public static func placed(_ frame: CGRect, at point: CGPoint, imageSize: CGSize, in areas: [CGRect]) -> CGRect {
    guard point.x.isFinite, point.y.isFinite else { return fitted(frame, imageSize: imageSize, to: areas) }
    let centered = CGRect(x: point.x - frame.width / 2, y: point.y - frame.height / 2,
      width: frame.width, height: frame.height)
    let target = areas.first { $0.width >= 64 && $0.height >= 64 && $0.contains(point) }
    return fitted(centered, imageSize: imageSize, to: target.map { [$0] } ?? areas)
  }

  /// Local coordinates use AppKit's bottom-left origin. Close-button hits are handled before this.
  public static func hit(_ point: CGPoint, in bounds: CGRect) -> ReferenceFrameHit? {
    guard outerPath(in: bounds).contains(point) else { return nil }
    var edges: ReferenceResizeEdges = []
    if point.x <= bounds.minX + edgeHitWidth {
      edges.insert(.left)
    } else if point.x >= bounds.maxX - edgeHitWidth {
      edges.insert(.right)
    }
    if point.y <= bounds.minY + edgeHitWidth {
      edges.insert(.bottom)
    } else if point.y >= bounds.maxY - edgeHitWidth {
      edges.insert(.top)
    }
    return edges.isEmpty ? .move : .resize(edges)
  }
  public static func badgeRect(in bounds: CGRect) -> CGRect {
    let size = min(28, max(12, min(bounds.width, bounds.height) - 20))
    return CGRect(x: bounds.maxX - size - 10, y: bounds.maxY - size - 10, width: size, height: size)
  }
  public static func closeContains(_ point: CGPoint, in bounds: CGRect, visible: Bool) -> Bool {
    guard visible else { return false }
    let rect = badgeRect(in: bounds)
    let dx = point.x - rect.midX
    let dy = point.y - rect.midY
    return dx * dx + dy * dy <= pow(rect.width / 2, 2)
  }
  public static func resized(
    _ frame: CGRect, edges: ReferenceResizeEdges, delta: CGPoint,
    imageSize: CGSize, to areas: [CGRect]
  ) -> CGRect {
    let image = validSize(imageSize)
    let safe =
      ReferenceWindowLayout.bestArea(frame, areas)?.insetBy(dx: 12, dy: 12)
      ?? CGRect(x: frame.midX - 600, y: frame.midY - 600, width: 1200, height: 1200)
    let horizontal = edges.contains(.left) || edges.contains(.right)
    let vertical = edges.contains(.top) || edges.contains(.bottom)
    let anchor = CGPoint(
      x: edges.contains(.left) ? frame.maxX : edges.contains(.right) ? frame.minX : frame.midX,
      y: edges.contains(.bottom) ? frame.maxY : edges.contains(.top) ? frame.minY : frame.midY)
    let proposedW = frame.width + (edges.contains(.left) ? -delta.x : delta.x)
    let proposedH = frame.height + (edges.contains(.bottom) ? -delta.y : delta.y)
    let useWidth =
      horizontal
      && (!vertical
        || abs(delta.x) / max(1, frame.width - 8) >= abs(delta.y) / max(1, frame.height - 8))
    let requested = useWidth ? (proposedW - 8) / image.width : (proposedH - 8) / image.height
    let maxW =
      edges.contains(.right)
      ? safe.maxX - anchor.x
      : edges.contains(.left)
        ? anchor.x - safe.minX
        : 2 * min(anchor.x - safe.minX, safe.maxX - anchor.x)
    let maxH =
      edges.contains(.top)
      ? safe.maxY - anchor.y
      : edges.contains(.bottom)
        ? anchor.y - safe.minY
        : 2 * min(anchor.y - safe.minY, safe.maxY - anchor.y)
    let maximum = max(
      0.00000001,
      min(
        (maxW - 8) / image.width, (maxH - 8) / image.height, 1192 / image.width, 1192 / image.height
      ))
    let minimum = min(maximum, 96 / max(image.width, image.height))
    let size = dimensions(scale: min(max(requested, minimum), maximum), image: image)
    return CGRect(
      x: edges.contains(.left)
        ? anchor.x - size.width : edges.contains(.right) ? anchor.x : anchor.x - size.width / 2,
      y: edges.contains(.bottom)
        ? anchor.y - size.height : edges.contains(.top) ? anchor.y : anchor.y - size.height / 2,
      width: size.width, height: size.height)
  }
}

public struct ReferenceFrameGesture: Sendable {
  public let initialFrame: CGRect
  public let mode: ReferenceFrameHit
  private let initialPointer: CGPoint
  private let imageSize: CGSize
  public private(set) var frame: CGRect
  public private(set) var active = true
  public private(set) var moved = false
  public var showsPin: Bool { active && moved && mode == .move }
  public init(frame: CGRect, pointer: CGPoint, mode: ReferenceFrameHit, imageSize: CGSize) {
    initialFrame = frame
    self.frame = frame
    initialPointer = pointer
    self.mode = mode
    self.imageSize = imageSize
  }
  public mutating func update(pointer: CGPoint, areas: [CGRect]) -> CGRect? {
    guard active, pointer.x.isFinite, pointer.y.isFinite else { return nil }
    let delta = CGPoint(x: pointer.x - initialPointer.x, y: pointer.y - initialPointer.y)
    guard moved || hypot(delta.x, delta.y) >= 4 else { return nil }
    moved = true
    switch mode {
    case .move: frame = initialFrame.offsetBy(dx: delta.x, dy: delta.y)
    case .resize(let edges):
      frame = ReferenceFrameGeometry.resized(
        initialFrame, edges: edges, delta: delta, imageSize: imageSize, to: areas)
    }
    return frame
  }
  public mutating func finish(cancelled: Bool, areas: [CGRect]) -> CGRect {
    active = false
    moved = false
    frame =
      cancelled
      ? initialFrame : ReferenceFrameGeometry.fitted(frame, imageSize: imageSize, to: areas)
    return frame
  }
}
