import Foundation

/// Shared between the native window frame and the SwiftUI strip so visible capacity agrees.
public enum PinnedStripMetrics {
  public static let thumbnail: CGFloat = 48
  public static let spacing: CGFloat = 12
  public static let inset: CGFloat = 12
  public static let height = thumbnail + 2 * inset
  public static let minimumSlots = 4
  public static let maximumVisibleSlots = 12

  public static func slots(for imageCount: Int) -> Int { max(minimumSlots, imageCount) }
  public static func rowWidth(slots: Int) -> CGFloat {
    let count = max(0, slots)
    return CGFloat(count) * thumbnail + CGFloat(max(0, count - 1)) * spacing
  }
  public static func preferredWidth(imageCount: Int) -> CGFloat {
    rowWidth(slots: min(maximumVisibleSlots, slots(for: imageCount))) + 2 * inset
  }
  public static func sideInset(imageCount: Int, viewportWidth: CGFloat) -> CGFloat {
    max(inset, (viewportWidth - rowWidth(slots: slots(for: imageCount))) / 2)
  }
}
