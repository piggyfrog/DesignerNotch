import AppKit
import IslandCore
import XCTest

@testable import WorkbenchKit

final class LibraryRecoveryFlowTests: XCTestCase {
  @MainActor func testRecentlyDeletedSelectionStaysNextToRestoredRow() {
    let ids = (0..<8).map { _ in UUID() }
    let remaining = ids.filter { $0 != ids[5] }
    XCTAssertEqual(LibraryRecentlyDeletedView.selection(after: [], current: ids, selected: nil), ids.first)
    XCTAssertEqual(LibraryRecentlyDeletedView.selection(after: ids, current: remaining, selected: ids[5]), ids[6])
    XCTAssertEqual(LibraryRecentlyDeletedView.selection(after: ids, current: remaining, selected: ids[3]), ids[3])
    XCTAssertEqual(LibraryRecentlyDeletedView.selection(after: ids,
      current: Array(ids.dropLast()), selected: ids.last), ids[6])
    XCTAssertNil(LibraryRecentlyDeletedView.selection(after: ids, current: [], selected: ids.last))
  }

  @MainActor func testDeletedThumbnailsReadOriginalPayloadWithoutImportingOrChangingIt() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root.appendingPathComponent("library"))
    let photo = root.appendingPathComponent("photo.png")
    let movie = root.appendingPathComponent("clip.mov")
    try TestRaster.writePNG(to: photo)
    try await TestVideo.write(to: movie)
    for source in [photo, movie] {
      XCTAssertTrue(model.importFile(source))
      let item = try XCTUnwrap(model.items.first)
      model.remove(item)
      let entry = try XCTUnwrap(model.deletedItems.first { $0.id == item.id })
      let snapshot = try XCTUnwrap(model.store?.fileURL(forDeleted: entry))
      XCTAssertEqual(snapshot.pathExtension, "data")
      if source == photo {
        XCTAssertNil(ThumbnailLoader.load(snapshot))
        let thumbnail = await ThumbnailPipeline.deletedImages.load(snapshot, maxPixelSize: 96)
        XCTAssertNotNil(thumbnail)
        XCTAssertNil(ThumbnailLoader.loadDeletedImage(source, maxPixelSize: 96))
      } else {
        let poster = await VideoPosters.frame(for: snapshot, revision: 0, originalExtension: "mov")
        XCTAssertNotNil(poster?.image)
        XCTAssertEqual(try XCTUnwrap(poster?.duration), 3, accuracy: 0.05)
      }
      XCTAssertTrue(model.items.isEmpty)
      XCTAssertEqual(try Data(contentsOf: snapshot), try Data(contentsOf: source))
    }
    XCTAssertEqual(model.deletedItems.count, 2)
  }

  @MainActor func testRemovedImageRecoversItsMetadataFolderAndPinAfterReopening() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("sample.png")
    try TestRaster.writePNG(to: source)
    let model = WorkbenchModel(root: root.appendingPathComponent("library"))
    XCTAssertTrue(model.importFile(source))
    let item = try XCTUnwrap(model.items.first)
    let folders = InspirationFolders(model: model)
    let folder = try folders.save(name: "收藏", description: "图形")
    try folders.move([item.id], into: folder)
    let metadata = PinnedImageDescriptionStore(root: model.root, writeAccess: { true })
    try metadata.merge([item.id: ["图形"]], descriptions: [item.id: "蓝色图形"],
      eligibleIDs: [item.id], existingFiles: [item.id])
    model.pin(item)
    model.remove(item)
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertTrue(model.pinnedImages.isEmpty)
    XCTAssertEqual(model.deletedItems.map(\.id), [item.id])
    _ = try folders.save(name: "其他", description: "")
    let reopened = WorkbenchModel(root: model.root)
    let reopenedFolders = InspirationFolders(model: reopened)
    XCTAssertTrue(reopened.restoreDeleted(item.id))
    XCTAssertEqual(reopenedFolders.folderID(for: item.id), folder.id)
    XCTAssertEqual(reopened.pinnedImages.map(\.id), [item.id])
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(reopened.url(for: item))), try Data(contentsOf: source))
    let reopenedMetadata = PinnedImageDescriptionStore(root: model.root, writeAccess: { true })
    XCTAssertEqual(reopenedMetadata.tagsByImage[item.id], ["图形"])
    XCTAssertEqual(reopenedMetadata.descriptionsByImage[item.id], "蓝色图形")
    XCTAssertTrue(reopened.deletedItems.isEmpty)
  }

  @MainActor func testDeletedAssetDoesNotLeaveAPinWhenPinCleanupFails() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("sample.png")
    try TestRaster.writePNG(to: source)
    let model = WorkbenchModel(root: root.appendingPathComponent("library"))
    XCTAssertTrue(model.importFile(source))
    let item = try XCTUnwrap(model.items.first)
    model.pin(item)
    let pins = model.root.appendingPathComponent("pinned-images.json")
    let savedPins = model.root.appendingPathComponent("pins-backup.json")
    try FileManager.default.moveItem(at: pins, to: savedPins)
    try FileManager.default.createDirectory(at: pins, withIntermediateDirectories: false)
    model.remove(item)
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertEqual(model.deletedItems.map(\.id), [item.id])
    XCTAssertTrue(model.pinnedImages.isEmpty)
  }

  func testLibrarySupportsMoreThanThePreviousTwoHundredRecords() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try ShelfStore(root: root, limits: .library)
    for index in 0..<205 { try store.add(text: "记录 \(index)") }
    XCTAssertEqual(store.items.count, 205)
    XCTAssertEqual(try ShelfStore(root: root, limits: .library).items.count, 205)
    XCTAssertEqual(ShelfLimits.library.maxFileBytes, 2_000_000_000)
  }

  func testLibraryLocationAndLeaseSwitchCanBeReopenedByAnotherProcess() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = root.appendingPathComponent("library")
    let shelf = try ShelfStore(root: library.appendingPathComponent("Shelf"), limits: .library)
    try shelf.add(text: "existing")
    let config = root.appendingPathComponent("location.json")
    try LibraryLocation.select(library, in: config)
    XCTAssertEqual(try LibraryLocation.selected(in: config)?.standardizedFileURL, library.standardizedFileURL)
    let lease = try DirectoryLease(root: library)
    XCTAssertThrowsError(try DirectoryLease(root: library))
    lease.release()
    lease.release()
    XCTAssertFalse(lease.isValid)
    let replacement = try DirectoryLease(root: library)
    XCTAssertTrue(replacement.isValid)
  }
}
