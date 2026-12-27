import CoreGraphics
import Foundation
import IslandCore

/// Keep small measurements for this library, independently of the bounded
/// decoded thumbnail cache. A scan of a large shelf otherwise evicts its own
/// first entries before the next activation or import.
@MainActor final class GalleryAspectCache {
  private struct Entry {
    let filename: String
    let file: URL
    let version: ThumbnailFileVersion
    let ratio: CGFloat
  }
  private weak var shelf: ShelfStore?
  private var entries: [UUID: Entry] = [:]
  private let measure: @MainActor (URL) async -> CGFloat?

  init(measure: @escaping @MainActor (URL) async -> CGFloat? = {
    await ThumbnailPipeline.shared.metadata($0)?.aspectRatio
  }) {
    self.measure = measure
  }

  fileprivate func prepare(for store: ShelfStore) {
    if shelf !== store {
      entries.removeAll()
      shelf = store
    } else {
      entries = entries.filter { store.item(withID: $0.key)?.filename == $0.value.filename }
    }
  }

  fileprivate func ratio(for id: UUID, filename: String, store: ShelfStore) async -> CGFloat? {
    guard shelf === store, let item = store.item(withID: id), item.filename == filename else { return nil }
    if let known = entries[id], known.filename == filename, known.version.matches(known.file) {
      return known.ratio
    }
    entries[id] = nil
    guard let file = store.fileURL(for: item), let version = ThumbnailFileVersion.read(file),
      let ratio = await measure(file), !Task.isCancelled, shelf === store,
      store.item(withID: id)?.filename == filename, version.matches(file)
    else { return nil }
    entries[id] = Entry(filename: filename, file: file, version: version, ratio: ratio)
    return ratio
  }
}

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

  @MainActor func load(
    from store: ShelfStore?, cache: GalleryAspectCache = GalleryAspectCache(),
    prioritizing visible: [UUID] = [], firstPage: ([String: CGFloat]) -> Void = { _ in }
  ) async -> [String: CGFloat]? {
    guard !Task.isCancelled else { return nil }
    guard let store else { return [:] }
    cache.prepare(for: store)
    // In a folder or a search the first results can be at the very end of the
    // manifest. Settle their layout early without reflowing for every file.
    let first = sources.count > 64 ? Set(visible.prefix(64)) : []
    var result: [String: CGFloat] = [:]
    if !first.isEmpty {
      for source in sources where first.contains(source.id) {
        guard !Task.isCancelled else { return nil }
        result[source.filename] = await cache.ratio(for: source.id, filename: source.filename, store: store)
      }
      guard !Task.isCancelled else { return nil }
      if !result.isEmpty { firstPage(result) }
    }
    result.reserveCapacity(sources.count)
    for (index, source) in sources.enumerated() where !first.contains(source.id) {
      if index.isMultiple(of: 32) { await Task.yield() }
      guard !Task.isCancelled else { return nil }
      result[source.filename] = await cache.ratio(for: source.id, filename: source.filename, store: store)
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
    let id: UUID
    let index: Int
    let mediaHeight: CGFloat
  }

  struct Plan: Equatable {
    let columnWidth: CGFloat
    let columns: [[Placement]]
    /// Source and visual order: top-to-bottom, left-to-right on a tie. Keep this index
    /// for focus/navigation across lazy columns, and use the shelf item's UUID as its identity.
    let placements: [Placement]
    let height: CGFloat

    func tiles(in column: Int, items: [ShelfItem]) -> [Tile] {
      columns[column].map { Tile(id: items[$0.index].id, index: $0.index, mediaHeight: $0.mediaHeight) }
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
    chromeHeight: CGFloat = defaultChromeHeight, minimumMediaHeight: (Int) -> CGFloat = { _ in 0 }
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
      let previewHeight = max(mediaHeight(for: ratio, width: columnWidth), minimumMediaHeight(index))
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

  func layout(_ ratios: [CGFloat?], preferred: Double,
    minimumMediaHeight: (Int) -> CGFloat = { _ in 0 }) -> ShelfGalleryLayout.Plan {
    ShelfGalleryLayout.plan(width: width, aspectRatios: ratios, minimumColumnWidth: preferred,
      spacing: Self.spacing, maximumColumns: maxColumns, chromeHeight: ShelfCaptionLayout.windowHeight,
      minimumMediaHeight: minimumMediaHeight)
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
