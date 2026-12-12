import XCTest

@testable import WorkbenchKit

final class ShelfDragProviderTests: XCTestCase {
  func testDestructiveConsumerOnlyReceivesTemporaryCopy() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let source = root.appendingPathComponent("owned.txt")
    let content = Data("disposable drag fixture".utf8)
    try content.write(to: source)
    let provider = ShelfDragProvider.make(file: source, title: "export.txt")
    let type = try XCTUnwrap(provider.registeredTypeIdentifiers.first)
    let loaded: Data = try await withCheckedThrowingContinuation { continuation in
      _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
        guard let url else {
          continuation.resume(throwing: error ?? CocoaError(.fileNoSuchFile))
          return
        }
        guard url.standardizedFileURL != source.standardizedFileURL else {
          continuation.resume(throwing: CocoaError(.fileWriteInvalidFileName))
          return
        }
        do {
          let data = try Data(contentsOf: url)
          try FileManager.default.removeItem(at: url)
          continuation.resume(returning: data)
        } catch { continuation.resume(throwing: error) }
      }
    }
    XCTAssertEqual(loaded, content)
    XCTAssertEqual(try Data(contentsOf: source), content)
  }
  func testDelayedDragRejectsFileReplacedWithSymlink() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let source = root.appendingPathComponent("TEST-owned.txt")
    let outside = root.appendingPathComponent("TEST-not-owned.txt")
    let targetBytes = Data("must never export this target".utf8)
    try Data("original".utf8).write(to: source)
    try targetBytes.write(to: outside)
    let provider = ShelfDragProvider.make(file: source, title: "TEST-drag.txt")
    try FileManager.default.removeItem(at: source)
    try FileManager.default.createSymbolicLink(at: source, withDestinationURL: outside)
    let type = try XCTUnwrap(provider.registeredTypeIdentifiers.first)
    let receivedURL: Bool = await withCheckedContinuation { done in
      _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
        done.resume(returning: url != nil)
      }
    }
    XCTAssertFalse(receivedURL)
    XCTAssertEqual(try Data(contentsOf: outside), targetBytes)
  }

}
