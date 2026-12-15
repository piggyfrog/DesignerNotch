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
  @MainActor func testQueueCapacityAndBatchLimitGiveDifferentActionsBeforeReadingAnyPayload() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root)
    let generation = model.beginImports(count: 24)
    _ = model.beginImports(count: 23)
    let counter = PayloadReadCounter()
    XCTAssertTrue(model.canBeginImports(count: 1))
    XCTAssertFalse(WorkbenchDropReceiver.accept([provider(counter), provider(counter)], model: model))
    XCTAssertEqual(model.error, "当前还可导入 1 项，请分批导入或稍后重试")
    _ = model.beginImports(count: 1)
    XCTAssertFalse(WorkbenchDropReceiver.accept([provider(counter)], model: model))
    XCTAssertEqual(model.error, "导入队列已满，请稍后重试")
    XCTAssertEqual(counter.count, 0)
    XCTAssertEqual(model.pendingImports, 48)
    let url = try XCTUnwrap(URL(string: "https://example.invalid/sample"))
    XCTAssertFalse(model.saveWebImage(url))
    XCTAssertFalse(model.saveWebVideo(url))
    XCTAssertTrue(model.webImageImports.isEmpty)
    XCTAssertTrue(model.webVideoImports.isEmpty)
    XCTAssertEqual(model.pendingImports, 48)
    model.completeImport(generation) {}
    XCTAssertNil(model.webImportUnavailableReason(video: false))
    XCTAssertNil(model.webImportUnavailableReason(video: true))
    model.cancelPendingImports()
    XCTAssertEqual(model.pendingImports, 0)
  }

  @MainActor func testWebImportExplainsBusyKindAndReadOnlyOrInvalidInputWithoutStartingADownload() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root)
    let url = try XCTUnwrap(URL(string: "https://example.invalid/sample"))
    model.webImageImports[UUID()] = Task {}
    XCTAssertFalse(model.saveWebImage(url))
    XCTAssertEqual(model.error, "正在从网址导入图片")
    XCTAssertNil(model.webImportUnavailableReason(video: true))
    model.webVideoImports[UUID()] = Task {}
    XCTAssertFalse(model.saveWebVideo(url))
    XCTAssertEqual(model.error, "正在从网址导入视频")
    model.cancelPendingImports()
    XCTAssertFalse(model.saveWebVideo(root))
    XCTAssertFalse(model.saveWebImage(root))
    XCTAssertEqual(model.pendingImports, 0)
    XCTAssertTrue(model.webImageImports.isEmpty)
    XCTAssertTrue(model.webVideoImports.isEmpty)
    let readOnly = WorkbenchModel(root: root, storageWritable: false)
    XCTAssertFalse(readOnly.saveWebImage(url))
    XCTAssertFalse(readOnly.saveWebVideo(url))
    XCTAssertEqual(readOnly.error, "资料库不可写")
    XCTAssertEqual(readOnly.pendingImports, 0)
  }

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
