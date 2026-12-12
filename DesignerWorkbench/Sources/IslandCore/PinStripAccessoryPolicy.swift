import CoreGraphics
import Foundation

public enum PinStripAccessoryMode: Equatable, Sendable {
  case hidden, dragTrash, clipboardCancel, paste
}

/// One outside well owns both transient actions; a drag can never overlap a clipboard button.
public enum PinStripAccessoryPolicy {
  public static let size: CGFloat = 56
  public static let gap: CGFloat = 10

  public static func mode(
    dragIntent: PinDragIntent?, hasPendingClipboard: Bool, pasteOffered: Bool = false,
    stripVisible: Bool
  ) -> PinStripAccessoryMode {
    guard stripVisible else { return .hidden }
    if let dragIntent { return dragIntent == .reference ? .dragTrash : .hidden }
    return hasPendingClipboard ? .clipboardCancel : pasteOffered ? .paste : .hidden
  }

  public static func canCancelPending(
    _ id: UUID, latestIntent: ClipboardPinIntent?, at time: Date
  ) -> Bool {
    guard let latestIntent else { return false }
    return latestIntent.id == id && latestIntent.phase == .pending && time < latestIntent.deadline
  }

  /// Never squeeze a thumbnail or overlap the strip. On an exceptionally narrow display the
  /// existing pin context menu remains available instead of putting this target over content.
  public static func frame(strip: CGRect, screen: CGRect, avoiding: [CGRect] = []) -> CGRect? {
    guard strip.width > 0, strip.height > 0,
      strip.minX.isFinite, strip.minY.isFinite, strip.maxX.isFinite, strip.maxY.isFinite
    else { return nil }
    var candidate = CGRect(
      x: strip.maxX + gap, y: strip.midY - size / 2,
      width: size, height: size)
    for obstacle in avoiding.sorted(by: { $0.minX < $1.minX }) where obstacle.intersects(candidate)
    {
      candidate.origin.x = obstacle.maxX + gap
    }
    return screen.insetBy(dx: 4, dy: 4).contains(candidate) ? candidate : nil
  }

  public static func contains(_ point: CGPoint, in bounds: CGRect) -> Bool {
    let inset = bounds.insetBy(dx: 1, dy: 1)
    guard inset.width > 0, inset.height > 0 else { return false }
    let x = (point.x - inset.midX) / (inset.width / 2)
    let y = (point.y - inset.midY) / (inset.height / 2)
    return x.isFinite && y.isFinite && x * x + y * y <= 1
  }
}
