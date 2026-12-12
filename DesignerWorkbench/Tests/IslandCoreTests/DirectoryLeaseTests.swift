import XCTest

@testable import IslandCore

final class DirectoryLeaseTests: XCTestCase {
  func testSecondWriterRejectedAndLockReleased() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    var first: DirectoryLease? = try DirectoryLease(root: root)
    XCTAssertNotNil(first)
    XCTAssertThrowsError(try DirectoryLease(root: root))
    first = nil
    let replacement = try DirectoryLease(root: root)
    withExtendedLifetime(replacement) {
      XCTAssertTrue(FileManager.default.fileExists(atPath: root.path))
    }
  }
}
