import XCTest

@testable import IslandCore

final class PinnedImageStoreTests: XCTestCase {
  func testOrderAndUnpinPersistWithoutOwningOrDeletingImages() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let image = root.appendingPathComponent("TEST-original.txt")
    let bytes = Data("original stays".utf8)
    try bytes.write(to: image)
    let file = root.appendingPathComponent("pins.json")
    let store = try PinnedImageStore(file: file)
    let ids = (0..<3).map { _ in UUID() }
    for (index, id) in ids.enumerated() { try store.add(id: id, title: "TEST \(index)") }
    try store.add(id: ids[0], title: "duplicate")
    XCTAssertEqual(store.items.count, 3)
    try store.move(ids[2], to: ids[0])
    XCTAssertEqual(store.items.map(\.id), [ids[2], ids[0], ids[1]])
    try store.move(ids[0], by: 1)
    try store.move(ids[0], by: Int.max)
    XCTAssertEqual(try PinnedImageStore(file: file).items.map(\.id), [ids[2], ids[1], ids[0]])
    try store.remove(ids[1])
    XCTAssertEqual(try Data(contentsOf: image), bytes)
    try store.clear()
    XCTAssertTrue(try PinnedImageStore(file: file).items.isEmpty)
    XCTAssertEqual(try Data(contentsOf: image), bytes)
  }
  func testInvalidMetadataAndLostWriteAccessArePreserved() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("pins.json")
    var writable = true
    let store = try PinnedImageStore(file: file, writeAccess: { writable })
    try store.add(id: UUID(), title: "TEST")
    let before = try Data(contentsOf: file)
    writable = false
    XCTAssertThrowsError(try store.clear())
    XCTAssertEqual(try Data(contentsOf: file), before)
    let id = UUID()
    let duplicate = try JSONEncoder().encode([
      PinnedImage(id: id, title: "a"), PinnedImage(id: id, title: "b"),
    ])
    try duplicate.write(to: file)
    XCTAssertThrowsError(try PinnedImageStore(file: file))
    XCTAssertEqual(try Data(contentsOf: file), duplicate)
  }
  func testPinLimitAndMetadataSymlinkNeverOverwriteTarget() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("pins.json")
    let store = try PinnedImageStore(file: file)
    for _ in 0..<24 { try store.add(id: UUID(), title: "TEST") }
    XCTAssertThrowsError(try store.add(id: UUID(), title: "overflow"))
    XCTAssertEqual(store.items.count, 24)
    let link = root.appendingPathComponent("link.json")
    let before = try Data(contentsOf: file)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    XCTAssertThrowsError(try PinnedImageStore(file: link))
    XCTAssertEqual(try Data(contentsOf: file), before)
  }
  func testDragToLastSlotAndFailedReorderPreserveCommittedOrder() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("pins.json")
    var writable = true
    let store = try PinnedImageStore(file: file, writeAccess: { writable })
    let ids = (0..<4).map { _ in UUID() }
    for id in ids { try store.add(id: id, title: "TEST") }
    try store.move(ids[0], to: ids[3])
    XCTAssertEqual(store.items.map(\.id), [ids[1], ids[2], ids[3], ids[0]])
    try store.move(ids[0], to: ids[1])
    XCTAssertEqual(store.items.map(\.id), ids)
    let bytes = try Data(contentsOf: file)
    writable = false
    XCTAssertThrowsError(try store.move(ids[0], to: ids[3]))
    XCTAssertEqual(store.items.map(\.id), ids)
    XCTAssertEqual(try Data(contentsOf: file), bytes)
    try store.move(UUID(), to: ids[0])
    XCTAssertEqual(try PinnedImageStore(file: file).items.map(\.id), ids)
  }

}
