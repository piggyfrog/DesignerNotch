import XCTest

@testable import WorkbenchKit

final class ReadOnlyRegressionTests: XCTestCase {
  @MainActor func testReadOnlyInstanceDoesNotCreateShelfDirectory() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let model = WorkbenchModel(root: root, storageWritable: false)
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: root.appendingPathComponent("Shelf").path))
  }
  @MainActor func testReadOnlyInstanceDoesNotDeleteSharedRecoveryRecord() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let capture = FileManager.default.temporaryDirectory.appendingPathComponent(
      "designer-island-\(UUID().uuidString).png")
    defer {
      try? FileManager.default.removeItem(at: root)
      try? FileManager.default.removeItem(at: capture)
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try TestRaster.writePNG(to: capture)
    let file = root.appendingPathComponent("pending-capture.json")
    let data = try JSONEncoder().encode(capture)
    try data.write(to: file)
    let model = WorkbenchModel(root: root, storageWritable: false)
    XCTAssertNotNil(model.recoveryCaptureURL)
    try FileManager.default.removeItem(at: capture)
    model.screenshot()
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    if FileManager.default.fileExists(atPath: file.path) {
      XCTAssertEqual(try Data(contentsOf: file), data)
    }
  }
  @MainActor func testReadOnlyRecoveryCannotMoveTheWritersImage() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let capture = FileManager.default.temporaryDirectory.appendingPathComponent(
      "designer-island-\(UUID().uuidString).png")
    defer {
      try? FileManager.default.removeItem(at: root)
      try? FileManager.default.removeItem(at: capture)
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try TestRaster.writePNG(to: capture)
    let record = try JSONEncoder().encode(capture)
    try record.write(to: root.appendingPathComponent("pending-capture.json"))
    let model = WorkbenchModel(root: root, storageWritable: false)
    let destination = root.appendingPathComponent("not-created.png")
    XCTAssertFalse(model.saveRecoveredCapture(to: destination))
    XCTAssertTrue(FileManager.default.fileExists(atPath: capture.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    XCTAssertEqual(
      try Data(contentsOf: root.appendingPathComponent("pending-capture.json")), record)
  }

}
