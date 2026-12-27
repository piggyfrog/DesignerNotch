import XCTest

@testable import IslandCore

final class ShelfStoreTests: XCTestCase {
  func testMissingTitlePrefersTheSubjectToAnOpeningSceneFragment() {
    let sample = "灰色背景里，白色裙摆随舞者旋转成优雅的弧线。\n\nA white dress in motion."
    XCTAssertEqual(ImageContentTitle.fallback(description: sample, tags: ["人像", "舞蹈"]),
      "白色裙摆随舞者旋转成优雅的弧线")
    XCTAssertEqual(ImageContentTitle.videoFallback(description: "在清晨的街道上，黄色轿车驶过棕榈树。",
      tags: ["视频", "街景"]), "黄色轿车驶过棕榈树")
    XCTAssertEqual(ImageContentTitle.fallback(description: "这张照片展示了蓝天下的白色风车。", tags: nil),
      "蓝天下的白色风车")
    XCTAssertEqual(ImageContentTitle.fallback(description: "一片蓝色的海，白色的浪花扑向陆地。", tags: nil),
      "一片蓝色的海")
    XCTAssertEqual(ImageContentTitle.fallback(description: "水面上的倒影", tags: nil), "水面上的倒影")
  }

  func testMissingTitleSkipsUnusableFragmentsAndKeepsFilenameRules() {
    XCTAssertEqual(ImageContentTitle.fallback(description: "画面中，", tags: ["图片", "海报", "几何"]),
      "海报 · 几何")
    XCTAssertNil(ImageContentTitle.fallback(description: "图中。", tags: ["图片", "无"]))
    XCTAssertEqual(ImageContentTitle.videoFallback(description: "视频里，飞机/掠过：海岸.mov。",
      tags: nil), "飞机 掠过 海岸")
    XCTAssertEqual(ImageContentTitle.fallback(description: "清晨 7.5 米长的船。", tags: nil),
      "清晨 7.5 米长的船")
    XCTAssertEqual(ImageContentTitle.videoFallback(description: nil, tags: ["视频", "灰阶", "渐变"]),
      "灰阶 · 渐变")
    XCTAssertNil(ImageContentTitle.videoFallback(description: nil, tags: ["短片", "视频"]))
  }

  func fixture() throws -> (URL, URL, ShelfStore) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let original = root.appendingPathComponent("original.txt")
    try Data("temporary test material".utf8).write(to: original)
    return (root, original, try ShelfStore(root: root.appendingPathComponent("shelf")))
  }
  @MainActor func testPickedFilesPreserveConcurrentEditsAndDeduplicateByContent() async throws {
    let (root, _, store) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let image = root.appendingPathComponent("一张海报.png")
    let different = root.appendingPathComponent("另一张图.png")
    let bytes = Data(repeating: 7, count: 64_000)
    try bytes.write(to: image)
    try Data(repeating: 4, count: bytes.count).write(to: different)
    let a = Task { @MainActor in try await store.importSelectedFile(from: image, isImage: true, isVideo: false) }
    let b = Task { @MainActor in try await store.importSelectedFile(from: image, isImage: true, isVideo: false) }
    let c = Task { @MainActor in try await store.importSelectedFile(from: different, isImage: true, isVideo: false) }
    for index in 0..<6 {
      await Task.yield()
      try store.add(text: "同时编辑 \(index)")
    }
    let first = try await a.value
    let second = try await b.value
    let other = try await c.value
    XCTAssertEqual(first.item.id, second.item.id)
    XCTAssertNotEqual(first.wasDuplicate, second.wasDuplicate)
    XCTAssertNotEqual(first.item.id, other.item.id)
    XCTAssertEqual(first.item.imageOrigin, .file)
    XCTAssertEqual(first.item.imageNamePending, true)
    XCTAssertEqual(first.item.autoDescribeImage, true)
    XCTAssertEqual(try Data(contentsOf: image), bytes)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.fileURL(for: first.item))), bytes)
    let reopened = try ShelfStore(root: store.root)
    XCTAssertEqual(reopened.items, store.items)
    XCTAssertEqual(reopened.items.count, 8)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.root.path).count, 3)
  }

  @MainActor func testPickedFileRechecksWriteAccessAndCleansUpWithoutChangingTheOriginal() async throws {
    let (root, original, _) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let bytes = try Data(contentsOf: original)
    var checks = 0
    let folder = root.appendingPathComponent("selected")
    let store = try ShelfStore(root: folder, writeAccess: { checks += 1; return checks <= 4 })
    do {
      _ = try await store.importSelectedFile(from: original, isImage: false, isVideo: false)
      XCTFail("Loss of write access must prevent committing the new item")
    } catch { XCTAssertEqual((error as NSError).code, CocoaError.fileWriteNoPermission.rawValue) }
    XCTAssertTrue(store.items.isEmpty)
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    XCTAssertEqual(try Data(contentsOf: original), bytes)
  }

  @MainActor func testPickedFileChecksSpaceAndLinksAndStillReusesDuplicatesAtCapacity() async throws {
    let (root, source, _) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let size = try Data(contentsOf: source).count
    let folder = root.appendingPathComponent("selected")
    let store = try ShelfStore(root: folder, limits: .init(maxItems: 1, maxFileBytes: size, maxTotalBytes: size))
    let image = root.appendingPathComponent("图.png")
    try FileManager.default.copyItem(at: source, to: image)
    let link = root.appendingPathComponent("link.png")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: image)
    let large = root.appendingPathComponent("large.png")
    try Data(repeating: 6, count: size + 1).write(to: large)
    for url in [link, large, root] {
      do {
        _ = try await store.importSelectedFile(from: url, isImage: true, isVideo: false)
        XCTFail("Invalid selection must fail")
      } catch { XCTAssertTrue(store.items.isEmpty) }
    }
    let first = try await store.importSelectedFile(from: image, isImage: true, isVideo: false)
    let second = try await store.importSelectedFile(from: image, isImage: true, isVideo: false)
    XCTAssertEqual(first.item, second.item)
    XCTAssertTrue(second.wasDuplicate)
    do {
      _ = try await store.importSelectedFile(from: source, isImage: false, isVideo: false)
      XCTFail("Item limit must still apply")
    } catch ShelfError.tooManyItems {}
    XCTAssertEqual(store.items.count, 1)
  }

  func testCopyRestartExportMoveClearNeverTouchOriginal() throws {
    let (root, original, store) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    try store.importCopy(from: original)
    let restarted = try ShelfStore(root: store.root)
    XCTAssertEqual(restarted.items, store.items)
    let item = try XCTUnwrap(restarted.items.first)
    let export = root.appendingPathComponent("export.txt")
    try restarted.exportCopy(item, to: export)
    XCTAssertEqual(try Data(contentsOf: export), try Data(contentsOf: original))
    let moved = root.appendingPathComponent("moved.txt")
    try restarted.moveOwnedCopy(item, to: moved)
    XCTAssertTrue(restarted.items.isEmpty)
    XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))
    try restarted.importCopy(from: original)
    try restarted.add(text: "test inspiration")
    try restarted.clear()
    XCTAssertTrue(try ShelfStore(root: store.root).items.isEmpty)
    XCTAssertEqual(try Data(contentsOf: original), Data("temporary test material".utf8))
    XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))
  }
  func testFailedImportDoesNotAddPhantomItem() throws {
    let (root, _, store) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    XCTAssertThrowsError(try store.importCopy(from: root.appendingPathComponent("missing")))
    XCTAssertTrue(store.items.isEmpty)
  }

  func testImageReuseChecksTheCurrentContentsAndIgnoresOwnedLinks() throws {
    let (root, _, _) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try ShelfStore(root: root.appendingPathComponent("Images"), limits: .library)
    let source = root.appendingPathComponent("色卡.png")
    try Data("red".utf8).write(to: source)
    let first = try store.importCopy(from: source, imageOrigin: .file).item
    try Data("sky".utf8).write(to: source)
    let second = try store.importCopy(from: source, imageOrigin: .file)
    XCTAssertFalse(second.wasDuplicate)
    let owned = try XCTUnwrap(store.fileURL(for: second.item))
    try FileManager.default.removeItem(at: owned)
    try FileManager.default.createSymbolicLink(at: owned, withDestinationURL: source)
    let newCopy = try store.importCopy(from: source, imageOrigin: .drop)
    XCTAssertFalse(newCopy.wasDuplicate)
    XCTAssertNil(store.fileURL(for: second.item))
    let firstFile = try XCTUnwrap(store.fileURL(for: first))
    try Data("blue sky".utf8).write(to: firstFile)
    try Data("blue sky".utf8).write(to: source)
    let reused = try store.importCopy(from: source, imageOrigin: .file)
    XCTAssertTrue(reused.wasDuplicate)
    XCTAssertEqual(reused.item.id, first.id)
    XCTAssertEqual(store.items.count, 3)
  }

  func testAggregateQuotaIsStillEnforcedOnTheFinalCopyAndCountsNotes() throws {
    let (root, _, _) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("sample.png")
    try Data("123".utf8).write(to: source)
    let bounded = try ShelfStore(root: root.appendingPathComponent("Small"),
      limits: ShelfLimits(maxTotalBytes: 6), copyIntoShelf: { _, destination in
        try Data("1234".utf8).write(to: destination)
      })
    try bounded.add(text: "图")
    XCTAssertThrowsError(try bounded.importCopy(from: source, imageOrigin: .file)) { error in
      guard case ShelfError.storageFull = error else { return XCTFail("Unexpected error: \(error)") }
    }
    XCTAssertEqual(bounded.usedBytes, 3)
    XCTAssertEqual(bounded.items.count, 1)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: bounded.root.path), ["shelf.json"])
  }

  @MainActor func testOneCopyFitsWhenOnlyTheManifestReserveRemainsAfterTransfer() async throws {
    try await checkImportSpace(initialExtra: 0, remainingExtra: 0, expectedChecks: 2, succeeds: true)
  }

  @MainActor func testLowSpaceBeforeOrDuringTransferPreservesTheSourceAndRollsBack() async throws {
    try await checkImportSpace(initialExtra: -1, remainingExtra: 0, expectedChecks: 1, succeeds: false)
    try await checkImportSpace(initialExtra: 0, remainingExtra: -1, expectedChecks: 2, succeeds: false)
  }

  @MainActor private func checkImportSpace(initialExtra: Int64, remainingExtra: Int64, expectedChecks: Int,
    succeeds: Bool) async throws {
    let (root, _, _) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("视频样例.mov")
    let payload = Data(repeating: 17, count: 512_000)
    try payload.write(to: source)
    let reserve: Int64 = 32_000_000
    for staged in [false, true] {
      let folder = root.appendingPathComponent(staged ? "selected" : "direct")
      var checks = 0
      let store = try ShelfStore(root: folder, limits: ShelfLimits(), keepsDeletedItems: true,
        availableBytes: { url in
          XCTAssertEqual(url, folder)
          checks += 1
          return reserve + (checks == 1 ? Int64(payload.count) + initialExtra : remainingExtra)
        }, copyIntoShelf: { try FileManager.default.copyItem(at: $0, to: $1) })
      do {
        let imported: ShelfImportResult
        if staged {
          imported = try await store.importSelectedFile(from: source, isImage: false, isVideo: true)
        } else {
          imported = try store.importCopy(from: source, autoDescribeVideo: true)
        }
        XCTAssertTrue(succeeds)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.fileURL(for: imported.item))), payload)
        XCTAssertEqual(try ShelfStore(root: folder).items, [imported.item])
      } catch {
        XCTAssertFalse(succeeds, "Unexpected rejection, staged=\(staged), \(error)")
        XCTAssertEqual((error as? CocoaError)?.code, .fileWriteOutOfSpace)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
      }
      XCTAssertEqual(checks, expectedChecks)
      XCTAssertEqual(try Data(contentsOf: source), payload)
    }
  }

  func testLookupFollowsCommittedItemsAndStillChecksFilesOnDisk() throws {
    let (root, original, _) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent("gallery")
    let store = try ShelfStore(root: folder, keepsDeletedItems: true)
    let first = try store.importCopy(from: original).item
    let file = try XCTUnwrap(store.fileURL(for: first))
    try store.add(text: "第二条")
    let second = try XCTUnwrap(store.items.first)
    try store.add(text: "第三条")
    let third = try XCTUnwrap(store.items.first)
    for record in [first, second, third] { XCTAssertEqual(store.item(withID: record.id), record) }
    try store.remove(second)
    XCTAssertNil(store.item(withID: second.id))
    XCTAssertEqual(store.item(withID: first.id), first)
    XCTAssertEqual(store.item(withID: third.id), third)
    XCTAssertEqual(try store.restoreDeleted(second.id), second)
    let reopened = try ShelfStore(root: folder, keepsDeletedItems: true)
    for record in [first, second, third] { XCTAssertEqual(reopened.item(withID: record.id), record) }
    XCTAssertEqual(reopened.fileURL(for: first), file)
    try FileManager.default.removeItem(at: file)
    XCTAssertNil(reopened.fileURL(for: first))
    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: original)
    XCTAssertNil(reopened.fileURL(for: first))
    try FileManager.default.removeItem(at: file)
    try FileManager.default.copyItem(at: original, to: file)
    XCTAssertEqual(reopened.fileURL(for: first), file)
    try reopened.clear()
    for record in [first, second, third] { XCTAssertNil(reopened.item(withID: record.id)) }
  }
  func testUnsafeManifestCannotEscapeShelf() throws {
    let (root, original, store) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let unsafe = ShelfItem(title: "bad", filename: "../original.txt")
    XCTAssertNil(store.fileURL(for: unsafe))
    try store.remove(unsafe)
    XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
  }
  func testRealStateMappingDoesNotInventCompletion() {
    XCTAssertEqual(
      AgentState.parse(["type": "active", "activeFlags": ["waitingOnApproval"]]), .waitingApproval)
    XCTAssertEqual(
      AgentState.parse(["type": "active", "activeFlags": ["waitingOnUserInput"]]), .waitingInput)
    XCTAssertEqual(AgentState.parse(["type": "idle"]), .idle)
    XCTAssertEqual(AgentState.parse(["type": "notLoaded"]), .unavailable)
    XCTAssertEqual(AgentState.parse(["type": "active"]), .unavailable)
  }
  func testExistingDestinationNeverOverwrittenOrRemoved() throws {
    let (root, original, store) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    try store.importCopy(from: original)
    let item = try XCTUnwrap(store.items.first)
    XCTAssertThrowsError(try store.moveOwnedCopy(item, to: original))
    XCTAssertEqual(store.items.count, 1)
    XCTAssertEqual(try Data(contentsOf: original), Data("temporary test material".utf8))
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: try XCTUnwrap(store.fileURL(for: item)).path))
  }
  func testCorruptManifestIsPreservedRatherThanSilentlyReset() throws {
    let (root, _, store) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let manifest = store.root.appendingPathComponent("shelf.json")
    let invalid = Data("invalid manifest".utf8)
    try invalid.write(to: manifest)
    XCTAssertThrowsError(try ShelfStore(root: store.root))
    XCTAssertEqual(try Data(contentsOf: manifest), invalid)
  }
  func testManifestCannotDeleteItsOwnMetadata() throws {
    let (root, _, store) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    XCTAssertNil(store.fileURL(for: ShelfItem(title: "unsafe", filename: "shelf.json")))
    try store.add(text: "中文灵感")
    XCTAssertEqual(try ShelfStore(root: store.root).items.first?.text, "中文灵感")
  }
  func testDirectoriesRejectedAndBlankTextIgnored() throws {
    let (root, _, store) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    XCTAssertThrowsError(try store.importCopy(from: root))
    try store.add(text: " \n ")
    XCTAssertTrue(store.items.isEmpty)
  }

  func testExplicitImageTitleReplacementPreservesItsFileAndFirstTitle() throws {
    let (root, original, store) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let image = root.appendingPathComponent("Original Landscape.png")
    try FileManager.default.copyItem(at: original, to: image)
    let source = try XCTUnwrap(URL(string: "https://example.invalid/landscape"))
    let item = try store.importCopy(from: image, imageOrigin: .web, sourceURL: source).item
    let file = try XCTUnwrap(store.fileURL(for: item))
    XCTAssertFalse(item.needsImageContentTitle)

    try store.applyImageContentTitles([item.id: "First Landscape"])
    XCTAssertEqual(store.items, [item])

    try store.applyImageContentTitles([item.id: "First Landscape.png"], replacingExisting: true)
    XCTAssertEqual(store.items.first?.title, "First Landscape.png")
    try store.applyImageContentTitles([item.id: "Second Landscape"], replacingExisting: true)
    let renamed = try XCTUnwrap(try ShelfStore(root: store.root).items.first)
    XCTAssertEqual(renamed.id, item.id)
    XCTAssertEqual(renamed.title, "Second Landscape.png")
    XCTAssertEqual(renamed.originalImageTitle, item.title)
    XCTAssertEqual(renamed.filename, item.filename)
    XCTAssertEqual(renamed.created, item.created)
    XCTAssertEqual(renamed.imageOrigin, item.imageOrigin)
    XCTAssertEqual(renamed.sourceURL, source)
    XCTAssertFalse(renamed.needsImageContentTitle)
    XCTAssertEqual(store.item(withID: item.id), renamed)
    XCTAssertNil(store.fileURL(for: item))
    XCTAssertEqual(store.fileURL(for: renamed), file)
    XCTAssertEqual(try Data(contentsOf: file), try Data(contentsOf: image))
  }

  func testUndoContentTitleChecksCurrentRecordAndCannotSwapFiles() throws {
    let (root, original, store) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let photo = root.appendingPathComponent("样图.修订版本.完成图.png")
    try FileManager.default.copyItem(at: original, to: photo)
    let image = try store.importCopy(from: photo, imageOrigin: .file).item
    let other = try store.importCopy(from: original).item
    try store.applyImageContentTitles([image.id: "天空中的云"], replacingExisting: true)
    let first = try XCTUnwrap(store.item(withID: image.id))
    try store.applyImageContentTitles([image.id: "红色的夕阳"], replacingExisting: true)
    let second = try XCTUnwrap(store.item(withID: image.id))
    XCTAssertThrowsError(try store.restoreContentTitle(image, replacing: first))
    XCTAssertThrowsError(try store.restoreContentTitle(other, replacing: second))
    XCTAssertEqual(store.item(withID: image.id), second)
    XCTAssertEqual(store.item(withID: other.id), other)
    try store.restoreContentTitle(first, replacing: second)
    XCTAssertEqual(store.item(withID: image.id), first)
    try store.restoreContentTitle(image, replacing: first)
    let reopened = try ShelfStore(root: store.root, createIfMissing: false)
    XCTAssertEqual(reopened.item(withID: image.id), image)
    XCTAssertEqual(reopened.item(withID: image.id)?.title, photo.lastPathComponent)
    XCTAssertEqual(reopened.item(withID: other.id), other)
  }

  func testExplicitImageTitleReplacementRejectsInvalidRequestsWithoutSavingChanges() throws {
    let (root, original, store) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let image = root.appendingPathComponent("Landscape.png")
    try FileManager.default.copyItem(at: original, to: image)
    let other = try store.importCopy(from: original, imageOrigin: .web).item
    let item = try store.importCopy(from: image).item

    XCTAssertThrowsError(try store.applyImageContentTitles([item.id: "图片"], replacingExisting: true))
    XCTAssertThrowsError(try store.applyImageContentTitles([item.id: "New Landscape", other.id: "Other File"],
      replacingExisting: true))
    XCTAssertThrowsError(try store.applyImageContentTitles([item.id: "New Landscape", UUID(): "No Record"],
      replacingExisting: true))
    XCTAssertEqual(store.items, [item, other])
    XCTAssertEqual(try ShelfStore(root: store.root).items, [item, other])
  }

  func testExplicitVideoTitleReplacementPreservesItsFileAndFirstTitle() throws {
    let (root, original, store) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let video = root.appendingPathComponent("Original Clip.MOV")
    try FileManager.default.copyItem(at: original, to: video)
    let source = try XCTUnwrap(URL(string: "https://example.invalid/clip"))
    let item = try store.importCopy(from: video, autoDescribeVideo: true, sourceURL: source).item
    let file = try XCTUnwrap(store.fileURL(for: item))
    XCTAssertEqual(item.videoNamePending, true)
    XCTAssertNil(item.originalVideoTitle)

    XCTAssertThrowsError(try store.applyVideoContentTitle("视频.mp4", to: item))
    try store.applyVideoContentTitle("湖面飞行.mp4", to: item)
    let firstRename = try XCTUnwrap(store.items.first)
    XCTAssertEqual(firstRename.title, "湖面飞行.MOV")
    XCTAssertThrowsError(try store.applyVideoContentTitle("过期名称", to: item))
    try store.applyVideoContentTitle("掠过湖面的飞鸟", to: firstRename)

    let reopened = try ShelfStore(root: store.root)
    let renamed = try XCTUnwrap(reopened.items.first)
    XCTAssertEqual(renamed.title, "掠过湖面的飞鸟.MOV")
    XCTAssertEqual(renamed.originalVideoTitle, item.title)
    XCTAssertEqual(renamed.id, item.id)
    XCTAssertEqual(renamed.sourceURL, source)
    XCTAssertEqual(renamed.autoDescribeVideo, item.autoDescribeVideo)
    XCTAssertEqual(renamed.videoNamePending, false)
    XCTAssertEqual(reopened.fileURL(for: renamed), file)
    XCTAssertEqual(try Data(contentsOf: file), try Data(contentsOf: video))
  }

  func testPendingNamesDoNotOverwriteConfirmedOrMissingVideosOrPublishFailedWrites() throws {
    let (root, original, _) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let movie = root.appendingPathComponent("风景.MOV")
    try FileManager.default.copyItem(at: original, to: movie)
    var writable = true
    let store = try ShelfStore(root: root.appendingPathComponent("titles"), writeAccess: { writable })
    let confirmed = try store.importCopy(from: movie, autoDescribeVideo: true).item
    let missing = try store.importCopy(from: movie, autoDescribeVideo: true).item
    let invalid = try store.importCopy(from: movie, autoDescribeVideo: true).item
    let valid = try store.importCopy(from: movie, autoDescribeVideo: true).item
    try store.applyVideoContentTitle("手动确认的名称", to: confirmed)
    try FileManager.default.removeItem(at: XCTUnwrap(store.fileURL(for: missing)))
    let before = store.items
    let names = [confirmed.id: "不要替换", missing.id: "等待重试", invalid.id: "视频", valid.id: "海浪"]
    writable = false
    XCTAssertThrowsError(try store.applyPendingContentTitles(images: [:], videos: names))
    XCTAssertEqual(store.items, before)
    XCTAssertEqual(try ShelfStore(root: store.root).items, before)
    writable = true
    try store.applyPendingContentTitles(images: [:], videos: names)
    XCTAssertEqual(store.item(withID: confirmed.id)?.title, "手动确认的名称.MOV")
    XCTAssertEqual(store.item(withID: missing.id), missing)
    XCTAssertEqual(store.item(withID: invalid.id), invalid)
    XCTAssertEqual(store.item(withID: valid.id)?.title, "海浪.MOV")
    XCTAssertEqual(store.item(withID: valid.id)?.originalVideoTitle, valid.title)
    XCTAssertEqual(try ShelfStore(root: store.root).items, store.items)
  }

  func testVideoImportPersistsPendingTitleAndCompletesWhenTheTitleMatches() throws {
    let (root, original, store) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let video = root.appendingPathComponent("湖面飞行.MOV")
    try FileManager.default.copyItem(at: original, to: video)
    let copy = try store.importCopy(from: video, autoDescribeVideo: true, editedCopy: true).item
    XCTAssertNil(copy.videoNamePending)
    let imported = try store.importCopy(from: video, autoDescribeVideo: true).item

    let reopened = try ShelfStore(root: store.root)
    let pending = try XCTUnwrap(reopened.items.first { $0.id == imported.id })
    XCTAssertEqual(pending.videoNamePending, true)
    try reopened.applyVideoContentTitle("湖面飞行", to: pending)

    let completed = try XCTUnwrap(try ShelfStore(root: store.root).items.first { $0.id == imported.id })
    XCTAssertEqual(completed.title, imported.title)
    XCTAssertEqual(completed.filename, imported.filename)
    XCTAssertEqual(completed.videoNamePending, false)
    XCTAssertNil(completed.originalVideoTitle)
  }

  func testReplacementReusesCapacityAndKeepsIdentityAndOrigin() throws {
    let (root, original, _) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let limits = ShelfLimits(maxItems: 1, maxFileBytes: 50, maxTotalBytes: 50)
    let store = try ShelfStore(root: root.appendingPathComponent("limited"), limits: limits)
    let origin = try XCTUnwrap(URL(string: "https://example.invalid/reference"))
    let imported = try store.importCopy(from: original, imageOrigin: .web, sourceURL: origin).item
    let previous = try XCTUnwrap(store.fileURL(for: imported))
    let converted = root.appendingPathComponent("converted.jpg")
    let data = Data(repeating: 42, count: 50)
    try data.write(to: converted)

    let replacement = try store.replaceOwnedCopy(imported, with: converted, title: "original.jpg")
    XCTAssertEqual(replacement.item.id, imported.id)
    XCTAssertEqual(replacement.item.created, imported.created)
    XCTAssertEqual(replacement.item.imageOrigin, .web)
    XCTAssertEqual(replacement.item.sourceURL, origin)
    XCTAssertTrue(replacement.removedPreviousFile)
    XCTAssertEqual(store.item(withID: imported.id), replacement.item)
    XCTAssertNil(store.fileURL(for: imported))
    XCTAssertFalse(FileManager.default.fileExists(atPath: previous.path))
    XCTAssertEqual(try Data(contentsOf: original), Data("temporary test material".utf8))
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.fileURL(for: replacement.item))), data)
    XCTAssertEqual(try ShelfStore(root: store.root, limits: limits).items, [replacement.item])
  }

  func testReplacementRollsBackCopiedFileWhenManifestCannotCommit() throws {
    let (root, original, _) = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    var writable = true
    let store = try ShelfStore(root: root.appendingPathComponent("failing"), limits: ShelfLimits(),
      copyIntoShelf: { source, destination in
        try FileManager.default.copyItem(at: source, to: destination)
        if source.pathExtension == "png" { writable = false }
      }, writeAccess: { writable })
    let item = try store.importCopy(from: original).item
    let saved = try XCTUnwrap(store.fileURL(for: item))
    let candidate = root.appendingPathComponent("converted.png")
    try Data("new data".utf8).write(to: candidate)
    XCTAssertThrowsError(try store.replaceOwnedCopy(item, with: candidate, title: "original.png"))
    XCTAssertEqual(store.item(withID: item.id), item)
    XCTAssertEqual(store.fileURL(for: item), saved)
    XCTAssertEqual(try ShelfStore(root: store.root).items, [item])
    XCTAssertEqual(try Data(contentsOf: saved), try Data(contentsOf: original))
    let files = try FileManager.default.contentsOfDirectory(atPath: store.root.path)
    XCTAssertEqual(Set(files), Set(["shelf.json", saved.lastPathComponent]))
  }
}
