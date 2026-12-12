import SwiftUI

/// Concave flares join the screen edge and, when there is room, the wider panel below.
/// The straight sides remain at the logical toolbar edges inside the decorative inset.
struct ToolbarAttachmentShape: Shape {
  var inset: CGFloat
  var bottomFlare: CGFloat
  var bottomCornerRadius: CGFloat = 0
  var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat> {
    get { .init(.init(inset, bottomFlare), bottomCornerRadius) }
    set {
      inset = newValue.first.first
      bottomFlare = newValue.first.second
      bottomCornerRadius = newValue.second
    }
  }
  func path(in rect: CGRect) -> Path {
    let r = max(0, min(inset, rect.width / 2, rect.height / 2))
    let b = max(0, min(bottomFlare, r))
    let c = max(0, min(bottomCornerRadius, rect.height / 2, (rect.width - 2 * r) / 2))
    let left = rect.minX + r
    let right = rect.maxX - r
    var path = Path()
    path.move(to: CGPoint(x: rect.minX, y: rect.minY))
    path.addQuadCurve(
      to: CGPoint(x: left, y: rect.minY + r),
      control: CGPoint(x: left, y: rect.minY))
    if c > 0 {
      // A standalone hover toolbar rounds inward like the camera housing.
      path.addLine(to: CGPoint(x: left, y: rect.maxY - c))
      path.addQuadCurve(
        to: CGPoint(x: left + c, y: rect.maxY),
        control: CGPoint(x: left, y: rect.maxY))
      path.addLine(to: CGPoint(x: right - c, y: rect.maxY))
      path.addQuadCurve(
        to: CGPoint(x: right, y: rect.maxY - c),
        control: CGPoint(x: right, y: rect.maxY))
    } else {
      path.addLine(to: CGPoint(x: left, y: rect.maxY - b))
      path.addQuadCurve(
        to: CGPoint(x: left - b, y: rect.maxY),
        control: CGPoint(x: left, y: rect.maxY))
      path.addLine(to: CGPoint(x: right + b, y: rect.maxY))
      path.addQuadCurve(
        to: CGPoint(x: right, y: rect.maxY - b),
        control: CGPoint(x: right, y: rect.maxY))
    }
    path.addLine(to: CGPoint(x: right, y: rect.minY + r))
    path.addQuadCurve(
      to: CGPoint(x: rect.maxX, y: rect.minY),
      control: CGPoint(x: right, y: rect.minY))
    path.closeSubpath()
    return path
  }
}
