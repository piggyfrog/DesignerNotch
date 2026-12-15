import AppKit
import UniformTypeIdentifiers
import XCTest

@testable import WorkbenchKit

final class ImportRecoveryTests: XCTestCase {
  private func fixture(_ root: URL) throws -> URL {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("TEST-original.png")
    try TestRaster.writePNG(to: file)
    return file
  }
  @MainActor func testFailedImageDropIsRecoverableAfterRestart() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = try fixture(root)
    let bytes = try Data(contentsOf: file)
    let state = root.appendingPathComponent("state")
    let model = WorkbenchModel(root: state)
    let manifest = state.appendingPathComponent("Shelf/shelf.json")
    try FileManager.default.createDirectory(at: manifest, withIntermediateDirectories: true)
    let provider = NSItemProvider()
    provider.registerFileRepresentation(
      forTypeIdentifier: UTType.png.identifier, fileOptions: [], visibility: .all
    ) { done in
      done(file, false, nil)
      return nil
    }
    XCTAssertTrue(WorkbenchDropReceiver.accept([provider], model: model))
    for _ in 0..<200 {
      if model.pendingImports == 0 { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(model.pendingImports, 0)
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertEqual(model.recoveryItems.count, 1)
    XCTAssertEqual(try Data(contentsOf: file), bytes)
    try FileManager.default.removeItem(at: manifest)
    let reopened = WorkbenchModel(root: state)
    let recovery = try XCTUnwrap(reopened.recoveryItems.first)
    XCTAssertTrue(reopened.retryRecovery(recovery))
    XCTAssertEqual(reopened.items.count, 1)
    XCTAssertEqual(reopened.items.first?.recoveryID, recovery.id)
    XCTAssertTrue(reopened.recoveryItems.isEmpty)
    XCTAssertTrue(WorkbenchModel(root: state).recoveryItems.isEmpty)
    XCTAssertEqual(try Data(contentsOf: file), bytes)
  }
  @MainActor func testInterruptedRecoveryCleanupDoesNotDuplicateCommittedShelfItem() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = try fixture(root)
    let state = root.appendingPathComponent("state")
    let model = WorkbenchModel(root: state)
    XCTAssertTrue(model.retainFailedTransfer(file))
    let item = try XCTUnwrap(model.recoveryItems.first)
    let manifest = state.appendingPathComponent("Recovery/shelf.json")
    let backup = root.appendingPathComponent("TEST-backup.json")
    try FileManager.default.moveItem(at: manifest, to: backup)
    try FileManager.default.createDirectory(at: manifest, withIntermediateDirectories: true)
    XCTAssertFalse(model.retryRecovery(item))
    XCTAssertEqual(model.items.count, 1)
    XCTAssertEqual(model.recoveryItems.count, 1)
    try FileManager.default.removeItem(at: manifest)
    try FileManager.default.moveItem(at: backup, to: manifest)
    let reopened = WorkbenchModel(root: state)
    XCTAssertTrue(reopened.retryRecovery(try XCTUnwrap(reopened.recoveryItems.first)))
    XCTAssertEqual(reopened.items.count, 1)
    XCTAssertTrue(reopened.recoveryItems.isEmpty)
  }
  @MainActor func testRecoveryNeverDiscardsOriginalWhenCommittedCopyWasChanged() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = try fixture(root)
    let state = root.appendingPathComponent("state")
    let model = WorkbenchModel(root: state)
    XCTAssertTrue(model.retainFailedTransfer(file))
    let item = try XCTUnwrap(model.recoveryItems.first)
    let manifest = state.appendingPathComponent("Recovery/shelf.json")
    let backup = root.appendingPathComponent("TEST-backup.json")
    try FileManager.default.moveItem(at: manifest, to: backup)
    try FileManager.default.createDirectory(at: manifest, withIntermediateDirectories: true)
    XCTAssertFalse(model.retryRecovery(item))
    let committed = try XCTUnwrap(model.items.first.flatMap { model.url(for: $0) })
    try Data("TEST edited copy".utf8).write(to: committed)
    try FileManager.default.removeItem(at: manifest)
    try FileManager.default.moveItem(at: backup, to: manifest)
    let reopened = WorkbenchModel(root: state)
    XCTAssertFalse(reopened.retryRecovery(try XCTUnwrap(reopened.recoveryItems.first)))
    XCTAssertEqual(reopened.items.count, 1)
    XCTAssertEqual(reopened.recoveryItems.count, 1)
    XCTAssertEqual(try Data(contentsOf: committed), Data("TEST edited copy".utf8))
    XCTAssertEqual(
      try Data(contentsOf: try XCTUnwrap(reopened.recoveryFile(item))), try Data(contentsOf: file))
  }
  @MainActor func testRecoveryCapClearAndReadOnlyKeepOriginals() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = try fixture(root)
    let bytes = try Data(contentsOf: file)
    let state = root.appendingPathComponent("state")
    let model = WorkbenchModel(root: state)
    for _ in 0..<8 { XCTAssertTrue(model.retainFailedTransfer(file)) }
    XCTAssertFalse(model.retainFailedTransfer(file))
    XCTAssertEqual(model.recoveryItems.count, 8)
    XCTAssertTrue(model.importFile(file))
    model.clear()
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertEqual(model.recoveryItems.count, 8)
    let readonly = WorkbenchModel(root: state, storageWritable: false)
    let item = try XCTUnwrap(readonly.recoveryItems.first)
    XCTAssertNotNil(readonly.recoveryFile(item))
    XCTAssertTrue(readonly.recoveryWriteUnavailableReason?.contains("不可写") == true)
    XCTAssertFalse(readonly.retryRecovery(item))
    XCTAssertFalse(readonly.retainFailedTransfer(file))
    let target = root.appendingPathComponent("TEST-not-created.png")
    XCTAssertFalse(readonly.saveRecovery(item, to: target))
    XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    XCTAssertEqual(WorkbenchModel(root: state).recoveryItems.count, 8)
    XCTAssertEqual(try Data(contentsOf: file), bytes)
  }
  @MainActor func testRecoverySaveDoesNotOverwriteAndKeepsDestinationOnSuccess() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = try fixture(root)
    let bytes = try Data(contentsOf: file)
    let state = root.appendingPathComponent("state")
    let model = WorkbenchModel(root: state)
    XCTAssertTrue(model.retainFailedTransfer(file))
    let item = try XCTUnwrap(model.recoveryItems.first)
    let existing = root.appendingPathComponent("TEST-existing.png")
    try Data("existing content".utf8).write(to: existing)
    XCTAssertFalse(model.saveRecovery(item, to: existing))
    XCTAssertEqual(try Data(contentsOf: existing), Data("existing content".utf8))
    XCTAssertFalse(
      model.saveRecovery(item, to: state.appendingPathComponent("Shelf/TEST-invalid.png")))
    let destination = root.appendingPathComponent("TEST-recovered.png")
    XCTAssertTrue(model.saveRecovery(item, to: destination))
    XCTAssertTrue(model.recoveryItems.isEmpty)
    XCTAssertEqual(try Data(contentsOf: destination), bytes)
    XCTAssertEqual(try Data(contentsOf: file), bytes)
  }
  @MainActor func testMissingRecoveryOrDamagedManifestIsNotSilentlyPrunedOrOverwritten() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = try fixture(root)
    let state = root.appendingPathComponent("state")
    let model = WorkbenchModel(root: state)
    XCTAssertTrue(model.retainFailedTransfer(file))
    let item = try XCTUnwrap(model.recoveryItems.first)
    try FileManager.default.removeItem(at: try XCTUnwrap(model.recoveryFile(item)))
    let reopened = WorkbenchModel(root: state)
    XCTAssertEqual(reopened.recoveryItems.count, 1)
    XCTAssertNil(reopened.recoveryFile(item))
    XCTAssertFalse(reopened.retryRecovery(item))
    let manifest = state.appendingPathComponent("Recovery/shelf.json")
    let broken = Data("corrupt metadata".utf8)
    try broken.write(to: manifest)
    let damaged = WorkbenchModel(root: state)
    XCTAssertFalse(damaged.retainFailedTransfer(file))
    XCTAssertTrue(damaged.importFile(file))
    XCTAssertEqual(try Data(contentsOf: manifest), broken)
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
  }
  @MainActor func testPromisedImagesSurviveFailedShelfCommitAndBatchCleanup() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let stage = root.appendingPathComponent("stage")
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
    let first = stage.appendingPathComponent("TEST-first.png")
    let second = stage.appendingPathComponent("TEST-second.png")
    try TestRaster.writePNG(to: first)
    try TestRaster.writePNG(to: second)
    let state = root.appendingPathComponent("state")
    let model = WorkbenchModel(root: state)
    try FileManager.default.createDirectory(
      at: state.appendingPathComponent("Shelf/shelf.json"), withIntermediateDirectories: true)
    let batch = PromisedFileBatch(
      folder: stage, model: model, generation: model.beginImports(count: 2), expected: 2)
    batch.receive(first, failed: false)
    XCTAssertEqual(model.recoveryItems.count, 1)
    XCTAssertTrue(FileManager.default.fileExists(atPath: stage.path))
    batch.receive(second, failed: false)
    XCTAssertEqual(model.recoveryItems.count, 2)
    XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
    let reopened = WorkbenchModel(root: state)
    XCTAssertEqual(reopened.recoveryItems.count, 2)
    XCTAssertTrue(reopened.recoveryItems.allSatisfy { reopened.recoveryFile($0) != nil })
  }

}
