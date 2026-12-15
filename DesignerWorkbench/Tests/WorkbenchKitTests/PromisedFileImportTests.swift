import AppKit
import UniformTypeIdentifiers
import XCTest

@testable import WorkbenchKit

private final class TestPromiseWriter: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable
{
  let bytes: Data
  init(_ bytes: Data) { self.bytes = bytes }
  func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String)
    -> String
  { "TEST-promised.png" }
  func filePromiseProvider(
    _ provider: NSFilePromiseProvider, writePromiseTo url: URL,
    completionHandler: @escaping ((any Error)?) -> Void
  ) {
    do {
      try bytes.write(to: url)
      completionHandler(nil)
    } catch { completionHandler(error) }
  }
}

final class PromisedFileImportTests: XCTestCase {
  @MainActor func testCancellingUnfinishedDropsKeepsSavedImagesAndIgnoresLateCallbacks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let stage = root.appendingPathComponent("stage")
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    let batch = PromisedFileBatch(folder: stage, model: model, generation: model.beginImports(count: 2),
      expected: 2)
    let first = stage.appendingPathComponent("first.png")
    try TestRaster.writePNG(to: first)
    let original = try Data(contentsOf: first)
    batch.receive(first, failed: false)
    let saved = try XCTUnwrap(model.items.first)
    XCTAssertEqual(model.pendingImports, 1)
    XCTAssertEqual(model.imageSaveReceipt?.itemID, saved.id)
    XCTAssertNil(model.shelfNotice)
    model.cancelPendingImports()
    XCTAssertEqual(model.pendingImports, 0)
    XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(model.url(for: saved))), original)

    let nextStage = root.appendingPathComponent("next")
    try FileManager.default.createDirectory(at: nextStage, withIntermediateDirectories: true)
    let next = PromisedFileBatch(folder: nextStage, model: model, generation: model.beginImports(count: 1),
      expected: 1)
    batch.receive(stage.appendingPathComponent("late.png"), failed: true)
    XCTAssertEqual(model.pendingImports, 1)
    XCTAssertEqual(model.items, [saved])
    XCTAssertNil(model.error)
    let other = nextStage.appendingPathComponent("sample.txt")
    try Data("example".utf8).write(to: other)
    next.receive(other, failed: false)
    XCTAssertEqual(model.pendingImports, 0)
    XCTAssertEqual(model.items.count, 2)
    XCTAssertNil(model.imageSaveReceipt)
    XCTAssertEqual(model.shelfNotice, "文件已导入。")
  }

  @MainActor func testMultipleCallbacksKeepStageUntilAllFilesAndIgnoreDuplicates() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let stage = root.appendingPathComponent("stage")
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    let generation = model.beginImports(count: 2)
    let batch = PromisedFileBatch(folder: stage, model: model, generation: generation, expected: 2)
    let first = stage.appendingPathComponent("TEST-first.png")
    let second = stage.appendingPathComponent("TEST-second.png")
    try TestRaster.writePNG(to: first)
    try TestRaster.writePNG(to: second, variant: 1)
    batch.receive(first, failed: false)
    XCTAssertEqual(model.items.count, 1)
    XCTAssertEqual(model.pendingImports, 1)
    XCTAssertTrue(FileManager.default.fileExists(atPath: stage.path))
    batch.receive(first, failed: false)
    XCTAssertEqual(model.items.count, 1)
    batch.receive(second, failed: false)
    XCTAssertEqual(model.items.count, 2)
    XCTAssertEqual(model.pendingImports, 0)
    XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
    XCTAssertTrue(model.items.allSatisfy { model.url(for: $0) != nil })
  }
  @MainActor func testOutsideOrLinkedFilesNeverDeleteExternalTarget() throws {
    for linked in [false, true] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      let stage = root.appendingPathComponent("stage")
      try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
      let original = root.appendingPathComponent("TEST-original.png")
      try TestRaster.writePNG(to: original)
      let before = try Data(contentsOf: original)
      let callback = linked ? stage.appendingPathComponent("link.png") : original
      if linked {
        try FileManager.default.createSymbolicLink(at: callback, withDestinationURL: original)
      }
      let model = WorkbenchModel(root: root.appendingPathComponent("state"))
      let batch = PromisedFileBatch(
        folder: stage, model: model, generation: model.beginImports(count: 1), expected: 1)
      batch.receive(callback, failed: false)
      XCTAssertTrue(model.items.isEmpty)
      XCTAssertEqual(model.pendingImports, 0)
      XCTAssertNotNil(model.error)
      XCTAssertEqual(try Data(contentsOf: original), before)
    }
  }
  @MainActor func testClearCancelsOldPromiseWithoutRemovingNewContent() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let stage = root.appendingPathComponent("stage")
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
    let file = stage.appendingPathComponent("TEST-late.png")
    try TestRaster.writePNG(to: file)
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    let batch = PromisedFileBatch(
      folder: stage, model: model, generation: model.beginImports(count: 1), expected: 1)
    model.clear()
    XCTAssertTrue(model.addText("TEST newly saved note"))
    batch.receive(file, failed: false)
    XCTAssertEqual(model.items.count, 1)
    XCTAssertEqual(model.items.first?.text, "TEST newly saved note")
    XCTAssertEqual(model.pendingImports, 0)
    XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
  }
  @MainActor func testTimeoutAndLateResultCannotReviveAbandonedImport() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let stage = root.appendingPathComponent("stage")
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    let batch = PromisedFileBatch(
      folder: stage, model: model, generation: model.beginImports(count: 1), expected: 1,
      timeout: 0.01)
    for _ in 0..<100 {
      if model.pendingImports == 0 { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(model.pendingImports, 0)
    XCTAssertTrue(model.error?.contains("超时") == true)
    XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
    let unrelated = root.appendingPathComponent("TEST-unrelated.png")
    try TestRaster.writePNG(to: unrelated)
    batch.receive(unrelated, failed: false)
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
    let late = stage.appendingPathComponent("TEST-late-result.png")
    try TestRaster.writePNG(to: late)
    batch.receive(late, failed: false)
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
  }
  @MainActor func testPromiseMetadataTakesPriorityAndReadOnlyNeverStartsReception() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let writer = TestPromiseWriter(Data("TEST promise content".utf8))
    let provider = NSFilePromiseProvider(fileType: UTType.png.identifier, delegate: writer)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    XCTAssertTrue(
      board.writeObjects([provider, URL(fileURLWithPath: "/tmp/TEST-file-url.png") as NSURL]))
    XCTAssertTrue(PromisedFileImport.canRead(board))
    let model = WorkbenchModel(root: root, storageWritable: false)
    XCTAssertFalse(PromisedFileImport.accept(board, model: model))
    XCTAssertEqual(model.pendingImports, 0)
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    board.setData(Data(UUID().uuidString.utf8), forType: .init(PinnedImageDrag.typeIdentifier))
    XCTAssertFalse(PromisedFileImport.canRead(board))
    withExtendedLifetime((provider, writer)) {}
  }
  @MainActor func testNormalShutdownCancelsOwnedStagesAndLateImport() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let stage = root.appendingPathComponent("stage")
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
    let file = stage.appendingPathComponent("TEST-pending.png")
    try TestRaster.writePNG(to: file)
    let session = WorkbenchSession(root: root.appendingPathComponent("state"))
    let batch = PromisedFileBatch(
      folder: stage, model: session.model, generation: session.model.beginImports(count: 1),
      expected: 1)
    session.shutdown()
    XCTAssertEqual(session.model.pendingImports, 0)
    XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
    batch.receive(file, failed: false)
    XCTAssertTrue(session.model.items.isEmpty)
  }

}
