import CoreGraphics
import Foundation
import IslandCore

/// File identity is enough to schedule a new layout. Selection, tags and titles
/// can change without touching the files for every image in the library.
struct GalleryAspectRequest: Equatable {
  private struct Source: Equatable {
    let id: UUID
    let filename: String
  }
  private let sources: [Source]
  private let revision: UInt64

  init(images: [ShelfItem], revision: UInt64) {
    sources = images.compactMap { item in
      item.filename.map { Source(id: item.id, filename: $0) }
    }
    self.revision = revision
  }

  @MainActor func load(from store: ShelfStore?) async -> [String: CGFloat]? {
    var result: [String: CGFloat] = [:]
    guard let store else { return result }
    for (index, source) in sources.enumerated() {
      if index.isMultiple(of: 32) { await Task.yield() }
      guard !Task.isCancelled else { return nil }
      guard let item = store.item(withID: source.id), item.filename == source.filename,
        let file = store.fileURL(for: item) else { continue }
      result[source.filename] = await ThumbnailPipeline.shared.metadata(file)?.aspectRatio
    }
    return Task.isCancelled ? nil : result
  }
}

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

  struct Tile: Identifiable {
    let item: ShelfItem
    let mediaHeight: CGFloat
    var id: UUID { item.id }
  }

  struct Plan: Equatable {
    let columnWidth: CGFloat
    let columns: [[Placement]]
    /// Source and visual order: top-to-bottom, left-to-right on a tie. Keep this index
    /// for focus/navigation across lazy columns, and use the shelf item's UUID as its identity.
    let placements: [Placement]
    let height: CGFloat

    func tiles(in column: Int, items: [ShelfItem]) -> [Tile] {
      columns[column].map { Tile(item: items[$0.index], mediaHeight: $0.mediaHeight) }
    }
  }

  struct Columns: Equatable {
    let count: Int
    let width: CGFloat
    let gap: CGFloat
  }

  static func columns(
    width: CGFloat, minimumColumnWidth: CGFloat, spacing: CGFloat, maximumColumns: Int
  ) -> Columns {
    let width = width.isFinite ? max(0, width) : 0
    let minimumWidth = minimumColumnWidth.isFinite ? max(1, minimumColumnWidth) : 152
    let gap = spacing.isFinite ? max(0, spacing) : defaultSpacing
    let columnLimit = min(max(1, maximumColumns), 12)
    var count = 1
    while count < columnLimit && CGFloat(count + 1) * minimumWidth + CGFloat(count) * gap <= width {
      count += 1
    }

    return Columns(count: count, width: (width - CGFloat(count - 1) * gap) / CGFloat(count), gap: gap)
  }

  static func plan(
    width: CGFloat, aspectRatios: [CGFloat?], minimumColumnWidth: CGFloat = 152,
    spacing: CGFloat = defaultSpacing, maximumColumns: Int = 4,
    chromeHeight: CGFloat = defaultChromeHeight
  ) -> Plan {
    let grid = columns(width: width, minimumColumnWidth: minimumColumnWidth,
      spacing: spacing, maximumColumns: maximumColumns)
    let count = grid.count, columnWidth = grid.width, gap = grid.gap
    let footer = chromeHeight.isFinite ? max(0, chromeHeight) : defaultChromeHeight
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

/// Keep the chosen minimum width across window resizes. At a fixed width, every
/// slider step should change the actual number of columns by exactly one.
struct LibraryGallerySizing {
  static let padding: CGFloat = 16
  static let spacing: CGFloat = 12
  static let defaultWidth: Double = 155
  private let maxColumns = 10
  private let preferredRange: ClosedRange<Double> = 110...230
  private let width: CGFloat

  init(viewport: CGFloat) {
    width = viewport.isFinite ? max(1, viewport - 2 * Self.padding) : 1
  }

  func layout(_ ratios: [CGFloat?], preferred: Double) -> ShelfGalleryLayout.Plan {
    ShelfGalleryLayout.plan(width: width, aspectRatios: ratios, minimumColumnWidth: preferred,
      spacing: Self.spacing, maximumColumns: maxColumns, chromeHeight: 32)
  }

  func columns(preferred: Double) -> ShelfGalleryLayout.Columns {
    ShelfGalleryLayout.columns(width: width, minimumColumnWidth: preferred, spacing: Self.spacing,
      maximumColumns: maxColumns)
  }

  var range: ClosedRange<Int> {
    columns(preferred: preferredRange.upperBound).count...columns(preferred: preferredRange.lowerBound).count
  }

  func preferredWidth(for count: Int) -> Double {
    let available = range
    if count == columns(preferred: Self.defaultWidth).count { return Self.defaultWidth }
    if count <= available.lowerBound { return preferredRange.upperBound }
    if count >= available.upperBound { return preferredRange.lowerBound }
    // Choose the middle of this count's interval, away from fractional pixel thresholds.
    let upper = (width + Self.spacing) / CGFloat(count) - Self.spacing
    let lower = (width + Self.spacing) / CGFloat(count + 1) - Self.spacing
    return (upper + lower) / 2
  }
}
