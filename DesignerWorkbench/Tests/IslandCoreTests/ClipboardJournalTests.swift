import Foundation
import XCTest

@testable import IslandCore

final class ClipboardJournalTests: XCTestCase {
  func testJournalRejectsExternalReplacementAndPreservesPendingCopy() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try ClipboardLibraryStore(root: root)
    let bytes = Data("TEST-image-fixture".utf8)
    let item = try library.addImage(bytes)
    let now = Date(timeIntervalSince1970: 100)
    let intent = try library.beginPin(item, now: now)
    XCTAssertThrowsError(try library.beginCommit(intent.id, now: now.addingTimeInterval(5)))
    let external = Data("USER EDIT".utf8)
    let journal = root.appendingPathComponent("pin-intents.json")
    try external.write(to: journal)
    XCTAssertThrowsError(try library.cancel(intent.id))
    XCTAssertEqual(try Data(contentsOf: journal), external)
    XCTAssertEqual(library.intents, [intent])
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(library.shelf.fileURL(for: item))), bytes)
  }
  func testLeaseLossCannotSaveRemoveOrCommitAndCorruptJournalIsPreserved() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    var writable = true
    let library = try ClipboardLibraryStore(root: root, mayWrite: { writable })
    let item = try library.addImage(Data("TEST".utf8))
    let now = Date(timeIntervalSince1970: 100)
    let intent = try library.beginPin(item, now: now)
    writable = false
    XCTAssertThrowsError(try library.cancel(intent.id))
    XCTAssertThrowsError(try library.beginCommit(intent.id, now: now.addingTimeInterval(7)))
    XCTAssertThrowsError(try library.remove(item))
    XCTAssertThrowsError(try library.addText("TEST private"))
    let journal = root.appendingPathComponent("pin-intents.json")
    let damaged = Data("broken".utf8)
    try damaged.write(to: journal)
    XCTAssertThrowsError(try ClipboardLibraryStore(root: root))
    XCTAssertEqual(try Data(contentsOf: journal), damaged)
  }
  func testImageDeduplicationSurvivesRestartAndRejectsDamagedExistingCopy() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let data = Data("TEST-image".utf8)
    let library = try ClipboardLibraryStore(root: root)
    let first = try library.addImage(data)
    XCTAssertEqual(try library.addImage(data).id, first.id)
    let restored = try ClipboardLibraryStore(root: root)
    XCTAssertEqual(try restored.addImage(data).id, first.id)
    XCTAssertEqual(restored.shelf.items.count, 1)
    let path = try XCTUnwrap(restored.shelf.fileURL(for: first))
    let changed = Data("TEST-other".utf8)
    try changed.write(to: path)
    XCTAssertThrowsError(try restored.addImage(data))
    XCTAssertEqual(try Data(contentsOf: path), changed)
  }
}
