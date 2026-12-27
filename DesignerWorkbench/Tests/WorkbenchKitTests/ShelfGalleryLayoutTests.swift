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
