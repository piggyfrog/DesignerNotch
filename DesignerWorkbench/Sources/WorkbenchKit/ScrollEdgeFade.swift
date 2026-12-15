import SwiftUI

/// Only soften an edge while content is outside it. Clamp overscroll at either end.
public struct ScrollEdgeFade: Equatable, Sendable {
  let start: Double
  let end: Double

  public init(overflow: CGFloat, distance: CGFloat) {
    let hidden = min(max(0, overflow), max(0, distance))
    start = min(1, hidden / 5)
    end = min(1, max(0, overflow - hidden) / 5)
  }

  init(length: CGFloat, viewport: CGFloat, offset: CGFloat) {
    let overflow = length - viewport
    self.init(overflow: overflow > 0.5 && viewport > 0 ? overflow : 0, distance: offset)
  }

  static func span(width: CGFloat, reach: CGFloat) -> CGFloat {
    width > 0 ? min(0.12, max(0, reach) / width) : 0
  }

  public func horizontalMask(width: CGFloat, reach: CGFloat) -> LinearGradient {
    let span = Self.span(width: width, reach: reach)
    return LinearGradient(stops: [
      .init(color: .white.opacity(1 - start), location: 0),
      .init(color: .white.opacity(1 - start * 0.78), location: span * 0.28),
      .init(color: .white.opacity(1 - start * 0.18), location: span * 0.70),
      .init(color: .white, location: span),
      .init(color: .white, location: 1 - span),
      .init(color: .white.opacity(1 - end * 0.18), location: 1 - span * 0.70),
      .init(color: .white.opacity(1 - end * 0.78), location: 1 - span * 0.28),
      .init(color: .white.opacity(1 - end), location: 1)
    ], startPoint: .leading, endPoint: .trailing)
  }
}
