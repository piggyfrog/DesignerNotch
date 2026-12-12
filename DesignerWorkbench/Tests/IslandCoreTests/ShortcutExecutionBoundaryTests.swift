import XCTest

@testable import IslandCore

final class ShortcutExecutionBoundaryTests: XCTestCase {
  func testWebFormCannotCreateFileOrCredentialShortcuts() {
    XCTAssertEqual(ShortcutStore.webURL(from: "example.com")?.absoluteString, "https://example.com")
    for input in [
      "file:///Applications/Example.app", "javascript:alert(1)", "https://name:secret@example.com",
      "data:text/plain,example",
    ] { XCTAssertNil(ShortcutStore.webURL(from: input)) }
  }
  func testExecutableFileWithoutAScriptExtensionIsRejected() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("script-without-extension")
    try Data("#!/bin/sh\n# disposable fixture; never executed\n".utf8).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    XCTAssertFalse(ShortcutStore.isSupported(file))
    XCTAssertTrue(ShortcutStore.isSupported(root))
  }
}
