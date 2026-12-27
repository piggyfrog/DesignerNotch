import AppKit
import IslandCore
import XCTest

@testable import WorkbenchKit

final class LibraryRecoveryFlowTests: XCTestCase {
  func testRestoreRequiresCurrentHighlightAndACompletedUpToDateSearch() async throws {
    let entries = ["纸张", "布料", "金属"].map {
      ShelfDeletedItem(item: ShelfItem(title: $0, filename: $0 + ".png"), deletedAt: Date())
    }
    let second = entries[1]
    let tags = [entries[0].id: ["红色"], second.id: ["红色"]]
    let first = DeletedAssetSearch(text: "红色", entries: entries, tags: tags, descriptions: [:])
    let matches = try await first.results()
    XCTAssertEqual(first.selection(second.id, within: matches), second)
    XCTAssertNil(first.selection(entries[2].id, within: matches))
    XCTAssertNil(first.selection(second.id, within: nil))
    let other = DeletedAssetSearch(text: "布料", entries: entries, tags: tags, descriptions: [:])
    XCTAssertNil(other.selection(second.id, within: matches))
    let removed = DeletedAssetSearch(text: first.text, entries: [entries[0]], tags: tags, descriptions: [:])
    XCTAssertNil(removed.selection(second.id, within: matches))
    let cleared = DeletedAssetSearch(text: "", entries: entries, tags: tags, descriptions: [:])
    XCTAssertEqual(cleared.selection(entries[2].id, within: matches), entries[2])
  }

  @MainActor func testRecentlyDeletedSearchKeepsTheGalleryTermsAndOriginalFileNames() async throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    let book = root.appendingPathComponent("Orbit.png")
    try TestRaster.writePNG(to: book)
    let clip = root.appendingPathComponent("Tide.mov")
    try await TestVideo.write(to: clip)
    let store = try ShelfStore(root: root.appendingPathComponent("Shelf"), keepsDeletedItems: true)
    let image = try store.importCopy(from: book, imageOrigin: .file).item
    let video = try store.importCopy(from: clip).item
    try store.applyImageContentTitles([image.id: "画册装帧"], replacingExisting: true)
    try store.applyVideoContentTitle("海岸的清晨", to: video)
    try store.clear()
    let entries = store.deletionListing
    for (term, expected) in [
      ("Orbit", [image.id]), ("tide 海浪", [video.id]), ("画册", [image.id]), ("橙色，不要书籍", [video.id]),
      ("封面", [image.id]), ("MOV", [video.id]), ("不要摄影", []), ("找不到这张", []),
      ("   ", entries.map(\.id)),
    ] {
      let results = try await DeletedAssetSearch(text: term, entries: entries,
        tags: [image.id: ["书籍"], video.id: ["海浪"]],
        descriptions: [image.id: "橙色封面", video.id: "逆光下的橙色冲浪板"]).results()
      XCTAssertEqual(results.entries.map(\.id), expected, term)
    }
    XCTAssertEqual(store.deletedItems, entries)
    XCTAssertTrue(store.items.isEmpty)
  }

  func testDeletedSearchKeepsNoteContentFileTypesAndHiddenWebLinksRecoverable() async throws {
    let note = ShelfItem(title: "标题", text: "正文里的樱花")
    let file = ShelfItem(title: "预览稿", filename: "example.PDF")
    let link = ShelfItem(title: "旧收藏", text: "https://example.invalid/inspiration")
    let entries = [file, link, note].map { ShelfDeletedItem(item: $0, deletedAt: Date()) }
    for (term, id) in [("樱花", note.id), ("pdf", file.id), ("inspiration", link.id)] {
      let results = try await DeletedAssetSearch(text: term, entries: entries, tags: [:], descriptions: [:]).results()
      XCTAssertEqual(results.entries.map(\.id), [id])
    }
    XCTAssertFalse(ShelfGalleryCategory.all.matches(link, query: ""))
  }

  func testDeletedFormatSearchCanUndoMultipleExclusionsWithoutRestoringAnything() async throws {
    let cover = ShelfItem(title: "海报", filename: "image-a.PNG")
    let book = ShelfItem(title: "封面", filename: "image-b.png")
    let film = ShelfItem(title: "人像", filename: "video.mov")
    let entries = [cover, book, film].map { ShelfDeletedItem(item: $0, deletedAt: Date()) }
    func results(_ text: String) async throws -> DeletedAssetSearch.Results {
      try await DeletedAssetSearch(text: text, entries: entries, tags: [book.id: ["排版"]],
        descriptions: [cover.id: "人像特写", book.id: "印刷书籍"]).results()
    }
    let partial = try await results("PNG，不要人像和海报")
    XCTAssertEqual(partial.entries.map(\.id), [book.id])
    XCTAssertEqual(partial.excludedResults?.count, 1)
    let complete = try await results("png，排除海报和排版")
    XCTAssertTrue(complete.entries.isEmpty)
    XCTAssertEqual(complete.excludedResults?.count, 2)
    let restored = try XCTUnwrap(complete.excludedResults?.restoredQuery(for: "png，排除海报和排版"))
    let visible = try await results(restored)
    XCTAssertEqual(visible.entries.map(\.id), [cover.id, book.id])
    XCTAssertNil(visible.excludedResults)
    XCTAssertEqual(visible.search.entries, entries)
    let noSubject = try await results("不要排版和海报")
    XCTAssertTrue(noSubject.entries.isEmpty)
    XCTAssertNil(noSubject.excludedResults)
  }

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
