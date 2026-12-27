import Foundation
import XCTest
@testable import IslandCore

final class ShelfMediaNameTests: XCTestCase {
  private func fixture(_ filename: String, video: Bool = false) throws -> (URL, ShelfStore, ShelfItem) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let source = root.appendingPathComponent(filename)
    try Data("local asset".utf8).write(to: source)
    let store = try ShelfStore(root: root.appendingPathComponent("Shelf"))
    let imported = try store.importCopy(from: source, autoDescribeImage: !video, autoDescribeVideo: video,
      imageOrigin: video ? nil : .file).item
    return (root, store, imported)
  }

  func testEditingPreservesDottedNumbersEmojiAndOriginalCaseAndAcceptsAPastedName() throws {
    let edit = try XCTUnwrap(ShelfMediaName(ShelfItem(title: "灯光测试.v1.JPG", filename: "image.jpg")))
    XCTAssertEqual(edit.suffix, ".JPG")
    XCTAssertEqual(edit.stem, "灯光测试.v1")
    XCTAssertEqual(try edit.title(for: "  夜景  👩🏽‍🎨  1.02.jpg  "), "夜景  👩🏽‍🎨  1.02.JPG")
    XCTAssertEqual(try edit.title(for: "IMG_12345"), "IMG_12345.JPG")
    XCTAssertEqual(try edit.title(for: "视频"), "视频.JPG")
    XCTAssertEqual(try edit.title(for: String(repeating: "画", count: 156)).count, 160)
    let doubled = try XCTUnwrap(ShelfMediaName(ShelfItem(title: "原图.jpg.jpg", filename: "img.jpg")))
    XCTAssertEqual(try doubled.title(for: doubled.stem), "原图.jpg.jpg")
    XCTAssertNil(ShelfMediaName(ShelfItem(title: "笔记", text: "内容")))
    XCTAssertNil(ShelfMediaName(ShelfItem(title: "设计图", filename: "file.pdf")))
  }

  func testUnsafeNamesAndFormatChangesAreRejectedBeforeWriting() throws {
    let (root, store, item) = try fixture("原图.png")
    defer { try? FileManager.default.removeItem(at: root) }
    for draft in ["", "   ", ".", "..", ".hidden", "a:b", "a/b", "a\\b", "a\nb", "\u{0000}", "a\u{202E}b",
      "截图.jpg", "片段.MP4", String(repeating: "图", count: 157), String(repeating: "👩🏽‍🎨", count: 90)] {
      XCTAssertThrowsError(try store.renameMedia(item, to: draft)) { XCTAssertTrue($0 is ShelfMediaName.Problem) }
    }
    XCTAssertEqual(store.items, [item])
    XCTAssertEqual(try ShelfStore(root: store.root, createIfMissing: false).items, [item])
  }

  func testManualImageTitleSurvivesAutomaticNamesReopenAndUndoWithoutChangingFile() throws {
    let (root, store, item) = try fixture("IMG_4234.png")
    defer { try? FileManager.default.removeItem(at: root) }
    let file = try XCTUnwrap(store.fileURL(for: item))
    let data = try Data(contentsOf: file)
    let renamed = try store.renameMedia(item, to: "IMG_127")
    XCTAssertEqual(renamed.title, "IMG_127.png")
    XCTAssertEqual(renamed.originalImageTitle, "IMG_4234.png")
    XCTAssertFalse(renamed.needsImageContentTitle)
    XCTAssertEqual(renamed.autoDescribeImage, true)
    let second = try store.renameMedia(renamed, to: "发布会灯光.v3")
    XCTAssertEqual(second.originalImageTitle, "IMG_4234.png")
    XCTAssertEqual(second.filename, item.filename)
    XCTAssertEqual(second.created, item.created)
    XCTAssertEqual(second.id, item.id)
    try store.applyPendingContentTitles(images: [item.id: "舞台灯光"], videos: [:])
    let reopened = try ShelfStore(root: store.root, createIfMissing: false)
    XCTAssertEqual(reopened.items, [second])
    XCTAssertEqual(reopened.fileURL(for: second), file)
    try reopened.restoreContentTitle(renamed, replacing: second)
    XCTAssertEqual(reopened.items, [renamed])
    let original = try XCTUnwrap(ShelfMediaName(renamed)?.originalStem)
    let restored = try reopened.renameMedia(renamed, to: original)
    XCTAssertEqual(restored.title, "IMG_4234.png")
    XCTAssertFalse(restored.needsImageContentTitle)
    XCTAssertEqual(try Data(contentsOf: file), data)
    XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("IMG_4234.png")), data)
  }

  func testManualVideoTitleKeepsFirstNameAndCanBeExplicitlyRegenerated() throws {
    let (root, store, item) = try fixture("手持镜头.01.MOV", video: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let renamed = try store.renameMedia(item, to: "走秀 B 机.mov")
    XCTAssertEqual(renamed.title, "走秀 B 机.MOV")
    XCTAssertEqual(renamed.originalVideoTitle, "手持镜头.01.MOV")
    XCTAssertEqual(renamed.videoNamePending, false)
    XCTAssertNil(renamed.originalImageTitle)
    XCTAssertEqual(renamed.autoDescribeVideo, true)
    try store.applyPendingContentTitles(images: [:], videos: [item.id: "背景人物"])
    XCTAssertEqual(store.items, [renamed])
    try store.applyVideoContentTitle("黑衣模特", to: renamed)
    let generated = try XCTUnwrap(store.items.first)
    XCTAssertEqual(generated.title, "黑衣模特.MOV")
    XCTAssertEqual(generated.originalVideoTitle, "手持镜头.01.MOV")
    try store.restoreContentTitle(renamed, replacing: generated)
    XCTAssertEqual(store.items, [renamed])
  }

  func testStaleReadOnlyAndMissingItemsNeverReplaceNewerMetadata() throws {
    let (root, store, item) = try fixture("海报.jpeg")
    defer { try? FileManager.default.removeItem(at: root) }
    let current = try store.renameMedia(item, to: "第一版")
    XCTAssertThrowsError(try store.renameMedia(item, to: "过期"))
    let readOnly = try ShelfStore(root: store.root, createIfMissing: false, writeAccess: { false })
    XCTAssertThrowsError(try readOnly.renameMedia(current, to: "无写入权限"))
    XCTAssertEqual(readOnly.items, [current])
    try FileManager.default.removeItem(at: XCTUnwrap(store.fileURL(for: current)))
    XCTAssertThrowsError(try store.renameMedia(current, to: "文件已丢失"))
    XCTAssertEqual(try ShelfStore(root: store.root, createIfMissing: false).items, [current])
  }
}
