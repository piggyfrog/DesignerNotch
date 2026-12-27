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

  @MainActor func testRepeatedLocalVideoUsesContentAndLeavesExplicitCopiesAndPackagesIndependent() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try ShelfStore(root: root.appendingPathComponent("Shelf"))
    let video = root.appendingPathComponent("场景.mov")
    let other = root.appendingPathComponent("镜头二.mp4")
    let image = root.appendingPathComponent("测试.png")
    var bytes = Data(repeating: 2, count: 1_048_579)
    for file in [video, other, image] { try bytes.write(to: file) }
    _ = try await store.importSelectedFile(from: image, isImage: true, isVideo: false)
    let first = try await store.importSelectedFile(from: video, isImage: false, isVideo: true)
    XCTAssertFalse(first.wasDuplicate)
    let repeated = try await store.importSelectedFile(from: other, isImage: false, isVideo: true)
    XCTAssertTrue(repeated.wasDuplicate)
    XCTAssertEqual(repeated.item, first.item)
    bytes[bytes.count - 1] = 3
    try bytes.write(to: video)
    let changed = try await store.importSelectedFile(from: video, isImage: false, isVideo: true)
    XCTAssertFalse(changed.wasDuplicate)
    XCTAssertNotEqual(changed.item.id, first.item.id)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.fileURL(for: first.item))).last, 2)
    let explicit = try store.importCopy(from: video, title: "导出副本", editedCopy: true)
    XCTAssertFalse(explicit.wasDuplicate)
    let archive = try await store.importPackageFile(from: other, isImage: false, title: "存档片段",
      sourceURL: nil, created: nil, previous: [])
    XCTAssertFalse(archive.wasDuplicate)
    XCTAssertEqual(archive.item.title, "存档片段")
    XCTAssertEqual(store.items.count, 5)
  }

  @MainActor func testMatchingLocalVideoCanBeLocatedEvenAtTheImportLimit() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try ShelfStore(root: root.appendingPathComponent("Shelf"), limits: .init(maxItems: 1))
    let video = root.appendingPathComponent("光影.mov")
    try Data("same video".utf8).write(to: video)
    let original = try store.importCopy(from: video, title: "我的标题", preservingMetadata: true).item
    let match = try await store.importSelectedFile(from: video, isImage: false, isVideo: true)
    XCTAssertTrue(match.wasDuplicate)
    XCTAssertEqual(match.item, original)
    XCTAssertEqual(store.items, [original])
    XCTAssertEqual(try ShelfStore(root: store.root).items, [original])
  }

  @MainActor func testTwoSimultaneousLocalVideoImportsPublishOnlyOneOwnedFile() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try ShelfStore(root: root.appendingPathComponent("Shelf"))
    let source = root.appendingPathComponent("光影.mov")
    try Data(repeating: 42, count: 1_048_579).write(to: source)
    let imports = (0..<2).map { _ in
      Task { @MainActor in try await store.importSelectedFile(from: source, isImage: false, isVideo: true) }
    }
    let first = try await imports[0].value, second = try await imports[1].value
    XCTAssertNotEqual(first.wasDuplicate, second.wasDuplicate)
    XCTAssertEqual(first.item, second.item)
    XCTAssertEqual(store.items, [first.item])
    let files = try FileManager.default.contentsOfDirectory(atPath: store.root.path)
    XCTAssertEqual(files.filter { $0.hasSuffix(".mov") }, [try XCTUnwrap(first.item.filename)])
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
