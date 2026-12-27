import AppKit
import Foundation
import IslandCore
import XCTest

@testable import WorkbenchKit

@MainActor final class OnlineImageTests: XCTestCase {
  private let page = URL(string: "https://example.org/gallery/1")!
  private let image = URL(string: "https://cdn.example.org/original.png")!

  private func fixture(in dir: URL, mismatch: Bool = false) throws -> (WorkbenchModel, URL, Data) {
    let file = dir.appendingPathComponent("original.png")
    try TestRaster.writePNG(to: file, width: 1800, height: 1200)
    let bytes = try Data(contentsOf: file)
    let root = dir.appendingPathComponent("library")
    let pipeline = OnlineImagePipeline(root: root) { _, _ in mismatch ? Data("changed".utf8) : bytes }
    return (WorkbenchModel(root: root, onlinePipeline: pipeline), file, bytes)
  }

  private func metadata(_ model: WorkbenchModel) -> PinnedImageDescriptionStore {
    PinnedImageDescriptionStore(root: model.root, writeAccess: { true })
  }

  private func collect(_ model: WorkbenchModel, _ file: URL) throws -> ShelfItem {
    try model.setStorageMode(.online)
    let result = try XCTUnwrap(model.saveImportedFile(file, origin: .web, sourceURL: page, originalImageURL: image))
    let id = result.item.id
    try model.applyImageContentTitles([id: "紫色背景"])
    try metadata(model).mergeImported(tags: ["紫色"], description: "纯色背景", for: id)
    return try XCTUnwrap(model.store?.item(withID: id))
  }

  func testOnlyStableAddressesAndSavingsQualify() {
    for link in ["blob:https://example.org/uuid", "file:///tmp/picture.png", "http://example.org/image.jpg",
      "https://127.0.0.1/a.png", "https://localhost/file", "https://name:secret@example.org/1.png",
      "https://cdn.example.org/a.png?signature=token", "https://example.org:4444/image",
      "https://example.org/pic#secret", "https://nas.local/item", "https://[::1]/img"] {
      XCTAssertNil(OnlineImage.reusableURL(URL(string: link)!), link)
    }
    XCTAssertEqual(OnlineImage.reusableURL(image), image)
    let record = OnlineImage(data: Data(count: 550_000), width: 1200, height: 800, fileExtension: "jpg")
    XCTAssertTrue(ImageStorageMode.smart.accepts(record, thumbnailBytes: 20_000))
    XCTAssertFalse(ImageStorageMode.smart.accepts(record, thumbnailBytes: 290_000))
    XCTAssertTrue(ImageStorageMode.online.accepts(record, thumbnailBytes: 290_000))
    XCTAssertFalse(ImageStorageMode.online.accepts(record, thumbnailBytes: 550_000))
    XCTAssertFalse(ImageStorageMode.local.accepts(record, thumbnailBytes: 123))
  }

  func testPrivateResponsesAndSignedLinksStayLocal() throws {
    func accepts(_ fields: [String: String]) throws -> Bool {
      let response = try XCTUnwrap(HTTPURLResponse(url: image, statusCode: 200,
        httpVersion: nil, headerFields: fields))
      return OnlineImagePipeline.isPublicResponse(response, expectedURL: image)
    }
    XCTAssertTrue(try accepts(["Content-Type": "image/png", "Cache-Control": "public"]))
    XCTAssertFalse(try accepts(["Content-Type": "image/png", "Cache-Control": "Private, max-age=60"]))
    XCTAssertFalse(try accepts(["Content-Type": "image/png", "Vary": "Accept-Encoding, Cookie"]))
    XCTAssertFalse(try accepts(["Content-Type": "text/html"]))
    let dir = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    let (model, file, _) = try fixture(in: dir)
    try model.setStorageMode(.online)
    let signed = try XCTUnwrap(URL(string: "https://example.org/a.png?token=secret"))
    let item = try XCTUnwrap(model.saveImportedFile(file, origin: .web,
      sourceURL: signed, originalImageURL: signed)?.item)
    XCTAssertNil(item.originalImageURL)
    XCTAssertNil(item.sourceURL)
    XCTAssertTrue(model.onlineCandidates.isEmpty)
  }

  func testPreviewCacheEvictsOnlyOwnedFilesAndCanBeDisabled() async throws {
    let dir = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    let (model, file, _) = try fixture(in: dir)
    let item = try collect(model, file)
    model.finishOnlineImport(item.id, metadata: metadata(model))
    await model.onlineQueue?.value
    let online = try XCTUnwrap(model.items.first)
    let folder = model.root.appendingPathComponent(OnlineImagePipeline.cacheFolder)
    try LocalStateIO.ensureDirectory(folder, create: true)
    let obsolete = folder.appendingPathComponent(String(repeating: "0", count: 64) + ".preview")
    let foreign = folder.appendingPathComponent("keep.jpg")
    for url in [obsolete, foreign] {
      try Data([1, 2, 3]).write(to: url)
      try FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: url.path)
    }
    _ = try await model.onlineImages.preview(online)
    XCTAssertFalse(FileManager.default.fileExists(atPath: obsolete.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: foreign.path))
    let zero = OnlineImagePipeline(root: model.root, budget: 0) { _, _ in throw URLError(.notConnectedToInternet) }
    do {
      _ = try await zero.preview(online)
      XCTFail("No cache should survive a zero budget")
    } catch OnlineImageFailure.unavailable {}
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["keep.jpg"])
    XCTAssertNotNil(model.displayURL(for: online))
  }

  func testFilingAndUndoNeverReimportOrFetchAnOnlineOriginal() async throws {
    let dir = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    let (model, file, _) = try fixture(in: dir)
    let old = try collect(model, file)
    model.finishOnlineImport(old.id, metadata: metadata(model))
    await model.onlineQueue?.value
    let offline = OnlineImagePipeline(root: model.root, budget: 0) { _, _ in
      XCTFail("Filing should only change the assignment")
      throw URLError(.notConnectedToInternet)
    }
    let reopened = WorkbenchModel(root: model.root, onlinePipeline: offline)
    let online = try XCTUnwrap(reopened.items.first)
    XCTAssertNotNil(online.onlineImage)
    let folders = InspirationFolders(model: reopened)
    let target = try folders.save(name: "色彩", description: "紫色")
    let provider = folders.dragProvider(for: online, file: try XCTUnwrap(reopened.displayURL(for: online)))
    XCTAssertFalse(WorkbenchDropReceiver.accept([provider], model: reopened))
    XCTAssertTrue(folders.accept([provider], into: target))
    for _ in 0..<120 where folders.lastMove == nil { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertEqual(folders.folderID(for: online.id), target.id)
    try folders.undo(XCTUnwrap(folders.lastMove))
    XCTAssertNil(reopened.url(for: online))
    XCTAssertEqual(reopened.items, [online])
    XCTAssertEqual(reopened.pendingImports, 0)
  }

  func testLibraryDragRestoresTheSameOnlineRecordOnlyWhenDroppedOnPins() async throws {
    let dir = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    let (model, file, bytes) = try fixture(in: dir)
    let old = try collect(model, file)
    model.finishOnlineImport(old.id, metadata: metadata(model))
    await model.onlineQueue?.value
    let online = try XCTUnwrap(model.items.first)
    XCTAssertNotNil(online.onlineImage)
    let folders = InspirationFolders(model: model)
    let folder = try folders.save(name: "配色", description: "")
    try folders.move([online.id], into: folder)
    let provider = folders.dragProvider(for: online, file: try XCTUnwrap(model.displayURL(for: online)))
    XCTAssertTrue(folders.canPinDrag)
    XCTAssertTrue(model.downloadingOriginals.isEmpty)
    XCTAssertNil(model.url(for: online))
    XCTAssertTrue(WorkbenchDropReceiver.accept([provider], model: model, pinImages: true))
    for _ in 0..<200 where !model.isPinned(online.id) { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertNil(model.error)
    XCTAssertEqual(model.pinnedImages.map(\.id), [online.id])
    XCTAssertEqual(model.items.map(\.id), [online.id])
    XCTAssertNil(model.items.first?.onlineImage)
    XCTAssertEqual(model.items.first?.title, online.title)
    XCTAssertEqual(model.items.first?.originalImageURL, image)
    XCTAssertEqual(folders.folderID(for: online.id), folder.id)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(model.pinnedFile(online.id))), bytes)
    XCTAssertEqual(model.pendingImports, 0)
  }

  func testReviewUsesOnlineMetadataWithoutRestoringOrQueueingTheOriginal() async throws {
    let dir = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    let (model, file, _) = try fixture(in: dir)
    let old = try collect(model, file)
    model.finishOnlineImport(old.id, metadata: metadata(model))
    await model.onlineQueue?.value
    let online = try XCTUnwrap(model.items.first)
    XCTAssertNotNil(online.onlineImage)
    let input = FolderReviewRequest(folder: .init(id: UUID(), name: "色调", description: "紫色"),
      items: model.items, assignments: [:], tags: [:], descriptions: [:],
      revision: model.assetRevision, canDescribe: true)
    let result = await input.resolve(in: model)
    XCTAssertEqual(result?.unfiled, [online.id])
    XCTAssertEqual(result?.missing, [])
    XCTAssertNil(model.url(for: online))
    XCTAssertEqual(model.items, [online])
  }

  func testOnlineSectionSearchCountsAndStorageStayLocalUntilRequested() async throws {
    let dir = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    let (model, file, bytes) = try fixture(in: dir)
    let imported = try collect(model, file)
    model.finishOnlineImport(imported.id, metadata: metadata(model))
    await model.onlineQueue?.value
    let online = try XCTUnwrap(model.items.first)
    let preview = try XCTUnwrap(model.displayURL(for: online))
    let size = Int64(try Data(contentsOf: preview).count)
    let note = "紫色的笔记"
    XCTAssertTrue(model.addText(note))
    let local = dir.appendingPathComponent("紫色本地图.png")
    try TestRaster.writePNG(to: local, width: 65, height: 120)
    XCTAssertTrue(model.importFile(local))
    let saved = model.items
    for mode in ImageStorageMode.allCases {
      try model.setStorageMode(mode)
      XCTAssertEqual(model.items, saved)
    }
    let cache = LibraryGalleryListing.Cache()
    func listing(_ term: String) -> LibraryGalleryListing {
      cache.listing(for: .init(items: model.items, pinnedIDs: [], assignments: [:],
        presentation: .window(.online, .newest), search: term,
        tags: [online.id: ["紫色"]], descriptions: [online.id: "柔和渐变"], revision: model.assetRevision))
    }
    XCTAssertEqual(listing("").visibleIDs, [online.id])
    XCTAssertEqual(listing("紫色").visibleIDs, [online.id])
    XCTAssertEqual(listing("渐变").visibleIDs, [online.id])
    XCTAssertEqual(listing("蓝色").visibleIDs, [])
    XCTAssertEqual(listing("蓝色").onlineCount, 1)
    XCTAssertEqual(listing("").counts[.images], 2)
    XCTAssertEqual(listing("").counts[.notes], 1)
    let summary = try LibraryArchive.currentSummary(model.root, emptyStore: false)
    XCTAssertEqual(summary.itemCount, 3)
    XCTAssertEqual(summary.online.count, 1)
    XCTAssertEqual(summary.online.originalBytes, Int64(bytes.count))
    XCTAssertEqual(summary.online.thumbnailBytes, size)
    XCTAssertEqual(summary.assetBytes, size + Int64(note.utf8.count) + Int64(try Data(contentsOf: local).count))
    XCTAssertEqual(summary.previewCacheBytes, 0)
    XCTAssertNil(model.url(for: online))
    XCTAssertEqual(model.items, saved)
    let backup = try LibraryArchive.create(from: model.root, at: dir.appendingPathComponent("copy"))
    XCTAssertEqual(backup.online, summary.online)
    XCTAssertNil(backup.previewCacheBytes)
    model.withLocalOriginal(online)
    await model.onlineJobs[online.id]?.value
    XCTAssertEqual(listing("").visibleIDs, [])
    XCTAssertEqual(listing("").onlineCount, 0)
    let updated = try LibraryArchive.currentSummary(model.root, emptyStore: false)
    XCTAssertEqual(updated.online.count, 0)
    XCTAssertEqual(updated.assetBytes, summary.assetBytes - size + Int64(bytes.count))
  }

  func testOpenManagementFollowsOnlineChangesAndStopsRefreshingWhenDismissed() async throws {
    let dir = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    let (model, file, bytes) = try fixture(in: dir)
    let imported = try collect(model, file)
    let prompts = ImagePromptCoordinator(model: model, root: dir.appendingPathComponent("testModels"),
      writeAccess: { true })
    defer { prompts.shutdown() }
    let manager = LibraryManagement(model: model, prompts: prompts, folders: InspirationFolders(model: model),
      requestSwitch: { _ in XCTFail("Unexpected library switch") })
    manager.showing = true
    await manager.refresh()
    XCTAssertEqual(manager.summary?.assetBytes, Int64(bytes.count))
    model.finishOnlineImport(imported.id, metadata: metadata(model))
    await model.onlineQueue?.value
    let online = try XCTUnwrap(model.items.first)
    let preview = try XCTUnwrap(model.displayURL(for: online))
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while manager.summary?.online.count != 1 && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(manager.summary?.online.count, 1)
    XCTAssertEqual(manager.summary?.assetBytes, Int64(try Data(contentsOf: preview).count))
    model.withLocalOriginal(online)
    XCTAssertEqual(manager.unavailableReason, "正在取回在线原图")
    await model.onlineJobs[online.id]?.value
    XCTAssertNil(manager.unavailableReason)
    let restored = ContinuousClock.now.advanced(by: .seconds(3))
    while manager.summary?.online.count != 0 && ContinuousClock.now < restored {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(manager.summary?.online.count, 0)
    XCTAssertEqual(manager.summary?.assetBytes, Int64(bytes.count))
    XCTAssertTrue(model.addText("关闭前"))
    manager.showing = false
    XCTAssertTrue(model.addText("关闭后"))
    try await Task.sleep(for: .milliseconds(370))
    XCTAssertEqual(manager.summary?.itemCount, 1)
    manager.showing = true
    await manager.refresh()
    XCTAssertEqual(manager.summary?.itemCount, 3)
    manager.showing = false
  }

  func testStorageOnlyCountsOwnedPreviewFilesAndIgnoresUnsafeCache() throws {
    let dir = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    let (model, file, _) = try fixture(in: dir)
    XCTAssertTrue(model.importFile(file))
    let cache = model.root.appendingPathComponent(OnlineImagePipeline.cacheFolder)
    try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: false)
    let key = String(repeating: "a1", count: 32)
    for name in [key + ".preview", key + ".jpg", "someone.preview", ".DS_Store"] {
      try Data(count: 355).write(to: cache.appendingPathComponent(name))
    }
    let summary = try LibraryArchive.currentSummary(model.root, emptyStore: false)
    XCTAssertEqual(summary.previewCacheBytes, 355)
    XCTAssertEqual(summary.online.count, 0)
    let elsewhere = dir.appendingPathComponent("elsewhere")
    try FileManager.default.moveItem(at: cache, to: elsewhere)
    try FileManager.default.createSymbolicLink(at: cache, withDestinationURL: elsewhere)
    let unavailable = try LibraryArchive.currentSummary(model.root, emptyStore: false)
    XCTAssertNil(unavailable.previewCacheBytes)
    XCTAssertEqual(unavailable.assetBytes, summary.assetBytes)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path).count, 4)
  }

  func testNewCaptureBecomesSearchableAndReloadsWithoutOriginal() async throws {
    let dir = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    let (model, file, bytes) = try fixture(in: dir)
    XCTAssertEqual(model.imageStorageMode, .local)
    let old = try collect(model, file)
    let original = try XCTUnwrap(model.url(for: old))
    model.finishOnlineImport(old.id, metadata: metadata(model))
    await model.onlineQueue?.value
    let online = try XCTUnwrap(model.items.first)
    XCTAssertTrue(try XCTUnwrap(online.onlineImage).matches(bytes))
    XCTAssertEqual(online.originalImageURL, image)
    XCTAssertEqual(online.sourceURL, page)
    XCTAssertEqual(online.title, old.title)
    XCTAssertEqual(online.created, old.created)
    XCTAssertNil(model.url(for: online))
    XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
    XCTAssertEqual(try Data(contentsOf: file), bytes)
    let thumbnail = try XCTUnwrap(model.displayURL(for: online))
    XCTAssertEqual(ThumbnailLoader.metadata(thumbnail)?.pixelWidth, 400)
    XCTAssertLessThan(try Data(contentsOf: thumbnail).count, bytes.count)
    XCTAssertThrowsError(try model.store?.exportCopy(online, to: dir.appendingPathComponent("wrong.png")))
    let reopened = WorkbenchModel(root: model.root)
    XCTAssertEqual(reopened.imageStorageMode, .online)
    XCTAssertEqual(reopened.items, [online])
    let search = PinnedImageDescriptionStore(root: model.root, writeAccess: { false })
    XCTAssertEqual(search.tagsByImage[online.id], ["紫色"])
    XCTAssertEqual(search.descriptionsByImage[online.id], "纯色背景")
    let repeated = try XCTUnwrap(model.saveImportedFile(file, origin: .web,
      sourceURL: page, originalImageURL: image))
    XCTAssertTrue(repeated.wasDuplicate)
    XCTAssertEqual(repeated.item.id, online.id)
    XCTAssertEqual(model.items.count, 1)
    let hd = try await model.onlineImages.preview(online)
    XCTAssertEqual(hd.width, 1280)
    let offline = OnlineImagePipeline(root: model.root) { _, _ in throw URLError(.notConnectedToInternet) }
    let cached = try await offline.preview(online)
    XCTAssertEqual(cached.width, 1280)
    let shelf = try XCTUnwrap(model.store)
    try shelf.remove(online)
    XCTAssertEqual(try shelf.restoreDeleted(online.id), online)
    model.withLocalOriginal(online)
    await model.onlineJobs[online.id]?.value
    let local = try XCTUnwrap(model.items.first)
    XCTAssertNil(local.onlineImage)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(model.url(for: local))), bytes)
    XCTAssertEqual(local.id, old.id)
  }

  func testCopyDownloadsOriginalWithoutRestoringOrOverwritingNewerClipboard() async throws {
    let dir = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    let (model, file, _) = try fixture(in: dir)
    let item = try collect(model, file)
    model.finishOnlineImport(item.id, metadata: metadata(model))
    await model.onlineQueue?.value
    let online = try XCTUnwrap(model.items.first)
    XCTAssertNotNil(online.onlineImage)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    model.copyImage(online, to: board)
    ClipboardWriter.write("新内容", to: board)
    await model.onlineJobs[item.id]?.value
    XCTAssertEqual(board.string(forType: .string), "新内容")
    model.copyImage(online, to: board)
    await model.onlineJobs[item.id]?.value
    let data = try XCTUnwrap(board.data(forType: .png))
    XCTAssertEqual(NSBitmapImageRep(data: data)?.pixelsWide, 1800)
    XCTAssertEqual(model.items, [online])
    XCTAssertNil(model.url(for: online))
    model.remove(online)
    let deleted = try XCTUnwrap(model.deletedItems.first)
    board.clearContents()
    model.copyImage(deleted.item, to: board, deleted: deleted)
    await model.onlineJobs[item.id]?.value
    XCTAssertEqual(board.data(forType: .png), data)
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertEqual(model.deletedItems, [deleted])
  }

  func testExistingDuplicatePinnedAndChangedSourcesStayLocal() async throws {
    let dir = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    let (model, file, bytes) = try fixture(in: dir, mismatch: true)
    let saved = try XCTUnwrap(model.saveImportedFile(file, origin: .file)?.item)
    try model.setStorageMode(.online)
    let duplicate = try XCTUnwrap(model.saveImportedFile(file, origin: .web, originalImageURL: image))
    XCTAssertTrue(duplicate.wasDuplicate)
    XCTAssertNil(model.onlineCandidates[saved.id])
    try TestRaster.writePNG(to: file, variant: 4, width: 1500, height: 900)
    let new = try collect(model, file)
    model.finishOnlineImport(new.id, metadata: metadata(model))
    await model.onlineQueue?.value
    XCTAssertNil(model.items.first?.onlineImage)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(model.url(for: new))), try Data(contentsOf: file))
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(model.url(for: saved))), bytes)
    try TestRaster.writePNG(to: file, variant: 8, width: 1500, height: 900)
    let pinned = try collect(model, file)
    XCTAssertTrue(model.pin(pinned))
    XCTAssertNil(model.onlineCandidates[pinned.id])
    model.finishOnlineImport(pinned.id, metadata: metadata(model))
    XCTAssertNil(model.onlineJobs[pinned.id])
  }

  func testExportCompletesOnlyInStagingAndFailsClosedWhenOriginalChanges() async throws {
    let dir = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    let (model, file, bytes) = try fixture(in: dir)
    let old = try collect(model, file)
    model.finishOnlineImport(old.id, metadata: metadata(model))
    await model.onlineQueue?.value
    let online = try XCTUnwrap(model.items.first)
    XCTAssertNotNil(online.onlineImage)
    let package = dir.appendingPathComponent("完整图库.designerpack")
    let changed = OnlineImagePipeline(root: model.root) { _, _ in Data("different".utf8) }
    do {
      _ = try await LibraryArchive.completePackage(from: model.root, at: package, using: changed)
      XCTFail("A different picture must never replace the original")
    } catch let failure as PackageOriginalFailure {
      XCTAssertEqual(failure.id, online.id)
      XCTAssertEqual(failure.title, online.title)
      XCTAssertEqual(failure.reason, .changed)
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: package.path))
    _ = try await LibraryArchive.completePackage(from: model.root, at: package, using: model.onlineImages)
    let restored = dir.appendingPathComponent("restored")
    _ = try LibraryPackage.restore(from: package, at: restored)
    let copy = WorkbenchModel(root: restored)
    let local = try XCTUnwrap(copy.items.first)
    XCTAssertEqual(copy.imageStorageMode, .local)
    XCTAssertNil(local.onlineImage)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(copy.url(for: local))), bytes)
    XCTAssertEqual(WorkbenchModel(root: model.root).items, [online])
  }

  func testExportDoesNotFetchDeletedPicturesOrIncludeObsoletePreviews() async throws {
    let dir = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    let root = dir.appendingPathComponent("library")
    let shelf = try ShelfStore(root: root.appendingPathComponent("Shelf"), limits: .library, keepsDeletedItems: true)
    let preview = dir.appendingPathComponent("preview.png")
    try TestRaster.writePNG(to: preview, width: 40, height: 40)
    var records: [ShelfItem] = []
    var sources: [URL: Data] = [:]
    for i in 0..<3 {
      let url = try XCTUnwrap(URL(string: "https://static.example.org/asset\(i).png"))
      let file = dir.appendingPathComponent("海面 \(i).png")
      try TestRaster.writePNG(to: file, variant: i, width: 900, height: 600)
      let bytes = try Data(contentsOf: file)
      if i < 2 { sources[url] = bytes }
      let original = OnlineImage(data: bytes, width: 900, height: 600, fileExtension: "png")
      let added = try shelf.importCopy(from: file, imageOrigin: .web, sourceURL: page, originalImageURL: url)
      let saved = try shelf.keepThumbnail(added.item, preview: preview, original: original)
      records.append(saved.item)
    }
    try shelf.remove(records[2])
    let live = shelf.items
    let pipeline = OnlineImagePipeline(root: root) { [sources] url, _ in
      guard let bytes = sources[url] else { throw OnlineImageFailure.unavailable }
      return bytes
    }
    let package = dir.appendingPathComponent("图库.designerpack")
    let summary = try await LibraryArchive.completePackage(from: root, at: package, using: pipeline)
    XCTAssertEqual(summary.online.count, 0)
    XCTAssertEqual(summary.assetBytes, Int64(sources.values.reduce(0) { $0 + $1.count }))
    let restored = dir.appendingPathComponent("换机")
    _ = try LibraryPackage.restore(from: package, at: restored)
    let copy = try ShelfStore(root: restored.appendingPathComponent("Shelf"), limits: .library, keepsDeletedItems: true)
    XCTAssertEqual(copy.items.map(\.id), live.map(\.id))
    for entry in live {
      let local = try XCTUnwrap(copy.item(withID: entry.id))
      XCTAssertEqual(local.title, entry.title)
      XCTAssertEqual(local.created, entry.created)
      XCTAssertEqual(local.originalImageURL, entry.originalImageURL)
      XCTAssertEqual(local.sourceURL, page)
      XCTAssertNil(local.onlineImage)
      let bytes = try Data(contentsOf: XCTUnwrap(copy.fileURL(for: local)))
      XCTAssertEqual(bytes, sources[try XCTUnwrap(entry.originalImageURL)])
      XCTAssertFalse(FileManager.default.fileExists(atPath: copy.root.appendingPathComponent(try XCTUnwrap(entry.filename)).path))
    }
    let deleted = try XCTUnwrap(copy.deletedItems.first)
    XCTAssertEqual(deleted.item, records[2])
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(copy.fileURL(forDeleted: deleted))), try Data(contentsOf: preview))
    XCTAssertEqual(try ShelfStore(root: shelf.root).items, live)
  }

  func testPackageWithLinksRestoresLocalBytesThumbnailsAndMetadataWithoutNetwork() async throws {
    let dir = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    let (model, file, original) = try fixture(in: dir)
    let prompts = ImagePromptCoordinator(model: model, root: dir.appendingPathComponent("Models"),
      writeAccess: { true })
    defer { prompts.shutdown() }
    let manager = LibraryManagement(model: model, prompts: prompts, folders: InspirationFolders(model: model),
      requestSwitch: { _ in XCTFail("Unexpected switch") })
    let localFile = dir.appendingPathComponent("普通图片.png")
    try TestRaster.writePNG(to: localFile, variant: 2, width: 640, height: 480)
    let local = try XCTUnwrap(model.saveImportedFile(localFile, origin: .file)?.item)
    XCTAssertNil(manager.packageOriginalsChoice())
    let imported = try collect(model, file)
    model.finishOnlineImport(imported.id, metadata: metadata(model))
    await model.onlineQueue?.value
    let before = model.items
    let remote = try XCTUnwrap(before.first { $0.id == imported.id })
    let preview = try Data(contentsOf: XCTUnwrap(model.displayURL(for: remote)))
    let option = try XCTUnwrap(manager.packageOriginalsChoice())
    XCTAssertTrue(option.included)
    XCTAssertEqual(option.bytes, Int64(original.count))
    XCTAssertTrue(option.hint.contains("联网"))
    option.included = false
    XCTAssertTrue(option.hint.contains("原网站"))
    XCTAssertEqual(manager.packageOriginalsChoice()?.included, true)
    let pipeline = OnlineImagePipeline(root: model.root) { _, _ in
      XCTFail("A package with links must never fetch originals")
      throw URLError(.notConnectedToInternet)
    }
    let filePackage = dir.appendingPathComponent("保留网址.designerpack")
    let result = try await LibraryArchive.completePackage(from: model.root, at: filePackage, using: pipeline,
      includeOnlineOriginals: option.included, progress: { phase in
        if case .downloading = phase { XCTFail("Unexpected network stage") }
      })
    XCTAssertEqual(result.itemCount, 2)
    XCTAssertEqual(result.online.count, 1)
    XCTAssertEqual(result.online.thumbnailBytes, Int64(preview.count))
    XCTAssertEqual(try LibraryPackage.inspect(filePackage).online, result.online)
    let restored = dir.appendingPathComponent("restored")
    let summary = try LibraryPackage.restore(from: filePackage, at: restored)
    XCTAssertEqual(summary.online, result.online)
    let copy = WorkbenchModel(root: restored)
    XCTAssertEqual(copy.items, before)
    XCTAssertNil(copy.url(for: remote))
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(copy.displayURL(for: remote))), preview)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(copy.url(for: local))), try Data(contentsOf: localFile))
    let index = PinnedImageDescriptionStore(root: restored, writeAccess: { false })
    XCTAssertEqual(index.tagsByImage[remote.id], ["紫色"])
    XCTAssertEqual(index.descriptionsByImage[remote.id], "纯色背景")
    XCTAssertEqual(model.items, before)
    XCTAssertEqual(try Data(contentsOf: file), original)
  }

  func testPackageManagementNamesFailedAssetThenClearsItsActionForRetry() async throws {
    actor Source {
      var changed = false
      func setChanged(_ flag: Bool) { changed = flag }
      func get(_ bytes: Data) async throws -> Data {
        try await Task.sleep(for: .milliseconds(120))
        return changed ? Data("changed".utf8) : bytes
      }
    }
    let dir = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    let (_, file, data) = try fixture(in: dir)
    let root = dir.appendingPathComponent("另一套测试资料库")
    let source = Source()
    let pipeline = OnlineImagePipeline(root: root) { _, _ in try await source.get(data) }
    let model = WorkbenchModel(root: root, onlinePipeline: pipeline)
    let first = try collect(model, file)
    model.finishOnlineImport(first.id, metadata: metadata(model))
    await model.onlineQueue?.value
    let record = try XCTUnwrap(model.items.first)
    let prompts = ImagePromptCoordinator(model: model, root: dir.appendingPathComponent("Models"),
      writeAccess: { true })
    defer { prompts.shutdown() }
    let manager = LibraryManagement(model: model, prompts: prompts, folders: InspirationFolders(model: model),
      requestSwitch: { _ in XCTFail("Unexpected switch") })
    XCTAssertTrue(manager.packageDescription.contains("1 张在线原图"))
    let destination = dir.appendingPathComponent("换机.designerpack")
    for changed in [true, false] {
      await source.setChanged(changed)
      manager.exportPackage(to: destination)
      XCTAssertTrue(manager.busy)
      XCTAssertTrue(manager.showing)
      XCTAssertNil(manager.failedOriginalID)
      var displayed = false
      let until = ContinuousClock.now.advanced(by: .seconds(4))
      while manager.busy && ContinuousClock.now < until {
        if case .downloading(1, 1, let title) = manager.packageProgress { displayed = title == record.title }
        try await Task.sleep(for: .milliseconds(5))
      }
      XCTAssertFalse(manager.busy)
      XCTAssertTrue(displayed)
      XCTAssertNil(manager.packageProgress)
      XCTAssertTrue(model.mayWrite)
      XCTAssertEqual(model.items, [record])
      if changed {
        XCTAssertEqual(manager.failedOriginalID, record.id)
        XCTAssertTrue(manager.error?.contains(record.title) == true)
        XCTAssertTrue(manager.error?.contains("包含在线原图") == true)
        XCTAssertFalse(manager.error?.contains(image.absoluteString) == true)
        XCTAssertNil(manager.exportedPackage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        let choice = try XCTUnwrap(manager.packageOriginalsChoice())
        XCTAssertTrue(choice.included)
        choice.included = false
        let withLinks = dir.appendingPathComponent("保留链接.designerpack")
        manager.exportPackage(to: withLinks, includeOnlineOriginals: choice.included)
        let timeout = ContinuousClock.now.advanced(by: .seconds(4))
        while manager.busy && ContinuousClock.now < timeout {
          try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(manager.busy)
        XCTAssertNil(manager.failedOriginalID)
        XCTAssertNil(manager.error)
        XCTAssertTrue(manager.notice?.contains("仍需联网") == true)
        XCTAssertEqual(manager.exportedPackage, withLinks)
        XCTAssertEqual(try LibraryPackage.inspect(withLinks).online.count, 1)
        XCTAssertEqual(manager.packageOriginalsChoice()?.included, true)
        XCTAssertEqual(model.items, [record])
      } else {
        XCTAssertNil(manager.failedOriginalID)
        XCTAssertNil(manager.error)
        XCTAssertEqual(manager.exportedPackage, destination)
        XCTAssertEqual(try LibraryPackage.inspect(destination).online.count, 0)
      }
    }
    manager.showing = false
    XCTAssertNil(manager.exportedPackage)
    XCTAssertNil(manager.failedOriginalID)
  }

  func testCancellationAndConcurrentEditsDiscardPartialPackage() async throws {
    let dir = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    let (model, file, bytes) = try fixture(in: dir)
    let item = try collect(model, file)
    model.finishOnlineImport(item.id, metadata: metadata(model))
    await model.onlineQueue?.value
    let records = model.items
    let root = model.root
    let package = dir.appendingPathComponent("未完成.designerpack")
    for cancel in [true, false] {
      let pipeline = OnlineImagePipeline(root: root) { _, _ in
        if cancel { withUnsafeCurrentTask { $0?.cancel() } }
        else { try Data("同时保存的内容".utf8).write(to: root.appendingPathComponent("新记录.txt")) }
        return bytes
      }
      let operation = Task { try await LibraryArchive.completePackage(from: root, at: package, using: pipeline) }
      do {
        _ = try await operation.value
        XCTFail("A partial export must not be published")
      } catch is CancellationError { XCTAssertTrue(cancel) }
      catch LibraryManagementError.changed { XCTAssertFalse(cancel) }
      XCTAssertFalse(FileManager.default.fileExists(atPath: package.path))
      XCTAssertEqual(model.items, records)
      let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path)
      XCTAssertFalse(leftovers.contains { $0.hasPrefix(".designer-package-") })
    }
  }

  func testCancelledOrUnlabelledJobsKeepOriginal() async throws {
    let dir = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    let (model, file, bytes) = try fixture(in: dir)
    try model.setStorageMode(.online)
    let pending = try XCTUnwrap(model.saveImportedFile(file, origin: .web, originalImageURL: image)?.item)
    model.finishOnlineImport(pending.id, metadata: metadata(model))
    XCTAssertNil(model.onlineQueue)
    try model.applyImageContentTitles([pending.id: "测试图片"])
    model.finishOnlineImport(pending.id, metadata: metadata(model))
    XCTAssertNil(model.onlineQueue)
    try metadata(model).mergeImported(tags: ["背景"], description: "测试背景", for: pending.id)
    model.finishOnlineImport(pending.id, metadata: metadata(model))
    let task = model.onlineQueue
    XCTAssertNotNil(task)
    model.stopOnlineJobs()
    await task?.value
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(model.url(for: pending))), bytes)
    let reopened = WorkbenchModel(root: model.root)
    XCTAssertTrue(reopened.onlineCandidates.isEmpty)
    XCTAssertEqual(reopened.items.first?.originalImageURL, image)
  }
}
