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
    XCTAssertEqual(try ShelfStore(root: store.root).items, [item])
    XCTAssertEqual(try Data(contentsOf: saved), try Data(contentsOf: original))
    let files = try FileManager.default.contentsOfDirectory(atPath: store.root.path)
    XCTAssertEqual(Set(files), Set(["shelf.json", saved.lastPathComponent]))
  }
}
