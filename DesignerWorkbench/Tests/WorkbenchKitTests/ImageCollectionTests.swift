import AppKit
import IslandCore
import XCTest

@testable import WorkbenchKit

final class ImageCollectionTests: XCTestCase {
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
