import IslandCore
import XCTest

@testable import WorkbenchKit

final class LeaseReplacementTests: XCTestCase {
  @MainActor func testOldWriterCannotOverwriteNewWriterAfterLockFileReplacement() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let first = WorkbenchSession(root: root)
    XCTAssertTrue(first.model.addText("baseline"))
    try FileManager.default.removeItem(at: root.appendingPathComponent(".writer-lock"))
    let second = WorkbenchSession(root: root)
    XCTAssertTrue(second.model.addText("new writer"))
    XCTAssertFalse(first.model.addText("stale writer"))
    let actual = try ShelfStore(root: root.appendingPathComponent("Shelf"), createIfMissing: false)
    XCTAssertEqual(actual.items.map(\.text), ["new writer", "baseline"])
    first.shutdown()
    second.shutdown()
  }
}
