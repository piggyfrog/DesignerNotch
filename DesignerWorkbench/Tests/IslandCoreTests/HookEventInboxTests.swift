import XCTest

@testable import IslandCore

final class HookEventInboxTests: XCTestCase {
  func testOnlyValidRecentMetadataAndNewestPerSession() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let now = Date()
    let entries: [HookRecord] = [
      .init(sessionID: "a", event: "UserPromptSubmit", receivedAt: now.timeIntervalSince1970 - 5),
      .init(sessionID: "a", event: "Stop", receivedAt: now.timeIntervalSince1970),
      .init(
        sessionID: "future", event: "PermissionRequest", receivedAt: now.timeIntervalSince1970 + 600
      ),
      .init(sessionID: "old", event: "Stop", receivedAt: now.timeIntervalSince1970 - 800000),
      .init(sessionID: "bad", event: "MadeUp", receivedAt: now.timeIntervalSince1970),
    ]
    for (i, entry) in entries.enumerated() {
      let filename = String(repeating: "a", count: 63) + String(i) + ".json"
      try JSONEncoder().encode(entry).write(to: root.appendingPathComponent(filename))
    }
    let result = try HookEventInbox.read(root: root, now: now)
    XCTAssertEqual(result.count, 1)
    XCTAssertEqual(result.first?.event, "Stop")
    XCTAssertEqual(result.first?.eventLabel, "回合到达停止点")
  }
  func testUnexpectedFilesAndSymlinksIgnored() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let original = root.appendingPathComponent("outside.json")
    try JSONEncoder().encode(
      HookRecord(sessionID: "a", event: "Stop", receivedAt: Date().timeIntervalSince1970)
    ).write(to: original)
    try FileManager.default.createSymbolicLink(
      at: root.appendingPathComponent(String(repeating: "b", count: 64) + ".json"),
      withDestinationURL: original)
    XCTAssertTrue(try HookEventInbox.read(root: root).isEmpty)
  }
}
