import AppKit
import Combine
import IslandCore
import XCTest

@testable import WorkbenchKit

final class ClipboardLibraryFlowTests: XCTestCase {
  @MainActor func testNewClipboardOfferWaitsForValidatedDragAndPendingImageCancellation() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let originalBytes = try image(root)
    let original = root.appendingPathComponent("TEST-original.png")
    let otherOriginal = root.appendingPathComponent("TEST-other.png")
    try TestRaster.writePNG(to: otherOriginal, variant: 1)
    let otherBytes = try Data(contentsOf: otherOriginal)
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }

    func visibleAction() -> PinStripAccessoryMode {
      PinStripAccessoryPolicy.mode(
        dragIntent: model.activePinDrag?.intent,
        hasPendingClipboard: model.clipboardIntents.contains { $0.phase == .pending },
        pasteOffered: model.clipboardPasteOfferRevision != nil,
        stripVisible: true)
    }

    XCTAssertTrue(model.importDroppedFile(original, pinImage: true))
    let dragged = try XCTUnwrap(model.items.first)
    XCTAssertTrue(model.importDroppedFile(otherOriginal, pinImage: true))
    let other = try XCTUnwrap(model.items.first { $0.id != dragged.id })
    let originalShelfIDs: Set<UUID> = [dragged.id, other.id]

    model.pollClipboardMetadata(board)
    XCTAssertEqual(visibleAction(), .hidden)
    board.clearContents()
    XCTAssertTrue(board.setData(originalBytes, forType: .png))
    model.pollClipboardMetadata(board)
    let imageRevision = try XCTUnwrap(model.clipboardPasteOfferRevision)
    XCTAssertEqual(visibleAction(), .paste)
    XCTAssertTrue(model.clipboardItems.isEmpty)
    XCTAssertTrue(model.importClipboard(from: board))
    let imageRecord = try XCTUnwrap(model.clipboardItems.first)
    let pending = try XCTUnwrap(model.clipboardIntents.first)
    XCTAssertEqual(pending.clipboardID, imageRecord.id)
    XCTAssertEqual(model.clipboardIntents.count, 1)
    XCTAssertEqual(visibleAction(), .clipboardCancel)

    let drag = try XCTUnwrap(model.beginPinDrag(dragged.id, intent: .reference))
    XCTAssertEqual(visibleAction(), .dragTrash)
    board.clearContents()
    let incomingText = "TEST text copied during the image drag"
    XCTAssertTrue(board.setString(incomingText, forType: .string))
    model.pollClipboardMetadata(board)
    let textRevision = board.changeCount
    XCTAssertNotEqual(textRevision, imageRevision)
    XCTAssertEqual(model.clipboardPasteOfferRevision, textRevision)
    XCTAssertEqual(visibleAction(), .dragTrash)
    XCTAssertEqual(model.clipboardItems.map(\.id), [imageRecord.id])
    XCTAssertEqual(Set(model.items.map(\.id)), originalShelfIDs)

    XCTAssertEqual(model.pinDropAction(drag.payload, target: .trash), .unpin(dragged.id))
    XCTAssertTrue(model.completePinDrop(drag.payload, target: .trash))
    XCTAssertFalse(model.completePinDrop(drag.payload, target: .trash))
    XCTAssertEqual(visibleAction(), .clipboardCancel)
    XCTAssertEqual(Set(model.pinnedImages.map(\.id)), [other.id, imageRecord.id])
    XCTAssertEqual(model.clipboardIntents.map(\.id), [pending.id])
    XCTAssertEqual(model.clipboardPasteOfferRevision, textRevision)

    model.tickClipboard(now: pending.deadline.addingTimeInterval(-1))
    XCTAssertEqual(visibleAction(), .clipboardCancel)
    model.cancelClipboardPin(pending.id)
    model.tickClipboard(now: pending.deadline.addingTimeInterval(1))
    XCTAssertEqual(visibleAction(), .paste)
    XCTAssertEqual(model.pinnedImages.map(\.id), [other.id])
    XCTAssertTrue(model.clipboardIntents.isEmpty)
    XCTAssertEqual(model.clipboardItems.map(\.id), [imageRecord.id])
    XCTAssertEqual(Set(model.items.map(\.id)), originalShelfIDs)
    XCTAssertEqual(board.changeCount, textRevision)

    XCTAssertTrue(model.importClipboard(from: board))
    XCTAssertEqual(visibleAction(), .hidden)
    XCTAssertEqual(model.clipboardItems.count, 2)
    XCTAssertEqual(model.clipboardItems.compactMap(\.text), [incomingText])
    XCTAssertEqual(model.pinnedImages.map(\.id), [other.id])
    XCTAssertEqual(Set(model.items.map(\.id)), originalShelfIDs)
    for file in [original, try XCTUnwrap(model.url(for: dragged))] {
      XCTAssertEqual(try Data(contentsOf: file), originalBytes)
    }
    XCTAssertEqual(try Data(contentsOf: otherOriginal), otherBytes)
    let savedClipboardImage = try XCTUnwrap(model.url(for: imageRecord))
    XCTAssertEqual(
      try Data(contentsOf: savedClipboardImage), try ClipboardReader.normalizedImage(originalBytes))
  }

  @MainActor func testFreshClipboardOffersDoNotReadDataAndSuccessfulPasteConsumesOffer() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    var offers = [Int?]()
    let observation = model.$clipboardPasteOfferRevision.dropFirst().sink { offers.append($0) }
    defer { observation.cancel() }

    XCTAssertTrue(board.setString("Existing text", forType: .string))
    model.pollClipboardMetadata(board)
    XCTAssertTrue(model.clipboardPasteAvailable)
    XCTAssertNil(model.clipboardPasteOfferRevision)

    let provider = DeferredPasteboardText()
    let item = NSPasteboardItem()
    XCTAssertTrue(item.setDataProvider(provider, forTypes: [.string]))
    board.clearContents()
    XCTAssertTrue(board.writeObjects([item]))
    let revision = board.changeCount
    model.pollClipboardMetadata(board)
    model.pollClipboardMetadata(board)
    XCTAssertEqual(offers, [revision])
    XCTAssertEqual(provider.requests, 0)
    XCTAssertTrue(model.clipboardItems.isEmpty)

    XCTAssertTrue(model.importClipboard(from: board))
    XCTAssertEqual(model.clipboardItems.first?.text, DeferredPasteboardText.value)
    XCTAssertEqual(provider.requests, 1)
    model.pollClipboardMetadata(board)
    XCTAssertEqual(offers, [revision, nil])
    XCTAssertTrue(model.clipboardPasteAvailable)
  }

  @MainActor func testInternalCopiesRemainManuallyPasteableWithoutNewOffers() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    model.pollClipboardMetadata(board)

    board.clearContents()
    XCTAssertTrue(board.setString("External selection", forType: .string))
    model.pollClipboardMetadata(board)
    XCTAssertEqual(model.clipboardPasteOfferRevision, board.changeCount)

    XCTAssertTrue(ClipboardWriter.write("#2A2A2A", to: board))
    model.pollClipboardMetadata(board)
    XCTAssertNil(model.clipboardPasteOfferRevision)
    XCTAssertTrue(model.clipboardPasteAvailable)
    XCTAssertTrue(ClipboardWriter.write(try image(root), for: .png, to: board))
    model.pollClipboardMetadata(board)
    XCTAssertNil(model.clipboardPasteOfferRevision)
    XCTAssertTrue(model.clipboardPasteAvailable)

    board.clearContents()
    XCTAssertTrue(board.setData(try image(root), forType: .png))
    model.pollClipboardMetadata(board)
    XCTAssertEqual(model.clipboardPasteOfferRevision, board.changeCount)
    XCTAssertTrue(model.clipboardItems.isEmpty)
  }

  @MainActor func testSensitiveOrFileOnlyClipboardRevokesProactiveOffer() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    model.pollClipboardMetadata(board)

    board.clearContents()
    XCTAssertTrue(board.setString("External text", forType: .string))
    model.pollClipboardMetadata(board)
    XCTAssertNotNil(model.clipboardPasteOfferRevision)
    XCTAssertTrue(board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")))
    model.pollClipboardMetadata(board)
    XCTAssertNil(model.clipboardPasteOfferRevision)
    XCTAssertFalse(model.clipboardPasteAvailable)

    board.clearContents()
    let file = root.appendingPathComponent("document.pdf")
    XCTAssertTrue(board.setString(file.absoluteString, forType: .fileURL))
    XCTAssertTrue(board.setString(file.path, forType: .string))
    model.pollClipboardMetadata(board)
    XCTAssertNil(model.clipboardPasteOfferRevision)
    XCTAssertTrue(model.clipboardPasteAvailable)
  }

  @MainActor func testFoldedNotchStillOffersWhileLockSuppressesAndRebaselines() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    model.pollClipboardMetadata(board)

    model.pauseClipboard(true, reason: "concealed")
    board.clearContents()
    XCTAssertTrue(board.setString("Copied while folded", forType: .string))
    model.pollClipboardMetadata(board)
    XCTAssertEqual(model.clipboardPasteOfferRevision, board.changeCount)

    model.pauseClipboard(true, reason: "screenLock")
    XCTAssertNil(model.clipboardPasteOfferRevision)
    board.clearContents()
    XCTAssertTrue(board.setString("Copied while locked", forType: .string))
    model.pollClipboardMetadata(board)
    XCTAssertNil(model.clipboardPasteOfferRevision)
    model.pauseClipboard(false, reason: "screenLock")
    model.pauseClipboard(false, reason: "concealed")
    model.pollClipboardMetadata(board)
    XCTAssertNil(model.clipboardPasteOfferRevision)
    XCTAssertTrue(model.clipboardPasteAvailable)
    board.clearContents()
    XCTAssertTrue(board.setString("First copy after unlock baseline", forType: .string))
    model.pollClipboardMetadata(board)
    XCTAssertEqual(model.clipboardPasteOfferRevision, board.changeCount)
  }

  @MainActor func testClipboardReplacementBeforeClickSavesCurrentContentOnly() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setData(try image(root), forType: .png)
    model.pollClipboardMetadata(board)
    XCTAssertTrue(model.clipboardPasteAvailable)
    XCTAssertTrue(model.clipboardItems.isEmpty)
    // Replace A with B before the explicit click, without waiting for the metadata poll.
    board.clearContents()
    board.setString("TEST B current text", forType: .string)
    XCTAssertTrue(model.importClipboard(from: board))
    XCTAssertEqual(model.clipboardItems.count, 1)
    XCTAssertEqual(model.clipboardItems.first?.text, "TEST B current text")
    XCTAssertTrue(model.pinnedImages.isEmpty)
    XCTAssertTrue(model.items.isEmpty)
    board.clearContents()
    model.pollClipboardMetadata(board)
    XCTAssertFalse(model.clipboardPasteAvailable)
    XCTAssertFalse(model.importClipboard(from: board))
    XCTAssertEqual(model.clipboardItems.count, 1)
  }
  @MainActor func testExitDuringRemovalWindowPreservesImageTextAndPendingIntent() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let state = root.appendingPathComponent("state")
    let now = Date()
    let data = try image(root)
    do {
      let model = WorkbenchModel(root: state)
      try model.saveClipboardContents(.image(data), now: now)
      try model.saveClipboardContents(.text("TEST retained text"), now: now)
      model.stopClipboardServices()
      XCTAssertTrue(model.items.isEmpty)
    }
    let restored = WorkbenchModel(root: state)
    XCTAssertEqual(restored.clipboardItems.count, 2)
    XCTAssertTrue(restored.clipboardItems.contains(where: { $0.text == "TEST retained text" }))
    XCTAssertEqual(restored.clipboardIntents.count, 1)
    XCTAssertTrue(restored.items.isEmpty)
    try restored.clipboardLibrary?.rearmPending(now: now.addingTimeInterval(100))
    restored.refreshClipboard()
    restored.tickClipboard(now: now.addingTimeInterval(101))
    XCTAssertTrue(restored.items.isEmpty)
    restored.cancelClipboardPin(try XCTUnwrap(restored.clipboardIntents.first).id)
    restored.tickClipboard(now: now.addingTimeInterval(200))
    XCTAssertTrue(restored.items.isEmpty)
    XCTAssertEqual(restored.clipboardItems.count, 2)
  }
  private func temporary() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
  }
  private func image(_ root: URL) throws -> Data {
    let file = root.appendingPathComponent("TEST-original.png")
    try TestRaster.writePNG(to: file)
    return try Data(contentsOf: file)
  }
  @MainActor func testQuickRemovalPersistsClipboardButNeverPromotesOnLaterTickOrRestart() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let data = try image(root)
    let state = root.appendingPathComponent("state")
    let now = Date(timeIntervalSince1970: 100)
    let model = WorkbenchModel(root: state)
    XCTAssertTrue(try model.saveClipboardContents(.image(data), now: now))
    XCTAssertEqual(model.clipboardItems.count, 1)
    XCTAssertEqual(model.pinnedImages.count, 1)
    XCTAssertTrue(model.items.isEmpty)
    model.tickClipboard(now: now.addingTimeInterval(5.9))
    XCTAssertTrue(model.items.isEmpty)
    model.cancelClipboardPin(try XCTUnwrap(model.clipboardIntents.first).id)
    model.tickClipboard(now: now.addingTimeInterval(8))
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertTrue(model.pinnedImages.isEmpty)
    let restored = WorkbenchModel(root: state)
    XCTAssertEqual(restored.clipboardItems.count, 1)
    XCTAssertTrue(restored.clipboardIntents.isEmpty)
    XCTAssertTrue(restored.items.isEmpty)
    XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("TEST-original.png")), data)
  }
  @MainActor func testPromotionCreatesIndependentCopiesAndRePasteIsIdempotent() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let data = try image(root)
    let now = Date(timeIntervalSince1970: 200)
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    try model.saveClipboardContents(.image(data), now: now)
    model.tickClipboard(now: now.addingTimeInterval(6))
    XCTAssertEqual(model.items.count, 1)
    XCTAssertEqual(model.clipboardItems.count, 1)
    XCTAssertEqual(model.pinnedImages.count, 1)
    XCTAssertTrue(model.clipboardIntents.isEmpty)
    let clip = try XCTUnwrap(model.clipboardItems.first)
    let inspiration = try XCTUnwrap(model.items.first)
    let clipURL = try XCTUnwrap(model.url(for: clip))
    let inspirationURL = try XCTUnwrap(model.url(for: inspiration))
    XCTAssertNotEqual(clipURL, inspirationURL)
    try model.saveClipboardContents(.image(data), now: now.addingTimeInterval(10))
    XCTAssertEqual(model.clipboardItems.count, 1)
    XCTAssertTrue(model.clipboardIntents.isEmpty)
    model.removeClipboardItem(clip)
    XCTAssertEqual(try Data(contentsOf: inspirationURL), data)
    XCTAssertEqual(model.pinnedImages.first?.id, inspiration.id)
  }
  @MainActor func testDeleteInspirationAndClearNeverDeleteClipboardCopies() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let now = Date(timeIntervalSince1970: 300)
    let data = try image(root)
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    try model.saveClipboardContents(.image(data), now: now)
    model.tickClipboard(now: now.addingTimeInterval(6))
    let clipURL = try XCTUnwrap(model.clipboardItems.first.flatMap { model.url(for: $0) })
    model.remove(try XCTUnwrap(model.items.first))
    XCTAssertEqual(try Data(contentsOf: clipURL), data)
    XCTAssertTrue(model.pinClipboardRecord(try XCTUnwrap(model.clipboardItems.first), now: now))
    model.clear()
    model.tickClipboard(now: now.addingTimeInterval(20))
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertTrue(model.clipboardIntents.isEmpty)
    XCTAssertEqual(try Data(contentsOf: clipURL), data)
  }
  @MainActor func testClearPinnedImagesPreservesBothLibrariesAndCancelsPendingPromotion() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let now = Date(timeIntervalSince1970: 300)
    let data = try image(root)
    let original = root.appendingPathComponent("TEST-original.png")
    let state = root.appendingPathComponent("state")
    let model = WorkbenchModel(root: state)
    XCTAssertTrue(model.importDroppedFile(original, pinImage: true))
    XCTAssertTrue(try model.saveClipboardContents(.image(data), now: now))
    XCTAssertEqual(model.pinnedImages.count, 2)
    XCTAssertEqual(model.clipboardIntents.count, 1)
    let inspiration = try XCTUnwrap(model.items.first)
    let clipboard = try XCTUnwrap(model.clipboardItems.first)

    let readOnly = WorkbenchModel(root: state, storageWritable: false)
    XCTAssertFalse(readOnly.clearPinnedImages())
    XCTAssertEqual(readOnly.pinnedImages.count, 2)

    XCTAssertTrue(model.clearPinnedImages())
    XCTAssertTrue(model.pinnedImages.isEmpty)
    XCTAssertTrue(model.clipboardIntents.isEmpty)
    let restored = WorkbenchModel(root: state)
    restored.tickClipboard(now: now.addingTimeInterval(20))
    XCTAssertTrue(restored.pinnedImages.isEmpty)
    XCTAssertEqual(restored.items, [inspiration])
    XCTAssertEqual(restored.clipboardItems, [clipboard])
    for item in [inspiration, clipboard] {
      XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(restored.url(for: item))), data)
    }
    XCTAssertEqual(try Data(contentsOf: original), data)
  }
  @MainActor func testRestartRearmsAndInterruptedCommitRetriesWithoutDuplicate() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let state = root.appendingPathComponent("state")
    let now = Date(timeIntervalSince1970: 400)
    let data = try image(root)
    let model = WorkbenchModel(root: state)
    try model.saveClipboardContents(.image(data), now: now)
    let library = try XCTUnwrap(model.clipboardLibrary)
    let intent = try XCTUnwrap(library.intents.first)
    try library.rearmPending(now: now.addingTimeInterval(100))
    model.refreshClipboard()
    model.tickClipboard(now: now.addingTimeInterval(101))
    XCTAssertTrue(model.items.isEmpty)
    _ = try library.beginCommit(intent.id, now: now.addingTimeInterval(106))
    let clip = try XCTUnwrap(library.shelf.items.first)
    try XCTUnwrap(model.store).importCopy(
      from: XCTUnwrap(library.shelf.fileURL(for: clip)),
      title: clip.title, recoveryID: clip.id)
    let restored = WorkbenchModel(root: state)
    restored.tickClipboard(now: now.addingTimeInterval(107))
    XCTAssertEqual(restored.items.count, 1)
    XCTAssertEqual(restored.pinnedImages.count, 1)
    XCTAssertTrue(restored.clipboardIntents.isEmpty)
  }
  @MainActor func testFailedPromotionKeepsClipboardAndDoesNotRetryForever() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let state = root.appendingPathComponent("state")
    let now = Date(timeIntervalSince1970: 500)
    let data = try image(root)
    let model = WorkbenchModel(root: state)
    try model.saveClipboardContents(.image(data), now: now)
    try FileManager.default.createDirectory(
      at: state.appendingPathComponent("Shelf/shelf.json"), withIntermediateDirectories: false)
    model.tickClipboard(now: now.addingTimeInterval(7))
    XCTAssertEqual(model.clipboardItems.count, 1)
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertEqual(model.clipboardIntents.first?.phase, .committing)
    model.tickClipboard(now: now.addingTimeInterval(10))
    XCTAssertTrue(model.items.isEmpty)
    try FileManager.default.removeItem(at: state.appendingPathComponent("Shelf/shelf.json"))
    model.retryClipboardPromotions()
    XCTAssertEqual(model.items.count, 1)
    XCTAssertTrue(model.clipboardIntents.isEmpty)
  }
  @MainActor func testMetadataOnlyDetectionDoesNotPersistAndSensitiveTypesAreRejected() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setString("TEST private text", forType: .string)
    model.pollClipboardMetadata(board)
    XCTAssertTrue(model.clipboardPasteAvailable)
    XCTAssertTrue(model.clipboardItems.isEmpty)
    board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
    model.pollClipboardMetadata(board)
    XCTAssertFalse(model.clipboardPasteAvailable)
    XCTAssertFalse(model.importClipboard(from: board))
    XCTAssertTrue(model.clipboardItems.isEmpty)
    board.clearContents()
    board.setString("  TEST prompt\n", forType: .string)
    XCTAssertTrue(model.importClipboard(from: board))
    XCTAssertEqual(model.clipboardItems.first?.text, "  TEST prompt\n")
    XCTAssertTrue(model.items.isEmpty)
  }
  @MainActor func testFullPinBarKeepsClipboardRecordWithoutPromoting() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let data = try image(root)
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    let source = root.appendingPathComponent("TEST-original.png")
    for variant in 0..<24 {
      try TestRaster.writePNG(to: source, variant: variant + 1)
      XCTAssertTrue(model.importFile(source))
      XCTAssertTrue(model.pin(try XCTUnwrap(model.items.first)))
    }
    XCTAssertEqual(model.pinnedImages.count, 24)
    try model.saveClipboardContents(.image(data))
    model.tickClipboard(now: Date().addingTimeInterval(10))
    XCTAssertEqual(model.items.count, 24)
    XCTAssertEqual(model.pinnedImages.count, 24)
    XCTAssertEqual(model.clipboardItems.count, 1)
    XCTAssertTrue(model.clipboardIntents.isEmpty)
  }
  @MainActor func testLockPausesPromotionAndResumeProvidesFreshRemovalWindow() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    let now = Date()
    try model.saveClipboardContents(.image(image(root)), now: now)
    model.pauseClipboard(true, reason: "TEST-lock")
    model.tickClipboard(now: now.addingTimeInterval(100))
    XCTAssertTrue(model.items.isEmpty)
    model.pauseClipboard(false, reason: "TEST-lock")
    let deadline = try XCTUnwrap(model.clipboardIntents.first).deadline
    XCTAssertGreaterThanOrEqual(deadline, now.addingTimeInterval(6))
    model.tickClipboard(now: deadline.addingTimeInterval(-0.1))
    XCTAssertTrue(model.items.isEmpty)
    model.tickClipboard(now: deadline)
    XCTAssertEqual(model.items.count, 1)
  }
}

private final class DeferredPasteboardText: NSObject, NSPasteboardItemDataProvider {
  static let value = "Deferred test selection"
  private let lock = NSLock()
  private var requestCount = 0
  var requests: Int { lock.withLock { requestCount } }

  func pasteboard(
    _ pasteboard: NSPasteboard?, item: NSPasteboardItem,
    provideDataForType type: NSPasteboard.PasteboardType
  ) {
    lock.withLock { requestCount += 1 }
    item.setString(Self.value, forType: type)
  }
}
