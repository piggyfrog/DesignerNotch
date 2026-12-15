import Combine
import Foundation
import IslandCore
import XCTest

@testable import WorkbenchKit

final class LibraryManagementTests: XCTestCase {
  @MainActor func testFilePickerBlocksCompetingIslandActionsUntilAcceptedOrCancelled() throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let session = WorkbenchSession(root: folder)
    defer { session.shutdown() }
    let manager = session.libraryManagement
    let result = folder.appendingPathComponent("fixture.designerpack")
    for choice in [result, nil] {
      XCTAssertTrue(session.canSwitchLibrary)
      let selected = manager.withFilePicker {
        XCTAssertTrue(session.isPresentingDialog)
        XCTAssertFalse(session.canSwitchLibrary)
        XCTAssertNotNil(manager.unavailableReason)
        session.selectTab(4)
        XCTAssertEqual(session.selectedTab, 1)
        XCTAssertNil(manager.withFilePicker { XCTFail("A second picker must not open"); return result })
        XCTAssertTrue(session.isPresentingDialog)
        return choice
      }
      XCTAssertEqual(selected, choice)
      XCTAssertFalse(session.isPresentingDialog)
      XCTAssertTrue(session.canSwitchLibrary)
      XCTAssertNil(manager.unavailableReason)
    }
    session.selectTab(4)
    XCTAssertEqual(session.selectedTab, 4)
  }

  @MainActor func testClosingOrCancellingSwitchClearsOnlyThePendingChoice() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let session = WorkbenchSession(root: root.appendingPathComponent("isolated"))
    defer { session.shutdown() }
    let (candidate, _) = try library(in: root)
    let manager = session.libraryManagement
    let original = manager.root
    for close in [true, false] {
      manager.showing = true
      manager.previewLibrary(candidate)
      for _ in 0..<200 where manager.busy {
        try await Task.sleep(for: .milliseconds(10))
      }
      XCTAssertFalse(manager.busy)
      XCTAssertEqual(manager.candidate?.root.standardizedFileURL.path, candidate.standardizedFileURL.path)
      manager.reportSwitchFailure("目标资料库暂时不可用")
      XCTAssertNotNil(manager.error)
      if close {
        manager.showing = false
        manager.showing = true
      } else {
        manager.cancelSwitch()
      }
      XCTAssertNil(manager.candidate)
      XCTAssertNil(manager.error)
      XCTAssertNil(manager.notice)
      XCTAssertEqual(manager.root, original)
      XCTAssertEqual(try LibraryArchive.inspect(candidate).itemCount, 1)
    }
  }

  @MainActor func testOpenManagementSheetTracksImportAndCaptureAvailability() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let session = WorkbenchSession(root: root.appendingPathComponent("isolated"))
    defer { session.shutdown() }
    let model = session.model
    let manager = session.libraryManagement
    manager.showing = true
    var updates = 0
    let observer = manager.objectWillChange.sink { updates += 1 }
    defer { observer.cancel() }
    XCTAssertNil(manager.unavailableReason)
    let generation = model.beginImports(count: 2)
    XCTAssertEqual(manager.unavailableReason, "正在导入素材")
    XCTAssertEqual(updates, 1)
    model.completeImport(generation) {}
    XCTAssertEqual(updates, 1, "An intermediate progress update does not change availability")
    model.completeImport(generation) {}
    XCTAssertEqual(updates, 2)
    XCTAssertNil(manager.unavailableReason)

    model.capturing = true
    XCTAssertEqual(manager.unavailableReason, "正在截屏")
    model.capturing = false
    model.sampling = true
    XCTAssertEqual(manager.unavailableReason, "正在取色")
    model.sampling = false
    model.presentingDialog = true
    XCTAssertNotNil(manager.unavailableReason)
    model.presentingDialog = false
    XCTAssertNil(manager.unavailableReason)
    manager.showing = false
    let before = updates
    let next = model.beginImports(count: 1)
    model.completeImport(next) {}
    XCTAssertEqual(updates, before)
  }

  @MainActor func testNewLibraryShowsZeroWithoutWritingAnIndexOrTreatingItAsABackup() async throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let root = folder.appendingPathComponent("new-library")
    let session = WorkbenchSession(root: root)
    defer { session.shutdown() }
    let manager = session.libraryManagement
    let index = root.appendingPathComponent("Shelf/shelf.json")
    await manager.refresh()
    let summary = try XCTUnwrap(manager.summary)
    XCTAssertTrue(summary.awaitingFirstItem)
    XCTAssertEqual(summary.itemCount, 0)
    XCTAssertEqual(summary.assetBytes, 0)
    XCTAssertNil(manager.summaryError)
    XCTAssertNil(manager.unavailableReason, "Import and restore must still be possible")
    XCTAssertNotNil(manager.snapshotHint)
    XCTAssertFalse(FileManager.default.fileExists(atPath: index.path))
    XCTAssertThrowsError(try LibraryArchive.inspect(root))
    XCTAssertThrowsError(try LibraryArchive.create(from: root, at: folder.appendingPathComponent("snapshot")))
    XCTAssertFalse(FileManager.default.fileExists(atPath: index.path))

    let source = folder.appendingPathComponent("test.png")
    try TestRaster.writePNG(to: source)
    XCTAssertTrue(session.model.importFile(source))
    await manager.refresh()
    XCTAssertEqual(manager.summary?.itemCount, 1)
    XCTAssertNil(manager.snapshotHint)
    let item = try XCTUnwrap(session.model.items.first)
    session.model.remove(item)
    await manager.refresh()
    XCTAssertEqual(manager.summary?.itemCount, 0)
    XCTAssertEqual(manager.summary?.awaitingFirstItem, false)
    XCTAssertNil(manager.snapshotHint)
    let backup = try LibraryArchive.create(from: root, at: folder.appendingPathComponent("backup"))
    XCTAssertEqual(backup.itemCount, 0)
    XCTAssertGreaterThan(backup.deletedBytes, 0)
  }

  @MainActor func testMissingIndexWithUnclaimedAssetsShowsAnErrorUntilRetrySucceeds() async throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let root = folder.appendingPathComponent("library")
    let session = WorkbenchSession(root: root)
    defer { session.shutdown() }
    let manager = session.libraryManagement
    await manager.refresh()
    XCTAssertNotNil(manager.summary)
    let file = root.appendingPathComponent("Shelf/orphan.png")
    try TestRaster.writePNG(to: file)
    await manager.refresh()
    XCTAssertNil(manager.summary)
    XCTAssertNotNil(manager.summaryError)
    XCTAssertNotNil(manager.snapshotHint)
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    try FileManager.default.moveItem(at: file, to: folder.appendingPathComponent("preserved.png"))
    await manager.refresh()
    XCTAssertNil(manager.summaryError)
    XCTAssertNotNil(manager.summary)
  }

  private func temporary() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    return directory
  }

  private func library(in folder: URL) throws -> (URL, ShelfItem) {
    let root = folder.appendingPathComponent("library")
    let shelf = try ShelfStore(root: root.appendingPathComponent("Shelf"), limits: .library)
    let input = folder.appendingPathComponent("image.png")
    try Data("library asset fixture".utf8).write(to: input)
    let item = try shelf.importCopy(from: input, imageOrigin: .file).item
    return (root, item)
  }

  func testVerifiedBackupAndRestorePreserveAssetsAndExcludeTransientState() throws {
    let temporary = try temporary()
    defer { try? FileManager.default.removeItem(at: temporary) }
    let (root, item) = try library(in: temporary)
    let pins = try PinnedImageStore(file: root.appendingPathComponent("pinned-images.json"))
    try pins.add(id: item.id, title: item.title)
    for directory in ["ChromeInbox", "ChromeNotchDrags", "LocalModels"] {
      let excluded = root.appendingPathComponent(directory)
      try FileManager.default.createDirectory(at: excluded, withIntermediateDirectories: false)
      try Data("not in backup".utf8).write(to: excluded.appendingPathComponent("fixture"))
    }
    try Data().write(to: root.appendingPathComponent(".writer-lock"))
    let backup = temporary.appendingPathComponent("backup.designerlibrary")
    let summary = try LibraryArchive.create(from: root, at: backup)
    XCTAssertEqual(summary.itemCount, 1)
    XCTAssertTrue(LibraryArchive.isBackup(backup))
    XCTAssertEqual(summary.modelBytes, 0)
    for omitted in ["ChromeInbox", "ChromeNotchDrags", "LocalModels", ".writer-lock"] {
      XCTAssertFalse(FileManager.default.fileExists(atPath: backup.appendingPathComponent(omitted).path))
    }
    let destination = temporary.appendingPathComponent("restored")
    let restored = try LibraryArchive.restore(from: backup, at: destination)
    XCTAssertEqual(restored.itemCount, 1)
    let reopened = try ShelfStore(root: destination.appendingPathComponent("Shelf"), limits: .library,
      createIfMissing: false, writeAccess: { false })
    XCTAssertEqual(reopened.items, [item])
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(reopened.fileURL(for: item))), Data("library asset fixture".utf8))
    XCTAssertEqual(try PinnedImageStore(file: destination.appendingPathComponent("pinned-images.json"),
      writeAccess: { false }).items, pins.items)
    XCTAssertFalse(LibraryArchive.isBackup(destination))
  }

  func testBackupRejectsNestedDestinationAndSymlinkWithoutTouchingUserFiles() throws {
    let temporary = try temporary()
    defer { try? FileManager.default.removeItem(at: temporary) }
    let (root, _) = try library(in: temporary)
    XCTAssertThrowsError(try LibraryArchive.create(from: root, at: root.appendingPathComponent("nested")))
    let external = temporary.appendingPathComponent("external.txt")
    try Data("keep".utf8).write(to: external)
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("linked.txt"),
      withDestinationURL: external)
    let destination = temporary.appendingPathComponent("failed.designerlibrary")
    XCTAssertThrowsError(try LibraryArchive.create(from: root, at: destination))
    XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    XCTAssertEqual(try Data(contentsOf: external), Data("keep".utf8))
  }

  func testRestoreRejectsChangedPayloadAndTraversalReceipt() throws {
    let temporary = try temporary()
    defer { try? FileManager.default.removeItem(at: temporary) }
    let (root, item) = try library(in: temporary)
    let backup = temporary.appendingPathComponent("backup.designerlibrary")
    _ = try LibraryArchive.create(from: root, at: backup)
    let receipt = backup.appendingPathComponent("designer-library-backup.json")
    let original = try Data(contentsOf: receipt)
    var encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
    var inventory = try XCTUnwrap(encoded["inventory"] as? [String: Any])
    var files = try XCTUnwrap(inventory["files"] as? [[String: Any]])
    files[0]["path"] = "../escape"
    inventory["files"] = files
    encoded["inventory"] = inventory
    try JSONSerialization.data(withJSONObject: encoded).write(to: receipt)
    let restored = temporary.appendingPathComponent("should-not-exist")
    XCTAssertThrowsError(try LibraryArchive.restore(from: backup, at: restored))
    XCTAssertFalse(FileManager.default.fileExists(atPath: restored.path))
    try original.write(to: receipt)
    let payload = backup.appendingPathComponent("Shelf").appendingPathComponent(try XCTUnwrap(item.filename))
    try Data("corrupted".utf8).write(to: payload)
    XCTAssertThrowsError(try LibraryArchive.restore(from: backup, at: restored))
    XCTAssertFalse(FileManager.default.fileExists(atPath: restored.path))
  }

  func testInspectRejectsMalformedFoldersBeforeSwitching() throws {
    let temporary = try temporary()
    defer { try? FileManager.default.removeItem(at: temporary) }
    let (root, _) = try library(in: temporary)
    try Data("{broken".utf8).write(to: root.appendingPathComponent("inspiration-folders.json"))
    XCTAssertThrowsError(try LibraryArchive.inspect(root))
  }
}
