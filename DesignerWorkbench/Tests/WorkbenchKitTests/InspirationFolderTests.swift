import Foundation
import IslandCore
import XCTest

@testable import WorkbenchKit

final class InspirationFolderTests: XCTestCase {
  @MainActor func testMovingAndRemovingFoldersPreservesTheShelfAndPin() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let state = root.appendingPathComponent("Library")
    let model = WorkbenchModel(root: state)
    let file = root.appendingPathComponent("sample.png")
    try TestRaster.writePNG(to: file)
    let item = try XCTUnwrap(model.saveImportedFile(file)?.item)
    XCTAssertTrue(model.pin(item))
    let shelf = try XCTUnwrap(model.url(for: item))
    let original = try Data(contentsOf: shelf)
    let folders = InspirationFolders(model: model)
    let initial = try folders.save(name: " 海报 ", description: "紫色 圆环")
    let other = try folders.save(name: "插画", description: "几何构图")
    let duplicateStore = InspirationFolders(model: model)

    try folders.move([item.id], into: initial)
    XCTAssertThrowsError(try duplicateStore.move([item.id], into: other))
    let reopened = InspirationFolders(model: model)
    XCTAssertEqual(reopened.folderID(for: item.id), initial.id)
    XCTAssertThrowsError(try reopened.move([item.id, UUID()], into: other))
    XCTAssertEqual(reopened.folderID(for: item.id), initial.id)
    let edited = try reopened.save(name: "海报精选", description: initial.description, replacing: initial)
    XCTAssertEqual(edited.id, initial.id)
    XCTAssertEqual(reopened.folderID(for: item.id), edited.id)
    try reopened.move([item.id], into: other)
    XCTAssertEqual(reopened.folderID(for: item.id), other.id)
    try reopened.remove(other)
    XCTAssertNil(InspirationFolders(model: model).folderID(for: item.id))
    XCTAssertEqual(model.items.map(\.id), [item.id])
    XCTAssertTrue(model.isPinned(item.id))
    XCTAssertEqual(try Data(contentsOf: shelf), original)
  }

  func testMatcherUsesTitleTagsAndDescriptionAndRequiresMultipleTerms() {
    let full = ShelfItem(title: "海报", filename: "poster.png")
    let partial = ShelfItem(title: "紫色海报", filename: "second.png")
    let unrelated = ShelfItem(title: "浅紫色家具", filename: "chair.png")
    let matches = InspirationFolderMatcher(description: "紫色 圆环 海报").candidates(
      for: [partial, unrelated, full],
      tags: [full.id: ["紫色插画"]],
      descriptions: [full.id: "居中放置一个圆环"])
    XCTAssertEqual(matches.map(\.id), [full.id, partial.id])
    XCTAssertTrue(matches[0].terms.contains("圆环"))
  }
}
