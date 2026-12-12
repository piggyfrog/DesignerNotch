import AppKit
import ImageIO
import IslandCore
import UniformTypeIdentifiers
import XCTest

@testable import WorkbenchKit

final class ClipboardImportTests: XCTestCase {
  @MainActor func testExteriorPasteReportsFailureWithoutPresentingWorkbenchDialog() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let session = WorkbenchSession(root: root)
    let model = session.model
    var failures: [String] = []

    XCTAssertTrue(board.setData(Data("not a PNG".utf8), forType: .png))
    XCTAssertFalse(model.importClipboard(from: board, onFailure: { failures.append($0) }))
    XCTAssertEqual(failures, [ClipboardImportError.invalidImage.localizedDescription])
    XCTAssertNil(model.error)
    XCTAssertFalse(session.isPresentingDialog)
    XCTAssertTrue(model.clipboardItems.isEmpty)

    board.clearContents()
    XCTAssertTrue(board.setString("New text after failed image", forType: .string))
    XCTAssertTrue(model.importClipboard(from: board, onFailure: { failures.append($0) }))
    XCTAssertEqual(failures.count, 1)
    XCTAssertEqual(model.clipboardItems.first?.text, "New text after failed image")
    XCTAssertFalse(session.isPresentingDialog)
  }

  @MainActor func testTextImportUsesPersistentClipboardLibraryAndNeverChangesClipboard() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let text = String(repeating: "正文", count: 80) + " 森林灵感 https://example.com/idea"
    board.setString(text, forType: .string)
    let revision = board.changeCount
    let model = WorkbenchModel(root: root)
    model.shelfQuery = "原来的搜索"
    XCTAssertTrue(model.importClipboard(from: board))
    XCTAssertEqual(board.changeCount, revision)
    XCTAssertEqual(board.string(forType: .string), text)
    XCTAssertEqual(model.clipboardItems.first?.text, text)
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertEqual(model.selectedTab, 4)
    model.clipboardQuery = "森林"
    XCTAssertEqual(model.filteredClipboardItems.count, 1)
    model.clipboardQuery = "不存在的搜索"
    XCTAssertTrue(model.filteredClipboardItems.isEmpty)
    XCTAssertEqual(WorkbenchModel(root: root).clipboardItems.first?.text, text)
  }

  @MainActor func testImageWinsOverAccompanyingURLAndUsesSeparateLibrary() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let image = root.appendingPathComponent("TEST-original.png")
    try TestRaster.writePNG(to: image)
    let original = try Data(contentsOf: image)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setData(original, forType: .png)
    board.setString("https://example.com/image.png", forType: .string)
    let revision = board.changeCount
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    XCTAssertTrue(model.importClipboard(from: board))
    let item = try XCTUnwrap(model.clipboardItems.first)
    XCTAssertNil(item.text)
    let saved = try XCTUnwrap(model.url(for: item))
    let source = try XCTUnwrap(CGImageSourceCreateWithURL(saved as CFURL, nil))
    let properties = try XCTUnwrap(
      CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 4)
    XCTAssertEqual(properties[kCGImagePropertyPixelHeight] as? Int, 4)
    XCTAssertEqual(board.changeCount, revision)
    XCTAssertEqual(board.data(forType: .png), original)
    XCTAssertEqual(try Data(contentsOf: image), original)
  }

  @MainActor func testNonImageFileCopyIsRejectedAndKeepsOriginal() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("TEST-design.txt")
    let bytes = Data("TEST material".utf8)
    try bytes.write(to: file)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    XCTAssertTrue(board.writeObjects([file as NSURL]))
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    XCTAssertFalse(model.importClipboard(from: board))
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertTrue(model.clipboardItems.isEmpty)
    XCTAssertEqual(try Data(contentsOf: file), bytes)
  }

  @MainActor func testEmptyCorruptOrOversizedClipboardDoesNotCreateRecordsOrLoseDraft() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let model = WorkbenchModel(root: root)
    model.draftText = "未完成的灵感"
    XCTAssertFalse(model.importClipboard(from: board))
    board.setData(Data("not an image".utf8), forType: .png)
    XCTAssertFalse(model.importClipboard(from: board))
    board.clearContents()
    board.setString(String(repeating: "a", count: 100_001), forType: .string)
    XCTAssertFalse(model.importClipboard(from: board))
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertEqual(model.draftText, "未完成的灵感")
    XCTAssertNotNil(model.error)
  }

  @MainActor func testFailedImageSaveLeavesClipboardIntact() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let image = root.appendingPathComponent("TEST.png")
    try TestRaster.writePNG(to: image)
    let bytes = try Data(contentsOf: image)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setData(bytes, forType: .png)
    let state = root.appendingPathComponent("state")
    let model = WorkbenchModel(root: state)
    try FileManager.default.createDirectory(
      at: state.appendingPathComponent("ClipboardLibrary/Items/shelf.json"),
      withIntermediateDirectories: true)
    XCTAssertFalse(model.importClipboard(from: board))
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertEqual(board.data(forType: .png), bytes)
  }

  @MainActor func testReadOnlyImportCannotPersistAndSuccessfulDraftIsVisibleAfterSearch() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setString("TEST private board", forType: .string)
    let readonly = WorkbenchModel(root: root, storageWritable: false)
    XCTAssertFalse(readonly.importClipboard(from: board))
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    let model = WorkbenchModel(root: root)
    model.shelfQuery = "以前的搜索"
    model.draftText = "TEST 新灵感"
    model.saveDraft()
    XCTAssertEqual(model.filteredItems().count, 1)
    XCTAssertEqual(model.shelfQuery, "")
    XCTAssertEqual(model.draftText, "")
  }
  @MainActor func testClipboardImageRespectsOrientationWithoutShrinkingOriginalPixels() throws {
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: 2, height: 3, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let image = try XCTUnwrap(context.makeImage())
    let bytes = NSMutableData()
    let output = try XCTUnwrap(
      CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(output, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(output))
    let normalized = try ClipboardReader.normalizedImage(bytes as Data)
    let source = try XCTUnwrap(CGImageSourceCreateWithData(normalized as CFData, nil))
    let properties = try XCTUnwrap(
      CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 3)
    XCTAssertEqual(properties[kCGImagePropertyPixelHeight] as? Int, 2)
  }

}
