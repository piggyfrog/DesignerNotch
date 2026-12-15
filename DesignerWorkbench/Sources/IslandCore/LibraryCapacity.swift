import Foundation

public extension ShelfLimits {
  /// Library media uses disk capacity. Browser transfers keep their separate bounded limits.
  static var library: ShelfLimits {
    ShelfLimits(maxItems: 10_000, maxFileBytes: 2_000_000_000,
      maxTotalBytes: Int.max, maxNoteBytes: 100_000)
  }
}
