import Darwin
import XCTest

@testable import IslandCore

final class LocalStateIOTests: XCTestCase {
  func testBoundedReadRejectsSymlinkOversizeAndFIFOWithoutBlocking() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("data.json")
    let data = Data(repeating: 65, count: 20)
    try data.write(to: file)
    XCTAssertEqual(try LocalStateIO.readIfPresent(file, maxBytes: 20), data)
    XCTAssertThrowsError(try LocalStateIO.readIfPresent(file, maxBytes: 10))
    let link = root.appendingPathComponent("link.json")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    XCTAssertThrowsError(try LocalStateIO.readIfPresent(link, maxBytes: 100))
    XCTAssertThrowsError(try LocalStateIO.writeAtomic(Data("new".utf8), to: link, maxBytes: 100))
    XCTAssertEqual(try Data(contentsOf: file), data)
    let fifo = root.appendingPathComponent("pipe.json")
    XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
    let start = Date()
    XCTAssertThrowsError(try LocalStateIO.readIfPresent(fifo, maxBytes: 100))
    XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
  }
  func testDirectoryLinksRefusedAndReadOnlyMissingDirectoryNotCreated() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let target = root.appendingPathComponent("target")
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    let alias = root.appendingPathComponent("alias")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: target)
    XCTAssertFalse(LocalStateIO.isPlainDirectoryOrMissing(alias))
    XCTAssertThrowsError(try DirectoryLease(root: alias))
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
    let missing = root.appendingPathComponent("not-created")
    _ = try ShelfStore(root: missing, createIfMissing: false)
    XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
  }
}
