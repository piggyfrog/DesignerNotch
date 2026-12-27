import IslandCore
import SwiftUI
import XCTest

@testable import WorkbenchKit

final class ShelfGalleryLayoutTests: XCTestCase {
  @MainActor func testWideVideoKeepsDurationClearOfCaptionWithoutChangingPanoramicPhotos() {
    let movie = ShelfItem(title: "宽银幕", filename: "wide.mov")
    let photo = ShelfItem(title: "全景", filename: "wide.png")
    let cache = LibraryGalleryListing.Cache()
    let listing = cache.listing(for: .init(items: [movie, photo], pinnedIDs: [], assignments: [:],
      presentation: .island(.all, requiredTag: nil), search: "", tags: [:], descriptions: [:], revision: 0))
    cache.recordVideoAspect(3.8, filename: movie.filename)
    let layouts: [(LibraryGalleryListing.Grid.Size, CGFloat)] = [
      (.island(width: 314), 30), (.window(viewport: 386, preferred: 110), 32)
    ]
    for (size, caption) in layouts {
      let grid = cache.grid(for: listing, ratios: ["wide.png": 3.8], size: size)
      let video = grid.plan.placements[0]
      let panorama = grid.plan.placements[1]
      let room = ShelfCaptionLayout(height: caption)
      XCTAssertGreaterThanOrEqual(video.mediaHeight, room.height + room.fade + 26)
      XCTAssertEqual(panorama.mediaHeight, grid.plan.columnWidth / 2.75, accuracy: 0.01)
      XCTAssertEqual(VideoPosterBadgeLayout(size: video.frame.size, captionInset: room.height + room.fade), .inline)
    }
  }

  @MainActor func testPosterRatiosOnlyReflowCurrentMoviesAndAreDroppedOnRemoval() {
    let movie = ShelfItem(title: "竖拍", filename: "portrait.mov")
    let photo = ShelfItem(title: "人像", filename: "portrait.png")
    let cache = LibraryGalleryListing.Cache()
    func layout(_ items: [ShelfItem]) -> LibraryGalleryListing.Grid {
      let listing = cache.listing(for: .init(items: items, pinnedIDs: [], assignments: [:],
        presentation: .island(.all, requiredTag: nil), search: "", tags: [:], descriptions: [:], revision: 0))
      return cache.grid(for: listing, ratios: [:], size: .island(width: 480))
    }
    let rows = [movie, photo]
    let initial = layout(rows)
    cache.recordVideoAspect(.nan, filename: movie.filename)
    cache.recordVideoAspect(-1, filename: movie.filename)
    cache.recordVideoAspect(0.5, filename: photo.filename)
    XCTAssertTrue(layout(rows) === initial)
    cache.recordVideoAspect(0.6, filename: movie.filename)
    let portrait = layout(rows)
    XCTAssertEqual(portrait.plan.placements[0].mediaHeight, portrait.plan.columnWidth / 0.6)
    XCTAssertEqual(portrait.plan.placements[1].mediaHeight, portrait.plan.columnWidth)
    cache.recordVideoAspect(0.6, filename: movie.filename)
    XCTAssertTrue(layout(rows) === portrait)
    _ = layout([photo])
    cache.recordVideoAspect(0.5, filename: movie.filename)
    XCTAssertEqual(layout(rows).plan, initial.plan)
  }

  @MainActor func testGridRetainsOnlyCurrentLayoutAndInvalidatesOnSizeRatioOrListingChange() {
    let items = (0..<9).map { ShelfItem(title: "\($0)", filename: "\($0).png") }
    let cache = LibraryGalleryListing.Cache()
    func rows(_ items: [ShelfItem]) -> LibraryGalleryListing {
      cache.listing(for: .init(items: items, pinnedIDs: [], assignments: [:], presentation: .island(.all, requiredTag: nil),
        search: "", tags: [:], descriptions: [:], revision: 0))
    }
    let initial = rows(items)
    let size = LibraryGalleryListing.Grid.Size.window(viewport: 700, preferred: 155)
    let first = cache.grid(for: initial, ratios: [:], size: size)
    XCTAssertTrue(first === cache.grid(for: rows(items), ratios: [:], size: size))
    let measured = cache.grid(for: initial, ratios: ["0.png": 2], size: size)
    XCTAssertFalse(first === measured)
    XCTAssertEqual(first.plan.placements[0].mediaHeight, 2 * measured.plan.placements[0].mediaHeight)
    let larger = cache.grid(for: initial, ratios: ["0.png": 2], size: .window(viewport: 700, preferred: 225))
    XCTAssertLessThan(larger.columns.count, measured.columns.count)
    let island = cache.grid(for: initial, ratios: ["0.png": 2], size: .island(width: 380))
    XCTAssertNotEqual(island.plan.columnWidth, larger.plan.columnWidth)
    let updated = rows(Array(items.reversed()))
    let changed = cache.grid(for: updated, ratios: ["0.png": 2], size: .island(width: 380))
    XCTAssertFalse(island === changed)
    for tile in changed.columns.joined() {
      XCTAssertEqual(tile.id, updated.visible[tile.index].id)
    }
  }

  func testNotesDoNotRepeatTheGeneratedTitleOrTruncateTheSavedText() {
    let line = "构图与排版 · 选片"
    let short = ShelfItem(title: line, text: line)
    XCTAssertNil(ShelfNoteSummary(short).distinctTitle)
    XCTAssertEqual(ShelfNoteSummary(short).excerpt, line)
    let text = String(repeating: "蓝天🌤️\n", count: 120)
    let long = ShelfItem(title: String(text.prefix(60)), text: text)
    let summary = ShelfNoteSummary(long)
    XCTAssertNil(summary.distinctTitle)
    XCTAssertEqual(summary.excerpt, String(text.prefix(200)))
    XCTAssertEqual(long.text, text)
    let named = ShelfItem(title: "风景", text: "  \n蓝天🌤️ \n")
    XCTAssertEqual(ShelfNoteSummary(named).distinctTitle, "风景")
    XCTAssertEqual(ShelfNoteSummary(named).excerpt, "蓝天🌤️")
    XCTAssertEqual(named.text, "  \n蓝天🌤️ \n")
  }

  func testHoverCaptionFitsPanoramasAndLeavesVideoBadgeSpaceUnchanged() {
    for height: CGFloat in [30, 32] {
      let video = ShelfCaptionLayout(height: height)
      XCTAssertEqual(video.height, height)
      XCTAssertEqual(video.fade, 10)
      var previous: CGFloat = 0
      for mediaHeight: CGFloat in [40, 49, 60, 72, 110, 160, 265, 600] {
        let layout = ShelfCaptionLayout(height: height, imageHeight: mediaHeight)
        XCTAssertTrue((26...height).contains(layout.height))
        XCTAssertTrue((5...28).contains(layout.fade))
        XCTAssertGreaterThanOrEqual(layout.fade, previous)
        XCTAssertLessThanOrEqual(layout.height + layout.fade, mediaHeight - 8)
        previous = layout.fade
      }
      XCTAssertEqual(previous, 28)
    }
  }

  func testEveryThumbnailStepMapsToOneReachableColumnCountAcrossWindowWidths() {
    for viewport in stride(from: 340.0, through: 2600.0, by: 2.5) {
      let sizing = LibraryGallerySizing(viewport: viewport)
      let initial = sizing.layout([1, 2, 0.75, nil], preferred: LibraryGallerySizing.defaultWidth)
      let previous = ShelfGalleryLayout.plan(width: viewport - 32, aspectRatios: [1, 2, 0.75, nil],
        minimumColumnWidth: 155, spacing: 12, maximumColumns: 10, chromeHeight: 32)
      XCTAssertEqual(initial, previous)
      for count in sizing.range {
        let width = sizing.preferredWidth(for: count)
        XCTAssertTrue((110...230).contains(width))
        let plan = sizing.layout([1, 2, 0.75, nil], preferred: width)
        XCTAssertEqual(plan.columns.count, count)
        XCTAssertEqual(plan.columnWidth, sizing.columns(preferred: width).width)
      }
    }
    XCTAssertEqual(LibraryGallerySizing(viewport: 395).range, 1...3)
    XCTAssertEqual(LibraryGallerySizing(viewport: 1240).range, 5...10)
    XCTAssertEqual(LibraryGallerySizing(viewport: 2490).range, 10...10)
  }

  @MainActor func testSliderTracksRapidReversalsWithoutWaitingForARedraw() {
    var value = LibraryGallerySizing.defaultWidth
    let preferred = Binding(get: { value }, set: { value = $0 })
    for viewport: CGFloat in [394, 646, 1240, 395, 2490] {
      let sizing = LibraryGallerySizing(viewport: viewport)
      let position = LibraryThumbnailSlider(sizing: sizing, preferred: preferred).position
      for count in Array(sizing.range.reversed()) + Array(sizing.range) {
        let step = Double(sizing.range.upperBound - count)
        position.wrappedValue = step
        XCTAssertEqual(position.wrappedValue, step)
        XCTAssertEqual(sizing.layout([], preferred: value).columns.count, count)
      }
      let last = value
      position.wrappedValue = .nan
      position.wrappedValue = -1
      position.wrappedValue = .infinity
      XCTAssertEqual(last, value)
    }
  }

  @MainActor func testRatiosFollowTheOwnedFileAcrossRenamingReplacementAndRefresh() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try ShelfStore(root: root.appendingPathComponent("Shelf"))
    let source = root.appendingPathComponent("wide.png")
    try TestRaster.writePNG(to: source, width: 8)
    let wide = try store.importCopy(from: source, imageOrigin: .file).item
    let request = GalleryAspectRequest(images: store.items, revision: 0)
    let wideName = try XCTUnwrap(wide.filename)
    let wideRatios = await request.load(from: store)
    XCTAssertEqual(wideRatios, [wideName: 2])
    try store.applyImageContentTitles([wide.id: "宽幅色卡"], replacingExisting: true)
    let renamed = try XCTUnwrap(store.item(withID: wide.id))
    XCTAssertNotEqual(wide.title, renamed.title)
    XCTAssertEqual(request, GalleryAspectRequest(images: store.items, revision: 0))
    XCTAssertNotEqual(request, GalleryAspectRequest(images: store.items, revision: 1))

    let portrait = root.appendingPathComponent("portrait.png")
    try TestRaster.writePNG(to: portrait, height: 8)
    let replacement = try store.replaceOwnedCopy(renamed, with: portrait, title: "竖版色卡.png").item
    let portraitName = try XCTUnwrap(replacement.filename)
    XCTAssertEqual(replacement.id, wide.id)
    let changed = GalleryAspectRequest(images: store.items, revision: 0)
    XCTAssertNotEqual(request, changed)
    let obsolete = await request.load(from: store)
    XCTAssertEqual(obsolete, [:])
    let newRatios = await changed.load(from: store)
    XCTAssertEqual(newRatios, [portraitName: 0.5])
    let task = Task { @MainActor in await changed.load(from: store) }
    task.cancel()
    let cancelled = await task.value
    XCTAssertNil(cancelled)
    try store.remove(replacement)
    let deleted = await changed.load(from: store)
    XCTAssertEqual(deleted, [:])
  }

  @MainActor func testFirstPageUsesFilteredOrderAndGalleryCacheSurvivesRefresh() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try ShelfStore(root: root.appendingPathComponent("Shelf"))
    let source = root.appendingPathComponent("wide.png")
    try TestRaster.writePNG(to: source, width: 8)
    for _ in 0..<70 { try store.importCopy(from: source, editedCopy: true) }
    let last = try XCTUnwrap(store.items.last)
    let lastName = try XCTUnwrap(last.filename)
    var reads = 0
    let cache = GalleryAspectCache { url in
      reads += 1
      return ThumbnailLoader.metadata(url)?.aspectRatio
    }
    var pages = 0
    let request = GalleryAspectRequest(images: store.items, revision: 0)
    let loaded = await request.load(from: store, cache: cache, prioritizing: [last.id]) { page in
      pages += 1
      XCTAssertEqual(page, [lastName: 2])
      XCTAssertEqual(reads, 1)
    }
    XCTAssertEqual(loaded?.count, 70)
    XCTAssertEqual(pages, 1)
    XCTAssertEqual(reads, 70)
    let refresh = GalleryAspectRequest(images: store.items, revision: 1)
    let unchanged = await refresh.load(from: store, cache: cache)
    XCTAssertEqual(unchanged, loaded)
    XCTAssertEqual(reads, 70)
    let file = try XCTUnwrap(store.fileURL(for: last))
    try TestRaster.writePNG(to: file, width: 4, height: 8)
    let changed = await refresh.load(from: store, cache: cache)
    XCTAssertEqual(changed?[lastName], 0.5)
    XCTAssertEqual(reads, 71)
    try FileManager.default.removeItem(at: file)
    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: source)
    let missing = await refresh.load(from: store, cache: cache)
    XCTAssertNil(missing?[lastName])
    XCTAssertEqual(missing?.count, 69)
    XCTAssertEqual(reads, 71)
  }

  @MainActor func testGalleryDoesNotReuseMeasurementsAcrossLibrariesOrInterruptedReplacements() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let first = try ShelfStore(root: root.appendingPathComponent("Shelf"))
    let source = root.appendingPathComponent("img.png")
    try TestRaster.writePNG(to: source, width: 8)
    let item = try first.importCopy(from: source).item
    let name = try XCTUnwrap(item.filename)
    let copy = root.appendingPathComponent("Copy")
    try FileManager.default.copyItem(at: first.root, to: copy)
    let second = try ShelfStore(root: copy)
    try TestRaster.writePNG(to: XCTUnwrap(second.fileURL(for: item)), height: 8)
    let request = GalleryAspectRequest(images: first.items, revision: 0)
    let cache = GalleryAspectCache()
    let wide = await request.load(from: first, cache: cache)
    let tall = await request.load(from: second, cache: cache)
    XCTAssertEqual(wide, [name: 2])
    XCTAssertEqual(tall, [name: 0.5])
    let replacing = GalleryAspectCache { file in
      let ratio = ThumbnailLoader.metadata(file)?.aspectRatio
      try? FileManager.default.removeItem(at: file)
      return ratio
    }
    let stale = await request.load(from: first, cache: replacing)
    XCTAssertEqual(stale, [:])
  }

  func testTileIDsAndHeightsStayWithTheirItemsWhenTheGridIsFilteredAndResorted() {
    let items = (0..<6).map { ShelfItem(title: "同名色卡.png", filename: "\($0).png") }
    let heights = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($1.id, 80 + CGFloat($0) * 16) })
    for subset in [items, Array(items.reversed()), [items[2], items[4], items[1]]] {
      let plan = ShelfGalleryLayout.plan(width: 314, aspectRatios: subset.map { 152 / heights[$0.id]! })
      let tiles = plan.columns.indices.flatMap { plan.tiles(in: $0, items: subset) }
      XCTAssertEqual(tiles.count, subset.count)
      XCTAssertEqual(Set(tiles.map(\.id)), Set(subset.map(\.id)))
      for tile in tiles {
        XCTAssertEqual(tile.mediaHeight, heights[tile.id]!, accuracy: 0.001)
      }
    }
  }

  func testAdaptiveColumnsPreserveSpacingAndUseTheAvailableWidth() {
    let ratios: [CGFloat?] = [1, 1, 1, 1, 1]
    for (width, count) in [(130.0, 1), (313.0, 1), (314.0, 2), (476.0, 3), (900.0, 4)] {
      let plan = ShelfGalleryLayout.plan(width: width, aspectRatios: ratios)
      XCTAssertEqual(plan.columns.count, count)
      XCTAssertEqual(
        plan.columnWidth * CGFloat(count) + CGFloat(count - 1) * 10,
        width, accuracy: 0.0001)
      XCTAssertTrue(plan.placements.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= width })
    }
    let empty = ShelfGalleryLayout.plan(width: 476, aspectRatios: [])
    XCTAssertEqual(empty.columns.count, 3, "Filtering does not resize the column grid")
    XCTAssertTrue(empty.placements.isEmpty)
    XCTAssertEqual(empty.height, 0)
  }

  func testGalleryBandCoversEveryVisibleCardAcrossTenThousandItems() {
    let samples: [CGFloat?] = [0.48, 1, 2.74, nil, 1.25, 0.76, 1.9]
    let ratios = (0..<10_000).map { samples[$0 % samples.count] }
    for width: CGFloat in [394, 754, 1650] {
      let plan = LibraryGallerySizing(viewport: width).layout(ratios, preferred: 155)
      for viewport: CGFloat in [380, 666, 1050] {
        for fraction: CGFloat in [0, 0.17, 0.5, 0.981, 1] {
          let y = (plan.height - viewport) * fraction
          let band = LibraryGalleryBand(offset: y, viewport: viewport, contentHeight: plan.height)
          var count = 0
          for column in plan.columns {
            let range = band.range(in: column)
            let expected = column.filter { $0.frame.maxY > y && $0.frame.minY < y + viewport }.map(\.index)
            let rendered = column[range].filter { $0.frame.maxY > y && $0.frame.minY < y + viewport }
            XCTAssertEqual(rendered.map(\.index), expected)
            XCTAssertTrue(rendered.allSatisfy { band.priority(for: $0.frame) == .visible })
            count += range.count
          }
          XCTAssertGreaterThan(count, 0)
          XCTAssertLessThan(count, 280)
        }
      }
    }
  }

  func testGalleryBandHandlesResizeOverscrollAndExactBoundaries() {
    let plan = ShelfGalleryLayout.plan(width: 200, aspectRatios: Array(repeating: 1, count: 65), spacing: 0)
    let first = LibraryGalleryBand(offset: 0, viewport: 400, contentHeight: plan.height)
    XCTAssertEqual(first, .init(offset: -45, viewport: 400, contentHeight: plan.height))
    XCTAssertEqual(first, .init(offset: 199.9, viewport: 400, contentHeight: plan.height))
    XCTAssertEqual(first.range(in: plan.columns[0]), 0..<4)
    XCTAssertTrue(first.range(in: []).isEmpty)
    let middle = LibraryGalleryBand(offset: 600, viewport: 400, contentHeight: plan.height)
    XCTAssertEqual(middle.range(in: plan.columns[0]), 2..<7)
    let priorities = plan.columns[0][2..<7].map { middle.priority(for: $0.frame) }
    XCTAssertEqual(priorities, [.nearby, .visible, .visible, .visible, .nearby])
    let last = LibraryGalleryBand(offset: 100_000, viewport: 400, contentHeight: plan.height)
    XCTAssertEqual(last.range(in: plan.columns[0]).upperBound, 65)
    XCTAssertEqual(last, .init(offset: plan.height - 400, viewport: 400, contentHeight: plan.height))
    let small = LibraryGalleryBand(offset: 2000, viewport: 700, contentHeight: 180)
    XCTAssertEqual(small.lower, 0)
    XCTAssertEqual(small.upper, 180)
  }

  func testReflowKeepsAnOnscreenSelectionWhenWindowOrThumbnailSizeChanges() throws {
    let ratios: [CGFloat?] = (0..<10_000).map { [0.55, 1, 1.2, 2.6][$0 % 4] }
    let original = LibraryGallerySizing(viewport: 754).layout(ratios, preferred: 155)
    let index = 4_121
    let inset = LibraryGallerySizing.padding
    let current = original.placements[index].frame
    let visible = CGRect(x: 0, y: current.midY + inset - 305, width: 754, height: 666)
    let anchor = try XCTUnwrap(GalleryReadingAnchor(in: original, visible: visible, selection: index))
    for (width, height, preferred) in [(394.0, 420.0, 155.0), (754, 666, 110), (754, 666, 230), (1140, 800, 180)] {
      let next = LibraryGallerySizing(viewport: width).layout(ratios, preferred: preferred)
      let y = try XCTUnwrap(anchor.offset(in: next, viewport: height))
      let item = next.placements[index].frame.offsetBy(dx: inset, dy: inset)
      XCTAssertGreaterThanOrEqual(item.minY, y - 0.01)
      XCTAssertLessThanOrEqual(item.maxY, y + height + 0.01)
      XCTAssertEqual((item.midY - y) / height, 305.0 / 666, accuracy: 0.001)
    }
  }

  func testReflowUsesTheReadingPositionWhenSelectionIsFarAway() throws {
    let ratios = Array<CGFloat?>(repeating: 1, count: 480)
    let current = LibraryGallerySizing(viewport: 754).layout(ratios, preferred: 155)
    let next = LibraryGallerySizing(viewport: 394).layout(ratios, preferred: 155)
    let visible = CGRect(x: 0, y: 9_700, width: 754, height: 666)
    let anchor = try XCTUnwrap(GalleryReadingAnchor(in: current, visible: visible, selection: 0))
    XCTAssertEqual(anchor.index, GalleryReadingAnchor(in: current, visible: visible, selection: nil)?.index)
    XCTAssertNotEqual(anchor.index, 0)
    let y = try XCTUnwrap(anchor.offset(in: next, viewport: 420))
    let frame = next.placements[anchor.index].frame.offsetBy(dx: 16, dy: 16)
    XCTAssertGreaterThan(frame.midY, y)
    XCTAssertLessThan(frame.midY, y + 420)
  }

  func testReflowKeepsEndsAndIgnoresDifferentListsOrEmptyViewports() {
    let ratios = Array<CGFloat?>(repeating: 1, count: 168)
    let old = LibraryGallerySizing(viewport: 754).layout(ratios, preferred: 155)
    let new = LibraryGallerySizing(viewport: 394).layout(ratios, preferred: 155)
    let top = CGRect(x: 0, y: 0, width: 754, height: 666)
    let bottom = top.offsetBy(dx: 0, dy: old.height + 32 - top.height)
    XCTAssertEqual(GalleryReadingAnchor(in: old, visible: top, selection: nil)?.offset(in: new, viewport: 420), 0)
    let last = GalleryReadingAnchor(in: old, visible: bottom, selection: 0)
    XCTAssertEqual(last?.offset(in: new, viewport: 420), new.height + 32 - 420)
    XCTAssertNil(GalleryReadingAnchor(in: old, visible: .zero, selection: 1)?.offset(in: new, viewport: 420))
    XCTAssertNil(GalleryReadingAnchor(in: old, visible: top, selection: nil)?.offset(in: new, viewport: 0))
    let other = LibraryGallerySizing(viewport: 754).layout([1], preferred: 155)
    XCTAssertNil(GalleryReadingAnchor(in: other, visible: top, selection: nil)?.offset(in: new, viewport: 420))
  }

  @MainActor func testRapidReflowIgnoresIntermediateOffsetsAndStaleCompletions() throws {
    let (wide, narrow, ids) = reflowGrids()
    let index = 192
    let start = wide.plan.placements[index].frame.midY + LibraryGallerySizing.padding - 295
    let history = GalleryReadingHistory()
    func report(_ grid: LibraryGalleryListing.Grid, _ y: CGFloat, _ height: CGFloat) -> CGFloat? {
      history.update(grid, ids: ids, selectedID: ids[index],
        viewport: CGRect(x: 0, y: y, width: grid === wide ? 754 : 394, height: height))
    }
    XCTAssertNil(report(wide, start, 666))
    let first = try XCTUnwrap(report(narrow, start, 420))
    let old = history.revision
    XCTAssertNil(report(narrow, first - 81, 420))
    let next = try XCTUnwrap(report(narrow, first, 595))
    history.settled(old)
    XCTAssertNil(report(narrow, next + 30, 595))
    let end = try XCTUnwrap(report(wide, next, 666))
    XCTAssertEqual(end, start, accuracy: 0.001)
    history.settled(history.revision)
    XCTAssertNil(report(wide, end + 0.5, 666))
    XCTAssertEqual(try XCTUnwrap(report(narrow, end + 0.5, 420)), first, accuracy: 0.001)
  }

  @MainActor func testScrollingAfterReflowReplacesTheReadingPositionAndReorderingDropsIt() throws {
    let (wide, narrow, ids) = reflowGrids()
    let history = GalleryReadingHistory()
    let initial = CGRect(x: 0, y: 3_500, width: 754, height: 666)
    XCTAssertNil(history.update(wide, ids: ids, selectedID: nil, viewport: initial))
    var current = CGRect(x: 0, y: 3_500, width: 394, height: 420)
    XCTAssertNotNil(history.update(narrow, ids: ids, selectedID: nil, viewport: current))
    history.settled(history.revision)
    current.origin.y = 18_000
    XCTAssertNil(history.update(narrow, ids: ids, selectedID: nil, viewport: current))
    let reading = try XCTUnwrap(GalleryReadingAnchor(in: narrow.plan, visible: current, selection: nil))
    let expected = try XCTUnwrap(reading.offset(in: wide.plan, viewport: initial.height))
    let actual = try XCTUnwrap(history.update(wide, ids: ids, selectedID: nil, viewport: initial))
    XCTAssertEqual(actual, expected, accuracy: 0.001)
    XCTAssertNil(history.update(narrow, ids: Array(ids.reversed()), selectedID: nil, viewport: current))
  }

  @MainActor func testHeightOnlyResizeDoesNotAddMarginToAnAlreadyVisibleSelection() throws {
    let (grid, _, ids) = reflowGrids()
    let index = 192
    let frame = grid.plan.placements[index].frame.offsetBy(dx: 0, dy: LibraryGallerySizing.padding)
    let original = CGRect(x: 0, y: frame.maxY + 5 - 666, width: 754, height: 666)
    let history = GalleryReadingHistory()
    XCTAssertNil(history.update(grid, ids: ids, selectedID: ids[index], viewport: original))
    var smaller = original
    smaller.size.height = 420
    let adjusted = try XCTUnwrap(history.update(grid, ids: ids, selectedID: ids[index], viewport: smaller))
    XCTAssertGreaterThanOrEqual(adjusted + smaller.height, frame.maxY)
    smaller.origin.y = adjusted
    history.settled(history.revision)
    XCTAssertNil(history.update(grid, ids: ids, selectedID: ids[index], viewport: smaller))
    let restored = try XCTUnwrap(history.update(grid, ids: ids, selectedID: ids[index],
      viewport: CGRect(origin: smaller.origin, size: original.size)))
    XCTAssertEqual(restored, original.minY, accuracy: 0.001)
  }

  @MainActor func testDelayedImageDimensionsKeepTheReadingPositionWithoutAWindowResize() throws {
    let items = (0..<640).map { ShelfItem(title: "服装", filename: "\($0).png") }
    let cache = LibraryGalleryListing.Cache()
    let list = cache.listing(for: .init(items: items, pinnedIDs: [], assignments: [:],
      presentation: .window(.category(.all), .newest), search: "", tags: [:], descriptions: [:], revision: 0))
    let size = LibraryGalleryListing.Grid.Size.window(viewport: 754, preferred: 155)
    let unresolved = cache.grid(for: list, ratios: [:], size: size)
    let ids = list.visibleIDs
    let visible = CGRect(x: 0, y: 12_100, width: 754, height: 666)
    for ratio: CGFloat in [0.55, 2.05] {
      let measured = Dictionary(uniqueKeysWithValues: items.map { ($0.filename!, ratio) })
      let resolved = cache.grid(for: list, ratios: measured, size: size)
      let onScreen = try XCTUnwrap(GalleryReadingAnchor(in: unresolved.plan, visible: visible, selection: nil))
      for selection in [onScreen.index + 1, 0] {
        let history = GalleryReadingHistory()
        let reading = try XCTUnwrap(GalleryReadingAnchor(in: unresolved.plan, visible: visible, selection: selection))
        XCTAssertNil(history.update(unresolved, ids: ids, selectedID: ids[selection], viewport: visible))
        let y = try XCTUnwrap(history.update(resolved, ids: ids, selectedID: ids[selection], viewport: visible))
        let current = resolved.plan.placements[reading.index].frame.offsetBy(dx: 16, dy: 16)
        XCTAssertTrue((y...y + visible.height).contains(current.midY))
        XCTAssertEqual(y, try XCTUnwrap(reading.offset(in: resolved.plan, viewport: visible.height)), accuracy: 0.01)
      }
    }
  }

  @MainActor func testMatchingMediaIDsPreserveTheEndWhenPostersArriveButDoNotNudgeAnUnchangedCard() throws {
    let cache = LibraryGalleryListing.Cache()
    let items = (0..<120).map { ShelfItem(title: "短片", filename: "\($0).mov") }
    let list = cache.listing(for: .init(items: items, pinnedIDs: [], assignments: [:],
      presentation: .window(.category(.all), .newest), search: "", tags: [:], descriptions: [:], revision: 0))
    let size = LibraryGalleryListing.Grid.Size.window(viewport: 394, preferred: 155)
    let unmeasured = cache.grid(for: list, ratios: [:], size: size)
    let top = CGRect(x: 0, y: 0, width: 394, height: 420)
    let bottom = top.offsetBy(dx: 0, dy: unmeasured.plan.height + 32 - top.height)
    let position = GalleryReadingHistory()
    let first = GalleryReadingHistory()
    let ids = list.visibleIDs
    XCTAssertNil(position.update(unmeasured, ids: ids, selectedID: nil, viewport: bottom))
    XCTAssertNil(first.update(unmeasured, ids: ids, selectedID: nil, viewport: top))
    for item in list.visible[24...64] { cache.recordVideoAspect(0.65, filename: item.filename) }
    let measured = cache.grid(for: list, ratios: [:], size: size)
    XCTAssertNil(first.update(measured, ids: ids, selectedID: nil, viewport: top))
    let offset = try XCTUnwrap(position.update(measured, ids: ids, selectedID: nil, viewport: bottom))
    XCTAssertEqual(offset, measured.plan.height + 32 - bottom.height, accuracy: 0.001)
  }

  @MainActor func testIslandAndWindowUseTheirActualCardGapsAndInsets() {
    let rows = (0..<32).map { ShelfItem(title: "风景", filename: "\($0).png") }
    let cache = LibraryGalleryListing.Cache()
    let list = cache.listing(for: .init(items: rows, pinnedIDs: [], assignments: [:],
      presentation: .island(.all, requiredTag: nil), search: "", tags: [:], descriptions: [:], revision: 0))
    for size: LibraryGalleryListing.Grid.Size in [.island(width: 528), .window(viewport: 754, preferred: 155)] {
      let grid = cache.grid(for: list, ratios: [:], size: size)
      let width: CGFloat
      switch size {
      case .island(let w):
        width = w
        XCTAssertEqual(grid.padding, 0)
        XCTAssertEqual(grid.spacing, ShelfGalleryLayout.defaultSpacing)
      case .window(let w, _):
        width = w
        XCTAssertEqual(grid.padding, LibraryGallerySizing.padding)
        XCTAssertEqual(grid.spacing, LibraryGallerySizing.spacing)
      }
      let columns = grid.plan.columns
      XCTAssertEqual(columns.last![0].frame.maxX + 2 * grid.padding, width, accuracy: 0.01)
      for column in columns {
        for (a, b) in zip(column, column.dropFirst()) {
          XCTAssertEqual(b.frame.minY - a.frame.maxY, grid.spacing, accuracy: 0.01)
        }
      }
    }
  }

  @MainActor func testIslandReadingAnchorKeepsTheBannerInViewAndTracksTheGridBelowIt() throws {
    let rows = (0..<450).map { ShelfItem(title: "微距", filename: "\($0).png") }
    let cache = LibraryGalleryListing.Cache()
    let list = cache.listing(for: .init(items: rows, pinnedIDs: [], assignments: [:],
      presentation: .island(.all, requiredTag: nil), search: "", tags: [:], descriptions: [:], revision: 0))
    let size = LibraryGalleryListing.Grid.Size.island(width: 528)
    let initial = cache.grid(for: list, ratios: [:], size: size)
    let ratios = Dictionary(uniqueKeysWithValues: rows.map { ($0.filename!, CGFloat(0.6)) })
    let loaded = cache.grid(for: list, ratios: ratios, size: size)
    let ids = list.visibleIDs
    for start: CGFloat in [-92, -40, 0, 11_432] {
      let history = GalleryReadingHistory()
      let rect = CGRect(x: 0, y: start, width: 528, height: 348)
      XCTAssertNil(history.update(initial, ids: ids, selectedID: nil, viewport: rect))
      let value = history.update(loaded, ids: ids, selectedID: nil, viewport: rect)
      if start <= 0 {
        XCTAssertNil(value)
      } else {
        let anchor = try XCTUnwrap(GalleryReadingAnchor(in: initial.plan, visible: rect, selection: nil, inset: 0))
        let y = try XCTUnwrap(value)
        XCTAssertEqual(y, try XCTUnwrap(anchor.offset(in: loaded.plan, viewport: rect.height)), accuracy: 0.001)
        XCTAssertTrue((y...y + rect.height).contains(loaded.plan.placements[anchor.index].frame.midY))
      }
    }
  }

  @MainActor private func importGrid(_ ids: [UUID], island: Bool = false) -> LibraryGalleryListing.Grid {
    let items = ids.map { ShelfItem(id: $0, title: "同名图片", filename: "\($0).png") }
    let cache = LibraryGalleryListing.Cache()
    let list = cache.listing(for: .init(items: items, pinnedIDs: [], assignments: [:],
      presentation: .island(.all, requiredTag: nil), search: "", tags: [:], descriptions: [:], revision: 1))
    return cache.grid(for: list, ratios: [:], size: island ? .island(width: 528) : .window(viewport: 754, preferred: 155))
  }

  @MainActor func testImportKeepsSelectedPhotoAtItsHeightThroughMultipleBatches() throws {
    var ids = (0..<360).map { _ in UUID() }
    let selected = ids[154]
    let history = GalleryReadingHistory()
    var grid = importGrid(ids)
    let y = grid.plan.placements[154].frame.midY + grid.padding - 288
    var rect = CGRect(x: 0, y: y, width: 754, height: 666)
    XCTAssertNil(history.update(grid, ids: ids, selectedID: selected, viewport: rect))
    for count in [24, 1, 7, 15] {
      ids.insert(contentsOf: (0..<count).map { _ in UUID() }, at: 0)
      grid = importGrid(ids)
      let next = history.update(grid, ids: ids, selectedID: selected, viewport: rect)
      rect.origin.y = next ?? rect.minY
      let index = try XCTUnwrap(ids.firstIndex(of: selected))
      XCTAssertEqual(grid.plan.placements[index].frame.midY + grid.padding - rect.minY, 288, accuracy: 0.01)
      history.settled(history.revision)
      XCTAssertNil(history.update(grid, ids: ids, selectedID: selected, viewport: rect))
    }
  }

  @MainActor func testImportKeepsVisibleIslandPhotoEvenWhenNewMatchesAreInterleaved() throws {
    let ids = (0..<360).map { _ in UUID() }
    let old = importGrid(ids, island: true)
    let rect = CGRect(x: 0, y: 9_400, width: 528, height: 348)
    let center = try XCTUnwrap(GalleryReadingAnchor(in: old.plan, visible: rect, selection: nil, inset: 0))
    let history = GalleryReadingHistory()
    XCTAssertNil(history.update(old, ids: ids, selectedID: nil, viewport: rect))
    var updated = ids
    for index in stride(from: 330, through: 10, by: -10) { updated.insert(UUID(), at: index) }
    let grid = importGrid(updated, island: true)
    let offset = try XCTUnwrap(history.update(grid, ids: updated, selectedID: nil, viewport: rect))
    let index = try XCTUnwrap(updated.firstIndex(of: ids[center.index]))
    XCTAssertEqual(grid.plan.placements[index].frame.midY - offset,
      old.plan.placements[center.index].frame.midY - rect.minY, accuracy: 0.01)
  }

  @MainActor func testImportShowsNewestAtTheTopAndKeepsTheBottomWhenReadingTheEnd() throws {
    let ids = (0..<360).map { _ in UUID() }
    let old = importGrid(ids, island: true)
    let added = (0..<24).map { _ in UUID() } + ids
    let grid = importGrid(added, island: true)
    for y in [-40.0, 0, old.plan.height - 348] {
      let rect = CGRect(x: 0, y: y, width: 528, height: 348)
      let history = GalleryReadingHistory()
      XCTAssertNil(history.update(old, ids: ids, selectedID: nil, viewport: rect))
      let offset = history.update(grid, ids: added, selectedID: nil, viewport: rect)
      if y <= 0 {
        XCTAssertNil(offset)
      } else {
        XCTAssertEqual(try XCTUnwrap(offset), grid.plan.height - rect.height, accuracy: 0.01)
      }
    }
  }

  @MainActor func testLargerReplacementReorderOrExplicitNewSelectionDoesNotRestoreOldPosition() {
    let old = (0..<360).map { _ in UUID() }
    let initial = importGrid(old)
    let extra = (0..<24).map { _ in UUID() }
    var changed = extra + old
    changed.swapAt(changed.count - 2, changed.count - 1)
    let replacement = extra + old.dropLast() + [UUID()]
    let rect = CGRect(x: 0, y: 6_300, width: 754, height: 666)
    for (ids, selected) in [(changed, old.first), (replacement, nil), (extra + old, extra.first)] {
      let larger = importGrid(ids)
      let history = GalleryReadingHistory()
      XCTAssertNil(history.update(initial, ids: old, selectedID: old.first, viewport: rect))
      XCTAssertNil(history.update(larger, ids: ids, selectedID: selected, viewport: rect))
    }
  }

  @MainActor func testAppendingBelowTheViewportDoesNotPullAClippedSelectionIntoView() {
    let ids = (0..<360).map { _ in UUID() }
    let old = importGrid(ids)
    let updated = ids + (0..<24).map { _ in UUID() }
    let next = importGrid(updated)
    let index = 154
    let partial = old.plan.placements[index].frame.midY + old.padding
    let rect = CGRect(x: 0, y: partial, width: 754, height: 666)
    let history = GalleryReadingHistory()
    XCTAssertNil(history.update(old, ids: ids, selectedID: ids[index], viewport: rect))
    XCTAssertNil(history.update(next, ids: updated, selectedID: ids[index], viewport: rect))
  }

  @MainActor private func reflowGrids()
    -> (LibraryGalleryListing.Grid, LibraryGalleryListing.Grid, [UUID]) {
    let items = (0..<480).map { ShelfItem(title: "色卡", filename: "\($0).png") }
    let cache = LibraryGalleryListing.Cache()
    let list = cache.listing(for: .init(items: items, pinnedIDs: [], assignments: [:],
      presentation: .window(.category(.all), .newest), search: "", tags: [:], descriptions: [:], revision: 0))
    let wide = cache.grid(for: list, ratios: [:], size: .window(viewport: 754, preferred: 155))
    let narrow = cache.grid(for: list, ratios: [:], size: .window(viewport: 394, preferred: 155))
    return (wide, narrow, list.visibleIDs)
  }

  func testGalleryScrollAnchorCentersTargetsAndClampsAtBothEnds() {
    let plan = LibraryGallerySizing(viewport: 520).layout(Array(repeating: 1, count: 130), preferred: 155)
    let height: CGFloat = 420
    let inset = LibraryGallerySizing.padding
    let travel = plan.height + 2 * inset - height
    XCTAssertEqual(plan.anchor(for: 0, viewport: height), .top)
    XCTAssertEqual(plan.anchor(for: 129, viewport: height), .bottom)
    let anchor = plan.anchor(for: 55, viewport: height)
    XCTAssertEqual(anchor.y * travel + height / 2, plan.placements[55].frame.midY + inset, accuracy: 0.001)
    XCTAssertEqual(plan.anchor(for: -1, viewport: height), .top)
    XCTAssertEqual(plan.anchor(for: 0, viewport: plan.height + 50), .top)
  }

  func testMasonryPlacesEachNextItemAtTheShortestColumnWithStableLeftTies() {
    let plan = ShelfGalleryLayout.plan(width: 314, aspectRatios: [1, 2, 0.5, nil, 1.5])
    XCTAssertEqual(plan.placements.map(\.index), [0, 1, 2, 3, 4])
    XCTAssertEqual(plan.placements.map(\.column), [0, 1, 1, 0, 0])
    XCTAssertEqual(plan.columns.map { $0.map(\.index) }, [[0, 3, 4], [1, 2]])
    XCTAssertEqual(plan.placements.map(\.frame.minY), [0, 0, 86, 162, 262])
    for entry in plan.placements {
      XCTAssertEqual(entry.frame.height, entry.mediaHeight + (entry.index == 3 ? 38 : 0), accuracy: 0.0001)
    }
    XCTAssertEqual(plan.height, 390)
  }

  func testOrdinaryImageRatiosAreExactAndExtremeMediaFramesStayUsable() {
    let plan = ShelfGalleryLayout.plan(
      width: 200,
      aspectRatios: [16.0 / 9, 0.5, 0.01, 100, CGFloat.nan, nil])
    let previews = plan.placements.map(\.mediaHeight)
    XCTAssertEqual(previews[0], 112.5, accuracy: 0.0001)
    XCTAssertEqual(previews[1], 400, accuracy: 0.0001)
    XCTAssertEqual(previews[2], 200 / 0.45, accuracy: 0.0001)
    XCTAssertEqual(previews[3], 200 / 2.75, accuracy: 0.0001)
    XCTAssertEqual(previews[4], 200)
    XCTAssertEqual(previews[5], 52)
  }
}
