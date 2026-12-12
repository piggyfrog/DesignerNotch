import CoreGraphics

/// The painted housing uses one outline for the toolbar and the content attached below it.
/// Inputs are AppKit screen rectangles. A zero-height body leaves only the header visible.
struct IslandOutlineGeometry: Equatable {
  var header: CGRect
  var body: CGRect
  var flare: CGFloat
  var bottomRadius: CGFloat
  var cameraFrame: CGRect? = nil
  var raisedShoulders: CGFloat = 0

  private var hasBody: Bool { body.width > 0 && body.height > 0 }
  private var topRadius: CGFloat { max(0, min(flare, header.width / 2, header.height / 2)) }

  var bounds: CGRect {
    let top = header.insetBy(dx: -topRadius, dy: 0)
    return hasBody ? top.union(body) : top
  }

  func interpolated(to target: Self, progress: CGFloat) -> Self {
    guard progress > 0 else { return self }
    guard progress < 1 else { return target }
    func mix(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
      start + (end - start) * progress
    }
    func mixRect(_ start: CGRect, _ end: CGRect) -> CGRect {
      CGRect(
        x: mix(start.minX, end.minX), y: mix(start.minY, end.minY),
        width: mix(start.width, end.width), height: mix(start.height, end.height))
    }
    return Self(
      header: mixRect(header, target.header),
      body: mixRect(bodyForInterpolation, target.bodyForInterpolation),
      flare: mix(flare, target.flare),
      bottomRadius: mix(bottomRadius, target.bottomRadius),
      cameraFrame: target.cameraFrame,
      raisedShoulders: mix(raisedShoulders, target.raisedShoulders))
  }

  private var bodyForInterpolation: CGRect {
    if hasBody { return body }
    // The lower edge inherits the header width as its height reaches zero.
    return CGRect(x: header.minX, y: header.minY, width: header.width, height: 0)
  }

  /// Returns a single closed, y-up contour in the canvas's local coordinates.
  func path(relativeTo canvas: CGRect, topBleed: CGFloat = 0) -> CGPath {
    let path = CGMutablePath()
    guard header.width > 0, header.height > 0 else { return path }
    let h = header.offsetBy(dx: -canvas.minX, dy: -canvas.minY)
    let b = body.offsetBy(dx: -canvas.minX, dy: -canvas.minY)
    let lower = hasBody ? b : h
    let top = topRadius
    let bottom = max(0, min(bottomRadius, lower.width / 2, lower.height / 2))
    let seam = h.minY
    let topSide = h.maxY - top
    let paintTop = h.maxY + max(0, topBleed)
    // On a standalone toolbar the outer corner can shrink with its wing, but it cannot
    // cut into the physical camera housing while that wing is still emerging.
    let leftBottom =
      hasBody
      ? bottom
      : cameraFrame.map {
        min(bottom, max(0, $0.minX - header.minX))
      } ?? bottom
    let rightBottom =
      hasBody
      ? bottom
      : cameraFrame.map {
        min(bottom, max(0, header.maxX - $0.maxX))
      } ?? bottom
    let roomBelow = max(0, seam - lower.minY - bottom)
    let roomAbove = max(0, h.height - top)
    func shoulder(for span: CGFloat) -> Shoulder {
      let inner = min(6, roomBelow / 2, roomAbove, span / 2)
      // Keep the straight top edge at the menu bar's lower edge in compact music.
      // Only the inner attachment curves upward; the outer corner curves into the body.
      let outer = min(inner + (max(inner, bottom) - inner) * raisedShoulders,
        span - inner, max(inner, roomBelow - inner))
      return Shoulder(inner: inner, outer: outer, topY: seam + inner * raisedShoulders)
    }
    let left = shoulder(for: abs(h.minX - lower.minX))
    let right = shoulder(for: abs(h.maxX - lower.maxX))

    path.move(to: CGPoint(x: h.minX - top, y: paintTop))
    path.addLine(to: CGPoint(x: h.maxX + top, y: paintTop))
    path.addQuadCurve(
      to: CGPoint(x: h.maxX, y: topSide),
      control: CGPoint(x: h.maxX, y: paintTop))

    if hasBody {
      path.addLine(to: CGPoint(x: h.maxX, y: right.topY))
      right.add(to: path, from: h.maxX, to: lower.maxX, reversed: false)
    }
    path.addLine(to: CGPoint(x: lower.maxX, y: lower.minY + rightBottom))
    path.addQuadCurve(
      to: CGPoint(x: lower.maxX - rightBottom, y: lower.minY),
      control: CGPoint(x: lower.maxX, y: lower.minY))
    path.addLine(to: CGPoint(x: lower.minX + leftBottom, y: lower.minY))
    path.addQuadCurve(
      to: CGPoint(x: lower.minX, y: lower.minY + leftBottom),
      control: CGPoint(x: lower.minX, y: lower.minY))

    if hasBody {
      path.addLine(to: CGPoint(x: lower.minX, y: left.bottomY))
      left.add(to: path, from: h.minX, to: lower.minX, reversed: true)
    }
    path.addLine(to: CGPoint(x: h.minX, y: topSide))
    path.addQuadCurve(
      to: CGPoint(x: h.minX - top, y: paintTop),
      control: CGPoint(x: h.minX, y: paintTop))
    path.closeSubpath()
    return path
  }

  private struct Shoulder {
    let inner: CGFloat
    let outer: CGFloat
    let topY: CGFloat
    var bottomY: CGFloat { topY - inner - outer }

    /// Keep a level edge between the inner attachment and the outer body corner.
    func add(to path: CGMutablePath, from upperX: CGFloat, to lowerX: CGFloat, reversed: Bool) {
      let delta = lowerX - upperX
      guard delta != 0 else { return }
      let direction: CGFloat = delta > 0 ? 1 : -1
      let level = topY - inner
      let nearUpper = CGPoint(x: upperX + direction * inner, y: level)
      let nearLower = CGPoint(x: lowerX - direction * outer, y: level)
      let upperControl = CGPoint(x: upperX, y: level)
      let lowerControl = CGPoint(x: lowerX, y: level)
      if reversed {
        path.addQuadCurve(to: nearLower, control: lowerControl)
        path.addLine(to: nearUpper)
        path.addQuadCurve(to: CGPoint(x: upperX, y: topY), control: upperControl)
      } else {
        path.addQuadCurve(to: nearUpper, control: upperControl)
        path.addLine(to: nearLower)
        path.addQuadCurve(to: CGPoint(x: lowerX, y: bottomY), control: lowerControl)
      }
    }
  }
}
