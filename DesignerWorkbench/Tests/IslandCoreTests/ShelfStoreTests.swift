import XCTest

@testable import IslandCore

final class ShelfStoreTests: XCTestCase {
  func fixture() throws -> (URL, URL, ShelfStore) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let original = root.appendingPathComponent("original.txt")
    try Data("temporary test material".utf8).write(to: original)
    return (root, original, try ShelfStore(root: root.appendingPathComponent("shelf")))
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
