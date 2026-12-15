import Foundation
import XCTest

@testable import IslandCore

final class ShelfImportedMetadataTests: XCTestCase {
  private func temporary() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  func testPreservedMetadataKeepsImageNameAndTimestampAndDisablesAutomaticRenaming() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("image.jpg")
    try Data("image fixture".utf8).write(to: source)
    let created = Date(timeIntervalSince1970: 1_600_000_000)
    let store = try ShelfStore(root: root.appendingPathComponent("Shelf"))
    let item = try store.importCopy(from: source, title: "IMG_0012", autoDescribeImage: true,
      autoDescribeVideo: true, imageOrigin: .file, preservingMetadata: true, created: created).item
    XCTAssertEqual(item.title, "IMG_0012")
    XCTAssertEqual(item.created, created)
    XCTAssertNotEqual(item.autoDescribeImage, true)
    XCTAssertNotEqual(item.autoDescribeVideo, true)
    XCTAssertEqual(item.imageNamePending, false)
    XCTAssertEqual(item.videoNamePending, false)
    XCTAssertFalse(item.needsImageContentTitle)

    try store.applyImageContentTitles([item.id: "Automatic replacement"])
    XCTAssertEqual(store.items, [item])
    XCTAssertEqual(try ShelfStore(root: store.root).items, [item])
  }

  func testPreservedVideoMetadataKeepsNameAndDateAfterRestart() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("clip.mp4")
    try Data("video fixture".utf8).write(to: source)
    let created = Date(timeIntervalSince1970: 1_610_000_000)
    let store = try ShelfStore(root: root.appendingPathComponent("Shelf"))
    let item = try store.importCopy(from: source, title: "保留的视频名称", autoDescribeVideo: true,
      preservingMetadata: true, created: created).item
    let reopened = try XCTUnwrap(try ShelfStore(root: store.root).items.first)
    XCTAssertEqual(reopened, item)
    XCTAssertEqual(reopened.title, "保留的视频名称")
    XCTAssertEqual(reopened.created, created)
    XCTAssertNotEqual(reopened.autoDescribeVideo, true)
    XCTAssertEqual(reopened.videoNamePending, false)
  }

  func testPreservingDuplicateDoesNotOverwriteExistingMetadataOrScheduleAnalysis() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("image.jpg")
    try Data("duplicate fixture".utf8).write(to: source)
    let store = try ShelfStore(root: root.appendingPathComponent("Shelf"))
    let original = try store.importCopy(from: source, title: "Existing title", imageOrigin: .file,
      created: Date(timeIntervalSince1970: 1_500_000_000)).item
    let result = try store.importCopy(from: source, title: "Imported title", autoDescribeImage: true,
      autoDescribeVideo: true, imageOrigin: .web, sourceURL: URL(string: "https://example.com/imported"),
      preservingMetadata: true, created: Date(timeIntervalSince1970: 1_600_000_000))
    XCTAssertTrue(result.wasDuplicate)
    XCTAssertEqual(result.item, original)
    XCTAssertEqual(store.items, [original])
    XCTAssertEqual(try ShelfStore(root: store.root).items, [original])
  }

  func testInvalidImportedDateCannotCreatePartialItem() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("image.jpg")
    try Data("image fixture".utf8).write(to: source)
    let store = try ShelfStore(root: root.appendingPathComponent("Shelf"))
    XCTAssertThrowsError(try store.importCopy(from: source, preservingMetadata: true,
      created: Date(timeIntervalSince1970: .infinity)))
    XCTAssertTrue(store.items.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: store.root.appendingPathComponent("shelf.json").path))
    XCTAssertEqual(try Data(contentsOf: source), Data("image fixture".utf8))
  }
}
