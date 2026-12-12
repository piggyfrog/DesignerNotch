import CoreGraphics

/// Plans a masonry layout without measuring or decoding thumbnails. The caller supplies
/// oriented image width/height ratios, and uses nil for notes and other files.
enum ShelfGalleryLayout {
  static let defaultSpacing: CGFloat = 10
  static let defaultChromeHeight: CGFloat = 38

  struct Placement: Equatable {
    let index: Int
    let column: Int
    let frame: CGRect
    let mediaHeight: CGFloat
  }

  struct Plan: Equatable {
    let columnWidth: CGFloat
    let columns: [[Placement]]
    /// Source and visual order: top-to-bottom, left-to-right on a tie. Keep this index
    /// for focus/navigation across lazy columns, and use the shelf item's UUID as its identity.
    let placements: [Placement]
    let height: CGFloat
  }

  static func plan(
    width: CGFloat, aspectRatios: [CGFloat?], minimumColumnWidth: CGFloat = 152,
    spacing: CGFloat = defaultSpacing, maximumColumns: Int = 4,
    chromeHeight: CGFloat = defaultChromeHeight
  ) -> Plan {
    let width = width.isFinite ? max(0, width) : 0
    let minimumWidth = minimumColumnWidth.isFinite ? max(1, minimumColumnWidth) : 152
    let gap = spacing.isFinite ? max(0, spacing) : defaultSpacing
    let footer = chromeHeight.isFinite ? max(0, chromeHeight) : defaultChromeHeight
    let columnLimit = min(max(1, maximumColumns), 12)
    var count = 1
    while count < columnLimit && CGFloat(count + 1) * minimumWidth + CGFloat(count) * gap <= width {
      count += 1
    }

    let columnWidth = (width - CGFloat(count - 1) * gap) / CGFloat(count)
    var columns = Array(repeating: [Placement](), count: count)
    var bottoms = Array(repeating: CGFloat.zero, count: count)
    var placements: [Placement] = []
    placements.reserveCapacity(aspectRatios.count)

    for (index, ratio) in aspectRatios.enumerated() {
      var column = 0
      for next in 1..<count where bottoms[next] < bottoms[column] { column = next }
      let previewHeight = mediaHeight(for: ratio, width: columnWidth)
      let y = columns[column].isEmpty ? 0 : bottoms[column] + gap
      let frame = CGRect(
        x: CGFloat(column) * (columnWidth + gap), y: y,
        width: columnWidth, height: previewHeight + (ratio == nil ? footer : 0))
      let placement = Placement(
        index: index, column: column, frame: frame,
        mediaHeight: previewHeight)
      columns[column].append(placement)
      placements.append(placement)
      bottoms[column] = frame.maxY
    }

    return Plan(
      columnWidth: columnWidth, columns: columns, placements: placements,
      height: bottoms.max() ?? 0)
  }

  private static func mediaHeight(for ratio: CGFloat?, width: CGFloat) -> CGFloat {
    guard let ratio else { return 52 }
    // A bounded frame keeps extreme panoramas and long screenshots manageable.
    // The view aspect-fits them in this frame so the source remains undistorted.
    let valid = ratio.isFinite && ratio > 0 ? ratio : 1
    return width / min(2.75, max(0.45, valid))
  }
}
