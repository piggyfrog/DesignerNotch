import IslandCore
import SwiftUI
import XCTest

@testable import WorkbenchKit

final class ShelfGalleryLayoutTests: XCTestCase {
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
