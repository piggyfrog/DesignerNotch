import XCTest

@testable import IslandCore

final class OwnershipRegressionTests: XCTestCase {
  func testStaleRemovalCannotDeleteAnotherOwnedCopy() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let a = root.appendingPathComponent("a.txt")
    let b = root.appendingPathComponent("b.txt")
    try Data("A".utf8).write(to: a)
    try Data("B".utf8).write(to: b)
    let store = try ShelfStore(root: root.appendingPathComponent("shelf"))
    try store.importCopy(from: a)
    try store.importCopy(from: b)
    let first = store.items[0]
    let other = store.items[1]
    let otherURL = try XCTUnwrap(store.fileURL(for: other))
    let mismatched = ShelfItem(id: first.id, title: first.title, filename: other.filename)
    XCTAssertThrowsError(try store.remove(mismatched))
    XCTAssertEqual(store.items.count, 2)
    XCTAssertTrue(FileManager.default.fileExists(atPath: otherURL.path))
    XCTAssertEqual(try Data(contentsOf: a), Data("A".utf8))
    XCTAssertEqual(try Data(contentsOf: b), Data("B".utf8))
  }
  func testTwoRecordsCannotClaimTheSamePhysicalFilename() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let name = UUID().uuidString + "-sample.txt"
    let items = [ShelfItem(title: "one", filename: name), ShelfItem(title: "two", filename: name)]
    let data = try JSONEncoder().encode(items)
    let file = root.appendingPathComponent("shelf.json")
    try data.write(to: file)
    XCTAssertThrowsError(try ShelfStore(root: root))
    XCTAssertEqual(try Data(contentsOf: file), data)
  }
  func testSymlinkedMetadataIsNotReadAsLocalState() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let outside = root.appendingPathComponent("outside.json")
    let data = try JSONEncoder().encode([ShelfItem(title: "outside data", text: "must not load")])
    try data.write(to: outside)
    let shelf = root.appendingPathComponent("shelf")
    try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: shelf.appendingPathComponent("shelf.json"), withDestinationURL: outside)
    XCTAssertThrowsError(try ShelfStore(root: shelf))
    XCTAssertEqual(try Data(contentsOf: outside), data)
  }
  func testOwnedSymlinkIsNeverExportedAndRemovalOnlyUnlinksIt() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let original = root.appendingPathComponent("original.txt")
    try Data("must survive".utf8).write(to: original)
    let store = try ShelfStore(root: root.appendingPathComponent("shelf"))
    try store.importCopy(from: original)
    let item = try XCTUnwrap(store.items.first)
    let file = try XCTUnwrap(store.fileURL(for: item))
    try FileManager.default.removeItem(at: file)
    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: original)
    XCTAssertNil(store.fileURL(for: item))
    XCTAssertThrowsError(
      try store.exportCopy(item, to: root.appendingPathComponent("not-created.txt")))
    try store.remove(item)
    XCTAssertFalse(try LocalStateIO.itemExists(file))
    XCTAssertEqual(try Data(contentsOf: original), Data("must survive".utf8))
  }
  func testMoveCannotUseASymlinkAliasToStayInsideShelf() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let original = root.appendingPathComponent("original.txt")
    try Data("safe".utf8).write(to: original)
    let shelf = root.appendingPathComponent("shelf")
    let store = try ShelfStore(root: shelf)
    try store.importCopy(from: original)
    let alias = root.appendingPathComponent("alias")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: shelf)
    XCTAssertThrowsError(
      try store.moveOwnedCopy(
        try XCTUnwrap(store.items.first), to: alias.appendingPathComponent("hidden.txt")))
    XCTAssertEqual(store.items.count, 1)
  }

}
