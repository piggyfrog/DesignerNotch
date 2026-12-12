import XCTest

@testable import IslandCore

final class CopyFinalizationTests: XCTestCase {
  func testCopiedResultIsRevalidatedBeforeItCanExceedQuota() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let input = root.appendingPathComponent("input.txt")
    try Data("tiny".utf8).write(to: input)
    let folder = root.appendingPathComponent("shelf")
    let store = try ShelfStore(
      root: folder, limits: ShelfLimits(maxFileBytes: 10),
      copyIntoShelf: { source, destination in
        try FileManager.default.copyItem(at: source, to: destination)
        // Represents a source growing during copy, without a timing-dependent 100MB test.
        try Data(repeating: 65, count: 20).write(to: destination)
      })
    XCTAssertThrowsError(try store.importCopy(from: input))
    XCTAssertTrue(store.items.isEmpty)
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    XCTAssertEqual(try Data(contentsOf: input), Data("tiny".utf8))
  }
  func testSourceSwapCannotCreateAnExternalSymlinkInTheShelf() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let input = root.appendingPathComponent("input.txt")
    try Data("safe".utf8).write(to: input)
    let folder = root.appendingPathComponent("shelf")
    let store = try ShelfStore(
      root: folder, limits: ShelfLimits(),
      copyIntoShelf: { source, destination in
        try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: source)
      })
    XCTAssertThrowsError(try store.importCopy(from: input))
    XCTAssertTrue(store.items.isEmpty)
    XCTAssertEqual(try Data(contentsOf: input), Data("safe".utf8))
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
  }
  func testFailedCopyCleansOnlyItsPartialOutput() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let input = root.appendingPathComponent("input.txt")
    let original = Data("original".utf8)
    try original.write(to: input)
    let folder = root.appendingPathComponent("shelf")
    let store = try ShelfStore(
      root: folder, limits: ShelfLimits(),
      copyIntoShelf: { _, output in
        try Data("partial".utf8).write(to: output)
        throw CocoaError(.fileWriteOutOfSpace)
      })
    XCTAssertThrowsError(try store.importCopy(from: input))
    XCTAssertTrue(store.items.isEmpty)
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    XCTAssertEqual(try Data(contentsOf: input), original)
  }
  func testLostWriteLeaseDuringCopyCannotCommitItsManifest() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let input = root.appendingPathComponent("input.txt")
    let original = Data("original".utf8)
    try original.write(to: input)
    let folder = root.appendingPathComponent("shelf")
    var mayWrite = true
    let store = try ShelfStore(
      root: folder, limits: ShelfLimits(),
      copyIntoShelf: { source, output in
        try FileManager.default.copyItem(at: source, to: output)
        mayWrite = false
      }, writeAccess: { mayWrite })
    XCTAssertThrowsError(try store.importCopy(from: input))
    XCTAssertTrue(store.items.isEmpty)
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    XCTAssertEqual(try Data(contentsOf: input), original)
  }

}
