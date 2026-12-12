import AppKit
import UniformTypeIdentifiers
import XCTest

@testable import WorkbenchKit

private final class PayloadReadCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0
  func read() { lock.withLock { value += 1 } }
  var count: Int { lock.withLock { value } }
}
final class TransferBoundaryTests: XCTestCase {
  private func provider(_ counter: PayloadReadCounter) -> NSItemProvider {
    let provider = NSItemProvider()
    provider.registerDataRepresentation(
      forTypeIdentifier: UTType.utf8PlainText.identifier, visibility: .all
    ) { done in
      counter.read()
      done(Data("TEST".utf8), nil)
      return nil
    }
    return provider
  }
  @MainActor func testOversizedBatchIsRejectedBeforeLoadingPayloads() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root)
    let counter = PayloadReadCounter()
    XCTAssertFalse(
      WorkbenchDropReceiver.accept((0..<25).map { _ in provider(counter) }, model: model))
    XCTAssertEqual(counter.count, 0)
    XCTAssertEqual(model.pendingImports, 0)
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertTrue(model.error?.contains("24") == true)
  }
  @MainActor func testReadOnlyDropDoesNotAskSourceForItsContents() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root, storageWritable: false)
    let counter = PayloadReadCounter()
    XCTAssertFalse(WorkbenchDropReceiver.accept([provider(counter)], model: model))
    XCTAssertEqual(counter.count, 0)
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
  }
  @MainActor func testPendingLimitAndCancelPreserveSavedItemsAndAllowNewImports() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root)
    XCTAssertTrue(model.addText("TEST saved before cancel"))
    let old = model.beginImports(count: 24)
    _ = model.beginImports(count: 24)
    let token = model.importCancellation
    let counter = PayloadReadCounter()
    XCTAssertFalse(WorkbenchDropReceiver.accept([provider(counter)], model: model))
    XCTAssertEqual(counter.count, 0)
    model.cancelPendingImports()
    XCTAssertTrue(token.isCancelled)
    XCTAssertEqual(model.pendingImports, 0)
    model.completeImport(old) { model.addText("must not return") }
    XCTAssertEqual(model.items.count, 1)
    XCTAssertTrue(
      WorkbenchDropReceiver.accept(
        [NSItemProvider(object: "TEST new import" as NSString)], model: model))
    for _ in 0..<100 {
      if model.pendingImports == 0 { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(model.items.count, 2)
    XCTAssertEqual(model.items.first?.text, "TEST new import")
  }
  @MainActor func testOversizedTextDoesNotCreateShelfOrRecoveryItems() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root)
    XCTAssertTrue(
      WorkbenchDropReceiver.accept(
        [NSItemProvider(object: String(repeating: "a", count: 100_001) as NSString)], model: model))
    for _ in 0..<100 {
      if model.pendingImports == 0 { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(model.pendingImports, 0)
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertTrue(model.recoveryItems.isEmpty)
    XCTAssertNotNil(model.error)
  }
  func testCancelledCopyWaitingForSlotCanExitWithoutAcquiringIt() async throws {
    let token = ImportCancellation()
    let semaphore = DispatchSemaphore(value: 0)
    let waiting = Task.detached { ImageTransferStage.acquire(token, slots: semaphore) }
    token.cancel()
    let acquired = await waiting.value
    XCTAssertFalse(acquired)
  }
}
