import AppKit
import IslandCore
import XCTest

@testable import WorkbenchKit

final class ImageCollectionTests: XCTestCase {
  @MainActor func testReceiptDoesNotAttachAPreviousPinOrAnUnrelatedNoticeToANewImport() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root)
    let first = root.appendingPathComponent("first.png")
    let second = root.appendingPathComponent("second.png")
    try TestRaster.writePNG(to: first)
    try TestRaster.writePNG(to: second, variant: 9)
    XCTAssertTrue(model.importDroppedFile(first, pinImage: true))
    let pinned = try XCTUnwrap(model.items.first)
    let saved = try XCTUnwrap(model.imageSaveReceipt)
    XCTAssertEqual(saved.title(pinned: model.isPinned(saved.itemID)), "已保存并固定")
    XCTAssertNil(model.shelfNotice)
    XCTAssertTrue(model.importFile(first))
    let duplicate = try XCTUnwrap(model.imageSaveReceipt)
    XCTAssertTrue(duplicate.wasDuplicate)
    XCTAssertEqual(duplicate.itemID, pinned.id)
    XCTAssertEqual(duplicate.title(pinned: model.isPinned(pinned.id)), "已在库中 · 已固定")
    XCTAssertTrue(model.unpin(pinned.id))
    XCTAssertEqual(duplicate.title(pinned: model.isPinned(pinned.id)), "已在灵感库")
    XCTAssertTrue(model.pin(pinned))

    XCTAssertTrue(model.importFile(second))
    let latest = try XCTUnwrap(model.imageSaveReceipt)
    XCTAssertNotEqual(latest.itemID, pinned.id)
    XCTAssertEqual(latest.title(pinned: model.isPinned(latest.itemID)), "已保存到灵感库")
    XCTAssertNil(model.shelfNotice)
    XCTAssertTrue(model.unpin(pinned.id))
    XCTAssertNil(model.imageSaveReceipt)
    XCTAssertEqual(model.shelfNotice, "已取消固定。")
    XCTAssertTrue(model.importFile(second))
    XCTAssertNil(model.shelfNotice)
    XCTAssertNotNil(model.imageSaveReceipt)
    XCTAssertTrue(model.addText("保存的文本"))
    XCTAssertNil(model.imageSaveReceipt)
    XCTAssertTrue(model.importFile(second))
    let recent = try XCTUnwrap(model.store?.item(withID: latest.itemID))
    model.remove(recent)
    XCTAssertNil(model.imageSaveReceipt)
    XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
  }

  @MainActor func testRepeatedImageReusesAssetAndPersistsFirstKnownWebSource() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("fixture.png")
    try TestRaster.writePNG(to: file)
    let state = root.appendingPathComponent("state")
    let model = WorkbenchModel(root: state)
    let original = try XCTUnwrap(model.saveImportedFile(file))
    XCTAssertEqual(original.item.imageOrigin, .file)
    let url = try XCTUnwrap(URL(string: "https://example.invalid/reference/fixture.png"))
    XCTAssertTrue(model.importDroppedFile(file, pinImage: true, sourceURL: url))
    XCTAssertEqual(model.items.map(\.id), [original.item.id])
    XCTAssertEqual(model.pinnedImages.map(\.id), [original.item.id])
    XCTAssertEqual(model.imageSaveReceipt?.wasDuplicate, true)
    let reopened = WorkbenchModel(root: state)
    XCTAssertEqual(reopened.items.first?.sourceURL, url)
    reopened.shelfQuery = "example.invalid/reference"
    XCTAssertEqual(reopened.filteredItems(in: .images).map(\.id), [original.item.id])
  }

  @MainActor func testExplicitInspirationPasteUsesLibraryAndKeepsClipboardIntact() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("fixture.png")
    try TestRaster.writePNG(to: file)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.clearContents()
    let data = try Data(contentsOf: file)
    XCTAssertTrue(board.setData(data, forType: .png))
    let revision = board.changeCount
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    model.pasteIntoInspiration(from: board)
    let item = try XCTUnwrap(model.items.first)
    XCTAssertEqual(item.imageOrigin, .clipboard)
    XCTAssertEqual(item.autoDescribeImage, true)
    XCTAssertTrue(model.clipboardItems.isEmpty)
    XCTAssertTrue(model.pinnedImages.isEmpty)
    XCTAssertEqual(board.changeCount, revision)
    model.pasteIntoInspiration(from: board)
    XCTAssertEqual(model.items.map(\.id), [item.id])
    XCTAssertEqual(model.imageSaveReceipt?.wasDuplicate, true)
  }
}
