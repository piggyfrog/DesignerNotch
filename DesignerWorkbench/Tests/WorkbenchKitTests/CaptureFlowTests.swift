import XCTest

@testable import WorkbenchKit

@MainActor final class MockCapture: ScreenCapturing {
  var calls = 0
  var destination: URL?
  var callback: (@MainActor (CaptureOutcome) -> Void)?
  func capture(to destination: URL, completion: @escaping @MainActor (CaptureOutcome) -> Void) {
    calls += 1
    self.destination = destination
    callback = completion
  }
  func cancel() {
    callback?(.cancelled)
    callback = nil
  }
  func finish(_ result: CaptureOutcome) {
    let done = callback
    callback = nil
    done?(result)
  }
}
final class CaptureFlowTests: XCTestCase {
  @MainActor func testSessionShowsPendingScreenshotUntilRecoveryIsSaved() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let original = files.temporaryDirectory.appendingPathComponent("designer-island-\(UUID().uuidString).png")
    defer {
      try? files.removeItem(at: original)
      try? files.removeItem(at: root)
    }
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    try TestRaster.writePNG(to: original)
    try JSONEncoder().encode(original).write(to: root.appendingPathComponent("pending-capture.json"))
    let session = WorkbenchSession(root: root)
    defer { session.shutdown() }
    XCTAssertEqual(session.screenshotAction, .recovery)
    XCTAssertEqual(session.model.screenshotAction, session.screenshotAction)
    XCTAssertNil(session.model.recoveryWriteUnavailableReason)
    session.model.libraryOperationActive = true
    XCTAssertTrue(session.model.recoveryWriteUnavailableReason?.contains("进行中") == true)
    session.model.libraryOperationActive = false
    XCTAssertNil(session.model.recoveryWriteUnavailableReason)
    XCTAssertTrue(session.model.saveRecoveredCapture(to: root.appendingPathComponent("recovered.png")))
    XCTAssertEqual(session.screenshotAction, .capture)
    XCTAssertEqual(session.model.screenshotAction, session.screenshotAction)
  }

  @MainActor func testMissingRecoveryFileClearsTheStaleActionAndOnlyItsOwnRecord() throws {
    let files = FileManager.default
    for replaced in [false, true] {
      let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      let original = files.temporaryDirectory.appendingPathComponent("designer-island-\(UUID().uuidString).png")
      defer {
        try? files.removeItem(at: original)
        try? files.removeItem(at: root)
      }
      try files.createDirectory(at: root, withIntermediateDirectories: true)
      try TestRaster.writePNG(to: original)
      let record = root.appendingPathComponent("pending-capture.json")
      try JSONEncoder().encode(original).write(to: record)
      let capture = MockCapture()
      let model = WorkbenchModel(root: root, captureService: capture)
      XCTAssertEqual(model.screenshotAction, .recovery)
      model.captureNotice = "请在退出前另存截图。"
      model.screenshot(revealShelf: false)
      XCTAssertEqual(capture.calls, 0)
      XCTAssertEqual(model.captureFeedback?.message, "请在退出前另存截图。")
      try files.removeItem(at: original)
      let other = Data("Different record".utf8)
      if replaced { try other.write(to: record) }
      let destination = root.appendingPathComponent("recovered.png")
      XCTAssertFalse(model.saveRecoveredCapture(to: destination))
      XCTAssertFalse(files.fileExists(atPath: destination.path))
      XCTAssertNil(model.captureFeedback)
      XCTAssertEqual(model.screenshotAction, .capture)
      XCTAssertEqual(model.captureNotice, "待另存的截图已失效。")
      XCTAssertEqual(try? Data(contentsOf: record), replaced ? other : nil)
    }
  }

  func testNativeSelectorStatusDistinguishesCancellationAndErrors() {
    XCTAssertEqual(
      SystemScreenshotCapture.outcome(status: 0, exited: true, bytes: nil, diagnostic: ""),
      .cancelled)
    XCTAssertEqual(
      SystemScreenshotCapture.outcome(status: 1, exited: true, bytes: nil, diagnostic: ""),
      .cancelled)
    XCTAssertEqual(
      SystemScreenshotCapture.outcome(
        status: 1, exited: true, bytes: nil, diagnostic: "could not create image from rect"),
      .failed)
    XCTAssertEqual(
      SystemScreenshotCapture.outcome(
        status: 1, exited: true, bytes: nil, diagnostic: "Screen recording permission required"),
      .permissionRequired)
    XCTAssertEqual(
      SystemScreenshotCapture.outcome(status: 0, exited: true, bytes: 0, diagnostic: ""),
      .failed)
    XCTAssertEqual(
      SystemScreenshotCapture.outcome(status: 0, exited: true, bytes: 448, diagnostic: ""),
      .saved)
    XCTAssertEqual(
      SystemScreenshotCapture.outcome(status: 15, exited: false, bytes: nil, diagnostic: ""),
      .failed)
  }

  @MainActor func testToolbarPermissionFailureCanBeSeenWithoutOpeningGallery() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(
      root: root, captureService: SystemScreenshotCapture(permission: { false }))
    model.selectedTab = 4
    model.screenshot(revealShelf: false)
    XCTAssertFalse(model.capturing)
    XCTAssertEqual(model.captureFeedback?.kind, .permission)
    XCTAssertEqual(model.selectedTab, 4)
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertNil(model.error)
  }

  @MainActor func testExplicitPermissionRequestReturnsPreflightAndSkipsAnAlreadyGrantedPrompt() {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    var allowed = false
    var requests = 0
    let permission = ScreenshotPermission(
      preflight: { allowed },
      request: {
        requests += 1
        return true
      })
    let model = WorkbenchModel(root: root, capturePermission: permission)
    model.selectedTab = 4
    model.screenshot(revealShelf: false)
    XCTAssertEqual(requests, 0)
    XCTAssertTrue(model.capturePermissionRequired)
    XCTAssertEqual(model.captureFeedback?.kind, .permission)

    // A response from the request is not enough if this process still fails preflight.
    XCTAssertFalse(model.requestCapturePermission())
    XCTAssertEqual(requests, 1)
    XCTAssertTrue(model.capturePermissionRequired)
    XCTAssertEqual(model.captureNotice, ScreenshotFeedback.permissionGuidance)
    XCTAssertEqual(model.selectedTab, 4)
    XCTAssertTrue(model.items.isEmpty)

    allowed = true
    XCTAssertTrue(model.requestCapturePermission())
    XCTAssertEqual(requests, 1)
    XCTAssertFalse(model.capturePermissionRequired)
    XCTAssertNil(model.captureFeedback)
  }

  @MainActor func testExplicitPermissionRequestRechecksPreflightAfterTheRequest() {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    var allowed = false
    let permission = ScreenshotPermission(
      preflight: { allowed },
      request: {
        allowed = true
        return true
      })
    let model = WorkbenchModel(root: root, capturePermission: permission)
    XCTAssertTrue(model.requestCapturePermission())
    XCTAssertFalse(model.capturePermissionRequired)
    XCTAssertFalse(model.capturing)
  }

  @MainActor func testToolbarScreenshotKeepsCapturePossibleAfterNativeFailure() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let capture = MockCapture()
    let model = WorkbenchModel(root: root, captureService: capture)
    model.selectedTab = 4
    model.screenshot(revealShelf: false)
    capture.finish(.failed)
    XCTAssertEqual(model.captureFeedback?.kind, .failure)
    XCTAssertNil(model.error)
    model.screenshot(revealShelf: false)
    XCTAssertEqual(capture.calls, 2)
    let temp = try XCTUnwrap(capture.destination)
    try TestRaster.writePNG(to: temp)
    capture.finish(.saved)
    XCTAssertNil(model.captureFeedback)
    XCTAssertEqual(model.selectedTab, 4)
    XCTAssertEqual(model.items.count, 1)
  }

  @MainActor func testCapturedFileCopiedAndTemporaryDeleted() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let capture = MockCapture()
    let model = WorkbenchModel(root: root, captureService: capture)
    model.screenshot()
    model.screenshot()
    XCTAssertEqual(capture.calls, 1)
    let temp = try XCTUnwrap(capture.destination)
    try TestRaster.writePNG(to: temp)
    capture.finish(.saved)
    XCTAssertFalse(model.capturing)
    XCTAssertEqual(model.items.count, 1)
    XCTAssertEqual(model.latestCaptureItem?.id, model.items.first?.id)
    XCTAssertTrue(model.pinnedImages.isEmpty)
    model.pinLatestCapture()
    XCTAssertEqual(model.pinnedImages.map(\.id), model.items.map(\.id))
    XCTAssertTrue(model.recentColors.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: temp.path))
    XCTAssertNotNil(model.url(for: try XCTUnwrap(model.items.first)))
    XCTAssertEqual(WorkbenchModel(root: root).items.count, 1)
  }
  @MainActor func testScreenshotPinFollowsTheReceiptEvenWhenTheFileWasImportedEarlier() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let capture = MockCapture()
    let model = WorkbenchModel(root: root, captureService: capture)
    let original = root.appendingPathComponent("original.png")
    try TestRaster.writePNG(to: original)
    let existing = try XCTUnwrap(model.saveImportedFile(original))
    XCTAssertNil(model.latestCaptureID)

    model.screenshot(revealShelf: false)
    try Data(contentsOf: original).write(to: XCTUnwrap(capture.destination))
    capture.finish(.saved)
    XCTAssertTrue(try XCTUnwrap(model.imageSaveReceipt).wasDuplicate)
    XCTAssertEqual(model.latestCaptureItem?.id, existing.item.id)
    XCTAssertNil(model.captureNotice)
    XCTAssertTrue(model.pinnedImages.isEmpty)
    model.pinLatestCapture()
    model.pinLatestCapture()
    XCTAssertEqual(model.pinnedImages.map(\.id), [existing.item.id])
    XCTAssertTrue(model.unpin(existing.item.id))

    _ = try XCTUnwrap(model.saveImportedFile(original))
    XCTAssertNil(model.latestCaptureID)
    model.pinLatestCapture()
    XCTAssertTrue(model.pinnedImages.isEmpty)
    XCTAssertEqual(model.items.count, 1)
  }

  @MainActor func testToolbarCaptureSavesInLibraryWithoutChangingTab() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let capture = MockCapture()
    let model = WorkbenchModel(root: root, captureService: capture)
    model.selectedTab = 4

    model.screenshot(revealShelf: false)
    capture.finish(.cancelled)
    XCTAssertEqual(model.selectedTab, 4)
    XCTAssertTrue(model.items.isEmpty)

    model.screenshot(revealShelf: false)
    let temp = try XCTUnwrap(capture.destination)
    try TestRaster.writePNG(to: temp)
    capture.finish(.saved)
    XCTAssertEqual(model.selectedTab, 4)
    XCTAssertEqual(model.items.count, 1)
    XCTAssertFalse(model.capturing)
    XCTAssertNotNil(model.latestCaptureID)
    model.screenshot(revealShelf: false)
    capture.finish(.cancelled)
    XCTAssertNil(model.latestCaptureID)
    XCTAssertNil(model.imageSaveReceipt)
    model.pinLatestCapture()
    XCTAssertTrue(model.pinnedImages.isEmpty)
  }
  @MainActor func testCancelledCaptureRejectsLateFileAndDuplicateCompletion() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let capture = MockCapture()
    let model = WorkbenchModel(root: root, captureService: capture)
    model.screenshot()
    let temp = try XCTUnwrap(capture.destination)
    let late = capture.callback
    model.cancelCapture()
    try TestRaster.writePNG(to: temp)
    late?(.saved)
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertNil(model.latestCaptureID)
    XCTAssertFalse(FileManager.default.fileExists(atPath: temp.path))
    model.screenshot()
    let valid = try XCTUnwrap(capture.destination)
    let duplicate = capture.callback
    try TestRaster.writePNG(to: valid)
    duplicate?(.saved)
    duplicate?(.saved)
    XCTAssertEqual(model.items.count, 1)
    XCTAssertFalse(model.capturing)
  }
  @MainActor func testCancellationAndPermissionDoNotCreatePhantomItems() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let capture = MockCapture()
    let model = WorkbenchModel(root: root, captureService: capture)
    model.screenshot()
    capture.finish(.cancelled)
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertNil(model.error)
    XCTAssertFalse(model.capturing)
    model.screenshot()
    capture.finish(.permissionRequired)
    XCTAssertTrue(model.capturePermissionRequired)
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertFalse(model.capturing)
  }
  @MainActor func testReadOnlyInstanceCannotCaptureOrChangeShelf() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let capture = MockCapture()
    let model = WorkbenchModel(root: root, storageWritable: false, captureService: capture)
    model.screenshot()
    model.addText("must not persist")
    XCTAssertEqual(capture.calls, 0)
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertNotNil(model.error)
  }
  @MainActor func testInvalidCaptureNeverCreatesAnItem() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let capture = MockCapture()
    let model = WorkbenchModel(root: root, captureService: capture)
    model.screenshot()
    let temp = try XCTUnwrap(capture.destination)
    try Data().write(to: temp)
    capture.finish(.saved)
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertNotNil(model.error)
    XCTAssertFalse(FileManager.default.fileExists(atPath: temp.path))
  }
  @MainActor func testValidCaptureIsRecoverableWhenStoreIsCorrupt() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let shelf = root.appendingPathComponent("Shelf")
    try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
    let capture = MockCapture()
    let model = WorkbenchModel(root: root, captureService: capture)
    model.screenshot()
    let temp = try XCTUnwrap(capture.destination)
    defer { try? FileManager.default.removeItem(at: temp) }
    try TestRaster.writePNG(to: temp)
    // A metadata quota failure is induced by making the manifest path a directory.
    try FileManager.default.createDirectory(
      at: shelf.appendingPathComponent("shelf.json"), withIntermediateDirectories: true)
    let duplicate = capture.callback
    capture.finish(.saved)
    let preservedBytes = try Data(contentsOf: temp)
    duplicate?(.saved)
    XCTAssertEqual(try Data(contentsOf: temp), preservedBytes)
    XCTAssertNotNil(model.recoveryCaptureURL)
    XCTAssertTrue(FileManager.default.fileExists(atPath: temp.path))
    XCTAssertTrue(model.items.isEmpty)
    model.screenshot()
    XCTAssertEqual(capture.calls, 1)
    XCTAssertEqual(WorkbenchModel(root: root).recoveryCaptureURL, temp)
  }

  @MainActor func testToolbarRecoveryPreservesOutputOnSaveConflictAndAllowsRetry() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? files.removeItem(at: root) }
    let capture = MockCapture()
    let model = WorkbenchModel(root: root, captureService: capture)
    model.selectedTab = 4
    model.screenshot(revealShelf: false)
    let temporary = try XCTUnwrap(capture.destination)
    defer { try? files.removeItem(at: temporary) }
    try TestRaster.writePNG(to: temporary)
    let capturedBytes = try Data(contentsOf: temporary)
    let invalidManifest = root.appendingPathComponent("Shelf/shelf.json")
    try files.createDirectory(at: invalidManifest, withIntermediateDirectories: true)
    capture.finish(.saved)

    XCTAssertEqual(model.captureFeedback?.kind, .recovery)
    XCTAssertEqual(model.selectedTab, 4)
    XCTAssertNil(model.error)
    XCTAssertTrue(model.items.isEmpty)

    let occupiedDestination = root.appendingPathComponent("already-saved.png")
    let existingBytes = Data("Existing file".utf8)
    try existingBytes.write(to: occupiedDestination)
    model.captureFeedback = nil  // The native toolbar alert dismisses before opening Save As.
    XCTAssertFalse(model.saveRecoveredCapture(to: occupiedDestination, revealShelf: false))
    XCTAssertEqual(model.captureFeedback?.kind, .recovery)
    XCTAssertNil(model.error)
    XCTAssertEqual(try Data(contentsOf: occupiedDestination), existingBytes)
    XCTAssertEqual(try Data(contentsOf: temporary), capturedBytes)
    XCTAssertEqual(model.recoveryCaptureURL, temporary)
    XCTAssertEqual(model.screenshotAction, .recovery)
    model.screenshot(revealShelf: false)
    XCTAssertEqual(model.captureFeedback?.kind, .recovery)
    XCTAssertEqual(capture.calls, 1)

    let destination = root.appendingPathComponent("recovered.png")
    model.captureFeedback = nil
    XCTAssertTrue(model.saveRecoveredCapture(to: destination, revealShelf: false))
    XCTAssertEqual(try Data(contentsOf: destination), capturedBytes)
    XCTAssertNil(model.recoveryCaptureURL)
    XCTAssertFalse(files.fileExists(atPath: temporary.path))
    XCTAssertFalse(files.fileExists(atPath: root.appendingPathComponent("pending-capture.json").path))

    try files.removeItem(at: invalidManifest)
    model.screenshot(revealShelf: false)
    XCTAssertEqual(capture.calls, 2)
    let newTemporary = try XCTUnwrap(capture.destination)
    defer { try? files.removeItem(at: newTemporary) }
    try TestRaster.writePNG(to: newTemporary)
    capture.finish(.saved)
    XCTAssertEqual(model.selectedTab, 4)
    XCTAssertEqual(model.items.count, 1)
    XCTAssertNil(model.captureFeedback)
    XCTAssertNil(model.error)
  }

  @MainActor func testInvalidRecoveryRecordIsVisibleAndCannotBeOverwrittenByAnotherCapture() throws
  {
    for record in [
      Data("broken json".utf8), try JSONEncoder().encode(URL(fileURLWithPath: "/missing.png")),
    ] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      let file = root.appendingPathComponent("pending-capture.json")
      try record.write(to: file)
      let capture = MockCapture()
      let model = WorkbenchModel(root: root, captureService: capture)
      XCTAssertNotNil(model.captureNotice)
      XCTAssertEqual(model.screenshotAction, .blocked)
      model.screenshot()
      XCTAssertEqual(capture.calls, 0)
      XCTAssertEqual(try Data(contentsOf: file), record)
      XCTAssertTrue(model.items.isEmpty)
    }
  }

}
