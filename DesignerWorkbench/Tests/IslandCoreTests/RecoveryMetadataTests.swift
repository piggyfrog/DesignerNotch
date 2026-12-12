import XCTest

@testable import IslandCore

final class RecoveryMetadataTests: XCTestCase {
  func testRecoveryOriginsCannotDuplicateAndOldMetadataStillLoads() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("TEST.txt")
    let bytes = Data("TEST original".utf8)
    try bytes.write(to: file)
    let folder = root.appendingPathComponent("shelf")
    let store = try ShelfStore(root: folder)
    let origin = UUID()
    try store.importCopy(from: file, recoveryID: origin)
    XCTAssertThrowsError(try store.importCopy(from: file, recoveryID: origin))
    XCTAssertEqual(store.items.count, 1)
    let manifest = folder.appendingPathComponent("shelf.json")
    let malformed = try JSONEncoder().encode([
      ShelfItem(title: "one", filename: UUID().uuidString + "-one.txt", recoveryID: origin),
      ShelfItem(title: "two", filename: UUID().uuidString + "-two.txt", recoveryID: origin),
    ])
    try malformed.write(to: manifest)
    XCTAssertThrowsError(try ShelfStore(root: folder))
    XCTAssertEqual(try Data(contentsOf: manifest), malformed)
    let legacy = try JSONSerialization.data(withJSONObject: [
      [
        "id": UUID().uuidString, "title": "TEST old record",
        "filename": UUID().uuidString + "-old.txt", "created": 1,
      ]
    ])
    try legacy.write(to: manifest)
    let reopened = try ShelfStore(root: folder)
    XCTAssertEqual(reopened.items.count, 1)
    XCTAssertNil(reopened.items.first?.recoveryID)
    XCTAssertEqual(try Data(contentsOf: file), bytes)
  }
}
