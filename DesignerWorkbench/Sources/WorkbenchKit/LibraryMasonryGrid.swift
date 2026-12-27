import SwiftUI

/// All columns share one coordinate space. Asking independent lazy stacks to
/// estimate thousands of unequal heights can leave a whole column blank.
struct LibraryGalleryBand: Equatable {
  let lower: CGFloat
  let upper: CGFloat
  private let visibleStart: CGFloat
  private let visibleEnd: CGFloat

  init(offset: CGFloat, viewport: CGFloat, contentHeight: CGFloat) {
    let height = viewport.isFinite ? max(1, viewport) : 1
    let total = contentHeight.isFinite ? max(0, contentHeight) : 0
    let y = min(max(0, offset.isFinite ? offset : 0), max(0, total - height))
    // Quantize changes and keep a little more than one fast scroll tick
    // beyond the visible range. Each extra row carries gestures and a menu.
    let step = min(512, max(192, height / 2))
    let buffer = min(144, step * 0.6)
    let origin = (y / step).rounded(.down) * step
    lower = max(0, origin - buffer)
    upper = min(total, origin + height + step + buffer)
    // Cover every scroll position in this step, including the last pixel.
    visibleStart = origin
    visibleEnd = min(total, origin + height + step)
  }

  func priority(for frame: CGRect) -> ThumbnailPipeline.Priority {
    frame.maxY > visibleStart && frame.minY < visibleEnd ? .visible : .nearby
  }

  func range(in column: [ShelfGalleryLayout.Placement]) -> Range<Int> {
    var start = 0, end = column.count
    while start < end {
      let mid = start + (end - start) / 2
      if column[mid].frame.maxY <= lower { start = mid + 1 }
      else { end = mid }
    }
    end = start
    while end < column.count && column[end].frame.minY < upper { end += 1 }
    return start..<end
  }
}

/// When columns change, preserve the same picture and its position in the
/// viewport. Reuse this value through a resize gesture to avoid gradual drift.
struct GalleryReadingAnchor {
  private(set) var index: Int
  private let inset: CGFloat
  private let fraction: CGFloat
  private let edgeGap: CGFloat
  private let selected: Bool
  private let atTop: Bool
  private let atBottom: Bool
  private var count: Int

  init?(in plan: ShelfGalleryLayout.Plan, visible: CGRect, selection: Int?,
    inset: CGFloat = LibraryGallerySizing.padding) {
    guard visible.height > 0, visible.width > 0, !plan.placements.isEmpty else { return nil }
    self.inset = inset
    let rect = visible.offsetBy(dx: -inset, dy: -inset)
    if let selection, plan.placements.indices.contains(selection),
      plan.placements[selection].frame.intersects(rect) {
      index = selection
    } else {
      let band = LibraryGalleryBand(offset: rect.minY, viewport: rect.height, contentHeight: plan.height)
      var nearest: Int?
      var distance = CGFloat.infinity
      for column in plan.columns {
        for tile in column[band.range(in: column)] where tile.frame.intersects(rect) {
          let d = hypot(tile.frame.midX - rect.midX, tile.frame.midY - rect.midY)
          if d < distance { nearest = tile.index; distance = d }
        }
      }
      guard let nearest else { return nil }
      index = nearest
    }
    count = plan.placements.count
    selected = index == selection
    let frame = plan.placements[index].frame
    fraction = (frame.midY - rect.minY) / rect.height
    edgeGap = max(0, min(inset, frame.minY - rect.minY, rect.maxY - frame.maxY))
    atTop = visible.minY <= 0.5
    atBottom = visible.maxY >= plan.height + 2 * inset - 0.5
  }

  /// Preserve the old card through insertions, even with name sorting.
  /// A reorder or replacement must not inherit another list's location.
  func afterInsertions(from old: [UUID], to new: [UUID]) -> Self? {
    guard !atTop, old.count == count, new.count > count else { return nil }
    var updated = self
    var source = 0
    for (destination, id) in new.enumerated() where old[source] == id {
      if source == index { updated.index = destination }
      source += 1
      if source == count {
        updated.count = new.count
        return updated
      }
    }
    return nil
  }

  /// Deferred metadata can move this card without any change to the window.
  /// A poster loaded farther down should not pull a partially visible card up.
  func moved(from old: ShelfGalleryLayout.Plan, index oldIndex: Int, to new: ShelfGalleryLayout.Plan) -> Bool {
    guard old.placements.indices.contains(oldIndex), new.placements.count == count else { return false }
    let before = old.placements[oldIndex].frame
    let after = new.placements[index].frame
    return before.minY != after.minY || before.height != after.height
      || (atBottom && old.height != new.height)
  }

  func offset(in plan: ShelfGalleryLayout.Plan, viewport: CGFloat) -> CGFloat? {
    let extent = plan.height + 2 * inset - viewport
    guard extent > 0, viewport > 0, plan.placements.count == count else { return nil }
    let frame = plan.placements[index].frame.offsetBy(dx: inset, dy: inset)
    if atTop, !selected || frame.midY < viewport { return 0 }
    if atBottom, !selected || frame.midY > extent { return extent }
    let margin = min(viewport / 2, frame.height / 2 + edgeGap)
    let y = min(viewport - margin, max(margin, fraction * viewport))
    return min(extent, max(0, frame.midY - y))
  }
}

/// Retain the reading position across changes in column count, tile size and
/// viewport height. Observing a precise scroll offset here doesn't redraw cards.
@MainActor final class GalleryReadingHistory {
  private var previous: LibraryGalleryListing.Grid?
  private var previousIDs: [UUID] = []
  private var previousSelection: UUID?
  private var visible = CGRect.zero
  private var anchor: GalleryReadingAnchor?
  private var adjusting = false
  private(set) var revision: UInt = 0

  func settled(_ revision: UInt) {
    if self.revision == revision { adjusting = false }
  }

  func update(_ grid: LibraryGalleryListing.Grid, ids: [UUID], selectedID: UUID?,
    viewport: CGRect) -> CGFloat? {
    defer {
      previous = grid
      previousIDs = ids
      previousSelection = selectedID
      visible = viewport
    }
    if previousSelection != selectedID { anchor = nil }
    guard let previous else { return nil }
    if previous === grid, visible.height == viewport.height {
      // The scroll view can round a requested position to a display pixel.
      if !adjusting, let y = anchor?.offset(in: grid.plan, viewport: viewport.height),
        abs(y - viewport.minY) > 1 { anchor = nil }
      return nil
    }
    revision &+= 1
    adjusting = false
    // The island may have a status banner above the grid. At the top of
    // the list its bottom edge is visible and the grid origin is negative.
    guard visible.minY >= -0.5 else {
      anchor = nil
      return nil
    }
    let changed = ids != previousIDs
    if changed, ids.count <= previousIDs.count || visible.minY <= 0.5 {
      anchor = nil
      return nil
    }
    if anchor == nil {
      let selection = selectedID.flatMap { previousIDs.firstIndex(of: $0) }
      // A newly selected copy has its own explicit scroll destination.
      if changed, selectedID != nil, selection == nil { return nil }
      anchor = GalleryReadingAnchor(in: previous.plan, visible: visible,
        selection: selection, inset: previous.padding)
    }
    guard let original = anchor else { return nil }
    if changed { anchor = original.afterInsertions(from: previousIDs, to: ids) }
    guard let anchor,
      visible.height != viewport.height || anchor.moved(from: previous.plan, index: original.index, to: grid.plan),
      let offset = anchor.offset(in: grid.plan, viewport: viewport.height),
      abs(offset - viewport.minY) > 0.5 else { return nil }
    adjusting = true
    return offset
  }
}

private struct GalleryViewportSample: Equatable {
  let grid: ObjectIdentifier
  let rect: CGRect
}

/// Keep AppKit's native scroll view and keyboard responder. Only build cards
/// intersecting a buffered band, positioned using the measured masonry plan.
struct LibraryMasonryGrid<Card: View>: View {
  let grid: LibraryGalleryListing.Grid
  let viewportHeight: CGFloat
  let ids: [UUID]
  let selectedID: UUID?
  let reposition: (UnitPoint) -> Void
  let card: (ShelfGalleryLayout.Tile, ThumbnailPipeline.Priority) -> Card
  @State private var history = GalleryReadingHistory()
  @State private var visible: LibraryGalleryBand?

  var body: some View {
    let identity = ObjectIdentifier(grid)
    let plan = grid.plan
    let band = visible ?? LibraryGalleryBand(offset: 0, viewport: viewportHeight, contentHeight: plan.height)
    HStack(alignment: .top, spacing: grid.spacing) {
      ForEach(plan.columns.indices, id: \.self) { column in
        let placements = plan.columns[column]
        let rows = band.range(in: placements)
        VStack(spacing: grid.spacing) {
          ForEach(grid.columns[column][rows]) { tile in
            let frame = plan.placements[tile.index].frame
            card(tile, band.priority(for: frame))
              .frame(width: plan.columnWidth, height: frame.height)
          }
        }
        .padding(.top, rows.isEmpty ? 0 : placements[rows.lowerBound].frame.minY)
        .frame(width: plan.columnWidth, alignment: .top)
      }
    }
    .frame(height: plan.height, alignment: .top)
    .padding(grid.padding)
    .onGeometryChange(for: GalleryViewportSample.self) { proxy in
      GalleryViewportSample(grid: identity, rect: proxy.bounds(of: .scrollView(axis: .vertical)) ?? .zero)
    } action: { sample in
      guard sample.grid == identity, sample.rect.height > 0, sample.rect.width > 0 else { return }
      let rect = sample.rect
      let offset = history.update(grid, ids: ids, selectedID: selectedID, viewport: rect)
      let next = LibraryGalleryBand(offset: (offset ?? rect.minY) - grid.padding,
        viewport: rect.height, contentHeight: plan.height)
      if next != visible { visible = next }
      if let offset {
        let extent = plan.height + 2 * grid.padding - rect.height
        let revision = history.revision
        reposition(UnitPoint(x: 0.5, y: offset / extent))
        // AppKit reports intermediate scroll positions during this layout.
        // Ignore them for anchor selection, without delaying the actual scroll.
        Task { @MainActor [history] in
          await Task.yield()
          history.settled(revision)
        }
      }
    }
  }
}

extension ShelfGalleryLayout.Plan {
  enum Marker: Hashable { case canvas }

  /// A stable scroll target for cards that have not been built yet.
  func anchor(for index: Int, viewport: CGFloat) -> UnitPoint {
    let inset = LibraryGallerySizing.padding
    let extent = height + 2 * inset - viewport
    guard extent > 0, placements.indices.contains(index) else { return .top }
    let y = (placements[index].frame.midY + inset - viewport / 2) / extent
    return UnitPoint(x: 0.5, y: min(1, max(0, y)))
  }
}
