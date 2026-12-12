import XCTest

@testable import IslandCore

final class ShortcutMetadataTests: XCTestCase {
  func testCorruptAliasedOrOverfullMetadataRejectedWithoutChangingFiles() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("shortcuts.json")
    let entries = (0..<25).map {
      Shortcut(title: "Item \($0)", url: URL(string: "https://example.com/\($0)")!)
    }
    let data = try JSONEncoder().encode(entries)
    try data.write(to: file)
    XCTAssertThrowsError(try ShortcutStore(file: file))
    XCTAssertEqual(try Data(contentsOf: file), data)
    let alias = root.appendingPathComponent("alias.json")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)
    XCTAssertThrowsError(try ShortcutStore(file: alias))
    try Data(repeating: 65, count: 128_001).write(to: file)
    XCTAssertThrowsError(try ShortcutStore(file: file))
  }
}
