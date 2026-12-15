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
    } catch OnlineImageFailure.changed {}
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
