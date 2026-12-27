import Foundation
import XCTest
@testable import IslandCore

@MainActor final class ShelfOnlineReplacementTests: XCTestCase {
  private let full = Data(repeating: 3, count: 65_536)
  private let small = Data(repeating: 2, count: 512)

  private func fixture() throws -> (URL, ShelfStore, ShelfItem) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let store = try ShelfStore(root: folder.appendingPathComponent("Shelf"))
    let file = folder.appendingPathComponent("素材.png")
    try full.write(to: file)
    let item = try store.importCopy(from: file, title: "紫色海面", imageOrigin: .web,
      originalImageURL: URL(string: "https://static.example.org/asset.png")).item
    return (folder, store, item)
  }

  private var thumbnail: ShelfStore.OnlinePayload {
    .thumbnail(small, suffix: "jpg", original: OnlineImage(data: full, width: 300, height: 200, fileExtension: "png"),
      validate: { _ in true })
  }

  private func assertSingle(_ expected: ShelfItem, _ bytes: Data, in store: ShelfStore) throws {
    let reopened = try ShelfStore(root: store.root, createIfMissing: false)
    XCTAssertEqual(store.items, [expected])
    XCTAssertEqual(reopened.items, [expected])
    let file = try XCTUnwrap(reopened.fileURL(for: expected))
    XCTAssertEqual(try Data(contentsOf: file), bytes)
    let files = try FileManager.default.contentsOfDirectory(atPath: store.root.path)
    XCTAssertEqual(files.filter { $0.hasSuffix(".png") || $0.hasSuffix(".jpg") }, [file.lastPathComponent])
  }

  func testTitleChangesUseTheOriginalFormatWithoutFetchingOrReplacingTheThumbnail() async throws {
    let (folder, store, item) = try fixture()
    defer { try? FileManager.default.removeItem(at: folder) }
    let online = try await store.saveOnlinePayload(thumbnail, for: item) { true }.item
    let renamed = try store.renameMedia(online, to: "海岸.v1")
    XCTAssertEqual(renamed.title, "海岸.v1.png")
    XCTAssertEqual(renamed.originalImageTitle, "紫色海面")
    XCTAssertEqual(renamed.filename, online.filename)
    XCTAssertEqual(renamed.originalImageURL, online.originalImageURL)
    XCTAssertEqual(renamed.onlineImage, online.onlineImage)
    try assertSingle(renamed, small, in: store)
    try store.applyImageContentTitles([item.id: "海平面"], replacingExisting: true)
    let generated = try XCTUnwrap(store.items.first)
    XCTAssertEqual(generated.title, "海平面.png")
    try assertSingle(generated, small, in: store)
    let restored = try await store.saveOnlinePayload(.original(full), for: generated) { true }.item
    XCTAssertEqual(restored.title, "海平面.png")
    try assertSingle(restored, full, in: store)
  }

  func testChangingMindOrCancellingAtCommitDoesNotReleaseOriginal() async throws {
    let (folder, store, item) = try fixture()
    defer { try? FileManager.default.removeItem(at: folder) }
    do {
      _ = try await store.saveOnlinePayload(thumbnail, for: item) { false }
      XCTFail("Unexpected release")
    } catch ShelfError.staleItem {}
    try assertSingle(item, full, in: store)
    let change = thumbnail
    let operation = Task { @MainActor in
      try await store.saveOnlinePayload(change, for: item) {
        withUnsafeCurrentTask { $0?.cancel() }
        return true
      }
    }
    do {
      _ = try await operation.value
      XCTFail("Unexpected commit after cancellation")
    } catch is CancellationError {}
    try assertSingle(item, full, in: store)
  }

  func testSameLengthEditDuringValidationIsKept() async throws {
    let (folder, store, item) = try fixture()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = try XCTUnwrap(store.fileURL(for: item))
    let changed = Data(repeating: 7, count: full.count)
    do {
      _ = try await store.saveOnlinePayload(thumbnail, for: item) {
        do { try changed.write(to: file) } catch { XCTFail(error.localizedDescription) }
        return true
      }
      XCTFail("Edited original was replaced")
    } catch ShelfError.staleItem {}
    try assertSingle(item, changed, in: store)
  }

  func testRestoreRequiresCorrectContentsAndRetainsIDAndTitle() async throws {
    let (folder, store, item) = try fixture()
    defer { try? FileManager.default.removeItem(at: folder) }
    let online = try await store.saveOnlinePayload(thumbnail, for: item) { true }.item
    try assertSingle(online, small, in: store)
    do {
      _ = try await store.saveOnlinePayload(.original(Data(repeating: 6, count: full.count)), for: online) { true }
      XCTFail("Changed original was accepted")
    } catch ShelfError.invalidFile {}
    try assertSingle(online, small, in: store)
    let saved = try await store.saveOnlinePayload(.original(full), for: online) { true }.item
    XCTAssertEqual(saved.id, item.id)
    XCTAssertEqual(saved.title, item.title)
    XCTAssertEqual(saved.created, item.created)
    XCTAssertEqual(saved.originalImageURL, item.originalImageURL)
    XCTAssertNil(saved.onlineImage)
    try assertSingle(saved, full, in: store)
  }

  func testRemovalWhileRestoringDoesNotResurrectTheOnlineRecord() async throws {
    let (folder, store, item) = try fixture()
    defer { try? FileManager.default.removeItem(at: folder) }
    let online = try await store.saveOnlinePayload(thumbnail, for: item) { true }.item
    do {
      _ = try await store.saveOnlinePayload(.original(full), for: online) {
        do { try store.remove(online) } catch { XCTFail(error.localizedDescription) }
        return true
      }
      XCTFail("Removed record was restored")
    } catch ShelfError.staleItem {}
    let reloaded = try ShelfStore(root: store.root, createIfMissing: false)
    XCTAssertTrue(reloaded.items.isEmpty)
    let files = try FileManager.default.contentsOfDirectory(atPath: store.root.path)
    XCTAssertFalse(files.contains { $0.hasSuffix(".png") || $0.hasSuffix(".jpg") })
  }

  func testUnrelatedArrivalDuringCommitDoesNotGetOverwritten() async throws {
    let (folder, store, item) = try fixture()
    defer { try? FileManager.default.removeItem(at: folder) }
    let result = try await store.saveOnlinePayload(thumbnail, for: item) {
      if store.items.count == 1 {
        do { try store.add(text: "新增笔记") } catch { XCTFail(error.localizedDescription) }
      }
      return true
    }
    let reloaded = try ShelfStore(root: store.root, createIfMissing: false)
    XCTAssertEqual(reloaded.items, store.items)
    XCTAssertEqual(reloaded.items.count, 2)
    XCTAssertEqual(reloaded.items.first?.text, "新增笔记")
    XCTAssertEqual(reloaded.items.last, result.item)
  }
}
