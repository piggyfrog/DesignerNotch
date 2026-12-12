import Darwin
import XCTest

@testable import IslandCore

final class ShelfSafetyTests: XCTestCase {
  func testQuotaAndNotesFailWithoutLosingExistingContent() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("input.txt")
    try Data(repeating: 65, count: 12).write(to: file)
    let store = try ShelfStore(
      root: root.appendingPathComponent("shelf"),
      limits: ShelfLimits(maxItems: 2, maxFileBytes: 16, maxTotalBytes: 20, maxNoteBytes: 16))
    try store.importCopy(from: file)
    XCTAssertThrowsError(try store.importCopy(from: file))
    XCTAssertEqual(store.items.count, 1)
    XCTAssertThrowsError(try store.add(text: "中文中文中文中文"))
    try store.add(text: "note")
    XCTAssertThrowsError(try store.add(text: "third"))
    XCTAssertEqual(store.items.count, 2)
    XCTAssertEqual(try Data(contentsOf: file), Data(repeating: 65, count: 12))
  }
  func testLongUnicodeFilenameStillCopies() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent(String(repeating: "中", count: 80) + ".txt")
    try Data("temporary".utf8).write(to: file)
    let store = try ShelfStore(root: root.appendingPathComponent("shelf"))
    try store.importCopy(from: file)
    let copied = try XCTUnwrap(store.items.first.flatMap { store.fileURL(for: $0) })
    XCTAssertLessThan(copied.lastPathComponent.utf8.count, 255)
    XCTAssertEqual(try Data(contentsOf: copied), try Data(contentsOf: file))
  }
  func testPartialMoveKeepsDestinationWhenMetadataCannotBeUpdated() throws {
    try XCTSkipIf(geteuid() == 0, "permission fault requires a non-root test user")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let shelf = root.appendingPathComponent("shelf")
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shelf.path)
      try? FileManager.default.removeItem(at: root)
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let input = root.appendingPathComponent("original.txt")
    let data = Data("disposable".utf8)
    try data.write(to: input)
    let store = try ShelfStore(root: shelf)
    try store.importCopy(from: input)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: shelf.path)
    let output = root.appendingPathComponent("output.txt")
    XCTAssertThrowsError(try store.moveOwnedCopy(try XCTUnwrap(store.items.first), to: output))
    XCTAssertEqual(try Data(contentsOf: output), data)
    XCTAssertEqual(try Data(contentsOf: input), data)
    XCTAssertEqual(store.items.count, 1)
  }
  func testDuplicateOrUnsafeMetadataIsRejectedAndNotOverwritten() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let item = ShelfItem(title: "one", text: "safe")
    let file = root.appendingPathComponent("shelf.json")
    let data = try JSONEncoder().encode([item, item])
    try data.write(to: file)
    XCTAssertThrowsError(try ShelfStore(root: root))
    XCTAssertEqual(try Data(contentsOf: file), data)
  }
  func testMissingOwnedFileDoesNotCauseStartupPruning() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let original = root.appendingPathComponent("original.txt")
    try Data("temporary".utf8).write(to: original)
    let shelf = root.appendingPathComponent("shelf")
    let store = try ShelfStore(root: shelf)
    try store.importCopy(from: original)
    let item = try XCTUnwrap(store.items.first)
    let owned = try XCTUnwrap(store.fileURL(for: item))
    try FileManager.default.removeItem(at: owned)
    let manifest = try Data(contentsOf: shelf.appendingPathComponent("shelf.json"))
    let restarted = try ShelfStore(root: shelf)
    XCTAssertEqual(restarted.items, [item])
    XCTAssertEqual(try Data(contentsOf: shelf.appendingPathComponent("shelf.json")), manifest)
    XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
  }

}
