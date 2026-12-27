import Foundation
import XCTest

@testable import IslandCore

final class ShelfTrashTests: XCTestCase {
  private func temporary() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  func testLiveDeletionListingTracksCommittedChangesAndPreparedSnapshots() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try ShelfStore(root: root, keepsDeletedItems: true)
    XCTAssertTrue(store.deletionListing.isEmpty)
    try store.add(text: "原先的文本")
    let first = try XCTUnwrap(store.items.first)
    let trash = ShelfTrashStore(root: root.appendingPathComponent("RecentlyDeleted"), writeAccess: { true })
    try trash.prepare(first, source: nil)
    XCTAssertTrue(store.deletionListing.isEmpty)
    try store.add(text: "另一则记录")
    let second = try XCTUnwrap(store.items.first)
    try store.remove(second)
    try store.remove(first)
    XCTAssertEqual(store.deletionListing, store.deletedItems)
    XCTAssertEqual(store.deletionListing.map(\.id), [second.id, first.id])
    try store.restoreDeleted(first.id)
    XCTAssertEqual(store.deletionListing.map(\.id), [second.id])
    try store.remove(first)
    XCTAssertEqual(store.deletionListing.map(\.id), [first.id, second.id])
    try store.add(text: "一并移除")
    try store.clear()
    XCTAssertEqual(store.deletionListing, store.deletedItems)
    XCTAssertEqual(store.deletionListing.count, 3)
  }

  func testRestoreRejectsARecordChangedSinceItWasShown() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try ShelfStore(root: root, keepsDeletedItems: true)
    try store.add(text: "原内容")
    let item = try XCTUnwrap(store.items.first)
    try store.remove(item)
    let before = try XCTUnwrap(store.deletionListing.first)
    let changed = ShelfItem(id: item.id, title: "内容已改变", text: "重新核对")
    let trash = ShelfTrashStore(root: root.appendingPathComponent("RecentlyDeleted"), writeAccess: { true })
    try trash.prepare(changed, source: nil)
    XCTAssertEqual(store.deletionListing, [before])
    XCTAssertEqual(store.deletedItems.first?.item, changed)
    XCTAssertThrowsError(try store.restoreDeleted(item.id)) {
      guard case ShelfError.staleItem = $0 else { return XCTFail("Incorrect error \($0)") }
    }
    XCTAssertTrue(store.items.isEmpty)
    XCTAssertEqual(store.deletionListing.first?.item, changed)
    XCTAssertEqual(try store.restoreDeleted(item.id), changed)
    XCTAssertTrue(store.deletionListing.isEmpty)
  }

  func testDeletedSizeUsesVerifiedFilesAndCurrentListingWithoutChangingIt() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try ShelfStore(root: root.appendingPathComponent("Shelf"), keepsDeletedItems: true)
    let source = root.appendingPathComponent("sample.png")
    try Data(repeating: 7, count: 890).write(to: source)
    let image = try store.importCopy(from: source).item
    let note = "第一段测试"
    try store.add(text: note)
    try store.clear()
    let entries = store.deletionListing
    let before = try await ShelfStore.deletedBytes(for: entries, in: store.root)
    XCTAssertEqual(before, 890 + note.utf8.count)
    XCTAssertEqual(before, store.deletedBytes)
    try store.restoreDeleted(image.id)
    let after = try await ShelfStore.deletedBytes(for: entries, in: store.root)
    XCTAssertEqual(after, note.utf8.count)
    XCTAssertEqual(after, store.deletedBytes)
    XCTAssertEqual(store.deletionListing.count, 1)
  }

  func testDeletedFileAndMetadataRestoreAfterRestartWithTheSameIdentity() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("reference.png")
    let bytes = Data("original reference bytes".utf8)
    try bytes.write(to: source)
    let store = try ShelfStore(root: root.appendingPathComponent("Shelf"), keepsDeletedItems: true)
    let url = try XCTUnwrap(URL(string: "https://example.invalid/reference"))
    let item = try store.importCopy(from: source, autoDescribeImage: true, imageOrigin: .web, sourceURL: url).item
    let owned = try XCTUnwrap(store.fileURL(for: item))
    try store.remove(item, wasPinned: true)
    XCTAssertTrue(store.items.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: owned.path))
    XCTAssertEqual(try Data(contentsOf: source), bytes)

    let restarted = try ShelfStore(root: store.root, keepsDeletedItems: true)
    let deleted = try XCTUnwrap(restarted.deletedItems.first)
    XCTAssertEqual(deleted.item, item)
    XCTAssertTrue(deleted.wasPinned)
    XCTAssertEqual(restarted.deletedBytes, bytes.count)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(restarted.fileURL(forDeleted: deleted))), bytes)
    let restored = try restarted.restoreDeleted(item.id)
    XCTAssertEqual(restored, item)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(restarted.fileURL(for: restored))), bytes)
    XCTAssertTrue(restarted.deletedItems.isEmpty)
    XCTAssertEqual(try restarted.restoreDeleted(item.id), item, "Restoration can safely be retried")
    XCTAssertEqual(try ShelfStore(root: store.root, keepsDeletedItems: true).items, [item])
  }

  func testPendingSnapshotStaysHiddenAndInterruptedRemovalCanBeRestored() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("sample.mp4")
    let bytes = Data("video fixture".utf8)
    try bytes.write(to: source)
    let store = try ShelfStore(root: root.appendingPathComponent("Shelf"), keepsDeletedItems: true)
    let item = try store.importCopy(from: source, autoDescribeVideo: true).item
    let owned = try XCTUnwrap(store.fileURL(for: item))
    let trash = ShelfTrashStore(root: store.root.appendingPathComponent("RecentlyDeleted"), writeAccess: { true })
    try trash.prepare(item, source: owned)
    XCTAssertTrue(try ShelfStore(root: store.root, keepsDeletedItems: true).deletedItems.isEmpty)

    // A process can exit after committing the manifest and before removing the old copy.
    try LocalStateIO.writeAtomic(Data("[]".utf8), to: store.root.appendingPathComponent("shelf.json"), maxBytes: 32_000_000)
    let restarted = try ShelfStore(root: store.root, keepsDeletedItems: true)
    XCTAssertEqual(restarted.deletedItems.map(\.item), [item])
    XCTAssertEqual(try restarted.restoreDeleted(item.id), item)
    XCTAssertEqual(try Data(contentsOf: owned), bytes)
    XCTAssertTrue(restarted.deletedItems.isEmpty)
  }

  func testFailedRestorePreservesTheDeletedCopyAndUnrelatedFile() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("file.png")
    let bytes = Data("saved asset".utf8)
    try bytes.write(to: source)
    let store = try ShelfStore(root: root.appendingPathComponent("Shelf"), keepsDeletedItems: true)
    let item = try store.importCopy(from: source).item
    let owned = try XCTUnwrap(store.fileURL(for: item))
    try store.remove(item)
    let unrelated = Data("do not overwrite".utf8)
    try unrelated.write(to: owned)
    XCTAssertThrowsError(try store.restoreDeleted(item.id))
    XCTAssertEqual(try Data(contentsOf: owned), unrelated)
    XCTAssertTrue(store.items.isEmpty)
    XCTAssertEqual(store.deletedItems.map(\.item), [item])
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.fileURL(forDeleted: store.deletedItems[0]))), bytes)

    try FileManager.default.removeItem(at: owned)
    var writable = true
    let failing = try ShelfStore(root: store.root, limits: ShelfLimits(), keepsDeletedItems: true,
      copyIntoShelf: { source, target in
        try FileManager.default.copyItem(at: source, to: target)
        writable = false
      }, writeAccess: { writable })
    XCTAssertThrowsError(try failing.restoreDeleted(item.id))
    XCTAssertFalse(FileManager.default.fileExists(atPath: owned.path))
    XCTAssertTrue(failing.items.isEmpty)
    XCTAssertEqual(failing.deletedItems.map(\.item), [item])
    XCTAssertEqual(try store.restoreDeleted(item.id), item)
  }

  func testClearKeepsNotesAndFilesAndRestorationRespectsCapacity() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try ShelfStore(root: root.appendingPathComponent("Shelf"), keepsDeletedItems: true)
    try store.add(text: "first note")
    try store.add(text: "second note")
    let previous = store.items
    try store.clear()
    XCTAssertTrue(store.items.isEmpty)
    XCTAssertEqual(Set(store.deletedItems.map(\.item.id)), Set(previous.map(\.id)))
    let limited = try ShelfStore(root: store.root, limits: ShelfLimits(maxItems: 1), keepsDeletedItems: true)
    _ = try limited.restoreDeleted(previous[0].id)
    XCTAssertThrowsError(try limited.restoreDeleted(previous[1].id))
    XCTAssertEqual(limited.deletedItems.map(\.id), [previous[1].id])
    XCTAssertEqual(limited.deletedBytes, previous[1].text?.utf8.count)
  }

  func testMalformedTrashLeavesTheActiveLibraryReadableAndUnexpectedFilesIntact() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try ShelfStore(root: root.appendingPathComponent("Shelf"), keepsDeletedItems: true)
    try store.add(text: "recoverable note")
    let note = try XCTUnwrap(store.items.first)
    try store.remove(note)
    let recordFolder = store.root.appendingPathComponent("RecentlyDeleted").appendingPathComponent(note.id.uuidString)
    let keep = recordFolder.appendingPathComponent("user-note.txt")
    try Data("keep".utf8).write(to: keep)
    _ = try store.restoreDeleted(note.id)
    XCTAssertEqual(try Data(contentsOf: keep), Data("keep".utf8))
    let metadata = recordFolder.appendingPathComponent("record.json")
    try Data("broken JSON".utf8).write(to: metadata)
    let reopened = try ShelfStore(root: store.root, keepsDeletedItems: true)
    XCTAssertEqual(reopened.items, [note])
    XCTAssertTrue(reopened.deletedItems.isEmpty)
    XCTAssertThrowsError(try reopened.remove(note))
    XCTAssertEqual(reopened.items, [note])
    XCTAssertEqual(try Data(contentsOf: metadata), Data("broken JSON".utf8))
  }
}
