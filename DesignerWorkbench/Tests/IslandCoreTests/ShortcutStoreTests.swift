import XCTest

@testable import IslandCore

final class ShortcutStoreTests: XCTestCase {
  func testDedupOrderRemovalAndRestart() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("shortcuts.json")
    let store = try ShortcutStore(file: file)
    let a = URL(fileURLWithPath: "/Applications/Example.app")
    let b = URL(string: "https://example.com/design")!
    try store.add(title: "Example", url: a)
    try store.add(title: "Duplicate", url: a)
    try store.add(title: "Design", url: b)
    XCTAssertEqual(store.items.count, 2)
    try store.move(store.items[1].id, offset: -1)
    XCTAssertEqual(store.items.first?.url, b)
    XCTAssertEqual(try ShortcutStore(file: file).items, store.items)
    try store.remove(store.items[0].id)
    XCTAssertEqual(try ShortcutStore(file: file).items.map(\.url), [a])
  }
  func testUnsafeSchemesAndScriptFilesRejected() throws {
    for value in [
      "javascript:alert(1)", "data:text/html,test", "ssh://host",
      "https://name:password@example.com", "file:///tmp/script.command", "file:///tmp/script.scpt",
    ] {
      XCTAssertFalse(ShortcutStore.isSupported(URL(string: value)!))
    }
    XCTAssertTrue(ShortcutStore.isSupported(URL(string: "https://example.com")!))
    XCTAssertTrue(ShortcutStore.isSupported(URL(fileURLWithPath: "/Applications/Test.app")))
  }
  func testCorruptShortcutsNotOverwritten() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("shortcuts.json")
    let contents = Data("bad json".utf8)
    try contents.write(to: file)
    XCTAssertThrowsError(try ShortcutStore(file: file))
    XCTAssertEqual(try Data(contentsOf: file), contents)
  }
}
