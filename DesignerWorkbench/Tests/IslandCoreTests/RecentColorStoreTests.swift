import XCTest

@testable import IslandCore

final class RecentColorStoreTests: XCTestCase {
  func testSRGBHEXClampsRoundsAndRejectsInvalidValues() throws {
    XCTAssertEqual(PickedColor(red: -0.1, green: 0.5, blue: 1.4)?.hex, "#0080FF")
    XCTAssertEqual(PickedColor(hex: "#aBc123")?.hex, "#ABC123")
    for invalid in ["red", "#123", "#12345678", "#GG0011", " #FFFFFF", "#FFF\nFF"] {
      XCTAssertNil(PickedColor(hex: invalid))
    }
    XCTAssertNil(PickedColor(red: .nan, green: 0, blue: 0))
    XCTAssertNil(PickedColor(red: 0, green: .infinity, blue: 0))
    let rgb = try XCTUnwrap(PickedColor(hex: "#0080FF")).components
    XCTAssertEqual(rgb.red, 0)
    XCTAssertEqual(rgb.green, 128.0 / 255)
    XCTAssertEqual(rgb.blue, 1)
    XCTAssertThrowsError(
      try JSONDecoder().decode(PickedColor.self, from: Data("\"#invalid\"".utf8)))
  }
  func testHistoryIsUniqueBoundedNewestFirstAndSurvivesRestart() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("colors.json")
    let store = try RecentColorStore(file: file)
    for i in 0..<18 { try store.record(XCTUnwrap(PickedColor(hex: String(format: "#%06X", i)))) }
    XCTAssertEqual(store.items.count, 12)
    let repeated = try XCTUnwrap(PickedColor(hex: "#000009"))
    try store.record(repeated)
    XCTAssertEqual(store.items.first, repeated)
    XCTAssertEqual(store.items.filter { $0 == repeated }.count, 1)
    XCTAssertEqual(try RecentColorStore(file: file).items, store.items)
    let bytes = try Data(contentsOf: file)
    XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("path"))
    XCTAssertLessThan(bytes.count, 4096)
  }
  func testCorruptOversizedDuplicateAndSymlinkRecordsAreNotOverwritten() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("colors.json")
    for bytes in [
      Data("broken".utf8), Data("[\"#AABBCC\",\"#AABBCC\"]".utf8), Data(repeating: 65, count: 4097),
    ] {
      try bytes.write(to: file)
      XCTAssertThrowsError(try RecentColorStore(file: file))
      XCTAssertEqual(try Data(contentsOf: file), bytes)
    }
    try FileManager.default.removeItem(at: file)
    let target = root.appendingPathComponent("original.json")
    let original = Data("[]".utf8)
    try original.write(to: target)
    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
    XCTAssertThrowsError(try RecentColorStore(file: file))
    XCTAssertEqual(try Data(contentsOf: target), original)
  }
  func testLeaseLossAndExternalEditPreserveBothMemoryAndDisk() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("colors.json")
    var writable = true
    let store = try RecentColorStore(file: file, writeAccess: { writable })
    try store.record(XCTUnwrap(PickedColor(hex: "#123456")))
    let saved = try Data(contentsOf: file)
    let items = store.items
    writable = false
    XCTAssertThrowsError(try store.record(XCTUnwrap(PickedColor(hex: "#ABCDEF"))))
    XCTAssertEqual(store.items, items)
    XCTAssertEqual(try Data(contentsOf: file), saved)
    writable = true
    let external = Data("[\"#445566\"]".utf8)
    try external.write(to: file)
    XCTAssertThrowsError(try store.record(XCTUnwrap(PickedColor(hex: "#ABCDEF"))))
    XCTAssertEqual(store.items, items)
    XCTAssertEqual(try Data(contentsOf: file), external)
  }
}
