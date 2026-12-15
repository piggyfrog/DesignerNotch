import AppKit
import SwiftUI
import UniformTypeIdentifiers
import XCTest

@testable import WorkbenchKit

final class NativeDropFlowTests: XCTestCase {
  @MainActor func testStripClearsFeedbackIfTheDragEndsOrBecomesUnreadableBeforeRelease() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root)
    let strip = PinnedStripDropView(model: model, rootView: Color.black)
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 280, height: 72),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = strip
    defer { window.contentView = nil }
    let layer = try XCTUnwrap(strip.layer)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let drag = TestDropInfo(board: board)
    board.setData(Data([0]), forType: .png)
    XCTAssertEqual(strip.draggingEntered(drag), .copy)
    XCTAssertGreaterThan(layer.borderWidth, 0)
    strip.draggingEnded(drag)
    XCTAssertEqual(layer.borderWidth, 0)
    XCTAssertEqual(strip.draggingEntered(drag), .copy)
    model.libraryOperationActive = true
    XCTAssertFalse(strip.prepareForDragOperation(drag))
    XCTAssertEqual(layer.borderWidth, 0)
    model.libraryOperationActive = false
    XCTAssertEqual(strip.draggingEntered(drag), .copy)
    board.clearContents()
    XCTAssertFalse(strip.prepareForDragOperation(drag))
    XCTAssertEqual(layer.borderWidth, 0)
    XCTAssertTrue(model.pinnedImages.isEmpty)
    XCTAssertTrue(model.items.isEmpty)
  }

  @MainActor func testStripDestinationPinsFileURLAndLeavesOriginalUntouched() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let original = root.appendingPathComponent("drop.png")
    try TestRaster.writePNG(to: original)
    let originalBytes = try Data(contentsOf: original)
    let state = root.appendingPathComponent("state")
    let model = WorkbenchModel(root: state)
    let strip = PinnedStripDropView(model: model, rootView: Color.black)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    XCTAssertTrue(strip.registeredDraggedTypes.contains(.fileURL))
    XCTAssertTrue(board.writeObjects([original as NSURL]))
    let drag = TestDropInfo(board: board)

    XCTAssertEqual(strip.draggingEntered(drag), .copy)
    XCTAssertEqual(strip.draggingUpdated(drag), .copy)
    XCTAssertTrue(strip.prepareForDragOperation(drag))
    XCTAssertTrue(strip.performDragOperation(drag))
    try await waitForDrop(model)
    XCTAssertNil(model.error)

    let pin = try XCTUnwrap(model.pinnedImages.first)
    XCTAssertEqual(model.pinnedImages.count, 1)
    XCTAssertEqual(model.items.count, 1)
    let copy = try XCTUnwrap(model.pinnedFile(pin.id))
    XCTAssertNotEqual(copy, original)
    XCTAssertEqual(try Data(contentsOf: original), originalBytes)
    XCTAssertEqual(try Data(contentsOf: copy), originalBytes)
    XCTAssertTrue(WorkbenchModel(root: state).isPinned(pin.id))

    board.clearContents()
    let internalPayload = NSPasteboardItem()
    internalPayload.setData(originalBytes, forType: .png)
    internalPayload.setData(Data(), forType: PinDropView.type)
    XCTAssertTrue(board.writeObjects([internalPayload]))
    XCTAssertEqual(strip.draggingEntered(drag), [])
    XCTAssertFalse(strip.prepareForDragOperation(drag))
    XCTAssertFalse(strip.performDragOperation(drag))
    XCTAssertEqual(model.items.count, 1)

    let text = root.appendingPathComponent("not-an-image.txt")
    try Data("ordinary text".utf8).write(to: text)
    board.clearContents()
    XCTAssertTrue(board.writeObjects([text as NSURL]))
    XCTAssertTrue(strip.performDragOperation(drag))
    try await waitForDrop(model)
    XCTAssertNotNil(model.error)
    XCTAssertEqual(model.items.count, 1)
    XCTAssertEqual(model.pinnedImages.count, 1)
  }

  @MainActor func testDropOnExistingTileAddsJPEGAndIgnoresWebLink() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let image = root.appendingPathComponent("existing.png")
    try TestRaster.writePNG(to: image)
    let originalBytes = try Data(contentsOf: image)
    let jpeg = try XCTUnwrap(
      NSBitmapImageRep(data: originalBytes)?.representation(using: .jpeg, properties: [:]))
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    XCTAssertTrue(model.importDroppedFile(image, pinImage: true))
    let originalPin = try XCTUnwrap(model.pinnedImages.first)
    let tile = PinDragSourceView(
      model: model, id: originalPin.id, title: originalPin.title, click: {})
    let jpegType = NSPasteboard.PasteboardType(UTType.jpeg.identifier)
    XCTAssertTrue(tile.registeredDraggedTypes.contains(jpegType))
    XCTAssertTrue(tile.registeredDraggedTypes.contains(PinDropView.type))
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let link = NSPasteboardItem()
    link.setString("https://example.invalid/only-a-link", forType: .URL)
    XCTAssertTrue(board.writeObjects([link]))
    let drag = TestDropInfo(board: board)
    XCTAssertEqual(tile.draggingEntered(drag), [])
    XCTAssertFalse(tile.performDragOperation(drag))
    XCTAssertEqual(model.items.count, 1)

    board.clearContents()
    let offeredImage = NSPasteboardItem()
    offeredImage.setData(jpeg, forType: jpegType)
    let accompanyingLink = NSPasteboardItem()
    accompanyingLink.setString("https://example.invalid/image.jpg", forType: .URL)
    XCTAssertTrue(board.writeObjects([offeredImage, accompanyingLink]))
    XCTAssertEqual(tile.draggingEntered(drag), .copy)
    XCTAssertEqual(tile.draggingUpdated(drag), .copy)
    XCTAssertTrue(tile.prepareForDragOperation(drag))
    XCTAssertTrue(tile.performDragOperation(drag))
    try await waitForDrop(model)
    XCTAssertNil(model.error)

    XCTAssertEqual(model.items.count, 2, "Only the image should be imported")
    XCTAssertEqual(model.pinnedImages.count, 2)
    XCTAssertEqual(model.pinnedImages.first, originalPin)
    let newPin = try XCTUnwrap(model.pinnedImages.last)
    let saved = try XCTUnwrap(model.pinnedFile(newPin.id))
    XCTAssertEqual(UTType(filenameExtension: saved.pathExtension), .jpeg)
    XCTAssertEqual(try Data(contentsOf: saved), jpeg)

    // Internal reorder still goes through PinDropView with the original transaction.
    let source = PinDragSourceView(model: model, id: newPin.id, title: newPin.title, click: {})
    let window = NSWindow(
      contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = tile
    defer { window.close() }
    let transaction = try XCTUnwrap(model.beginPinDrag(newPin.id, intent: .reference))
    board.clearContents()
    XCTAssertTrue(board.setData(transaction.payload, forType: PinDropView.type))
    let reorder = TestDropInfo(board: board, source: source, operation: .generic)
    XCTAssertEqual(tile.draggingEntered(reorder), .generic)
    XCTAssertTrue(tile.prepareForDragOperation(reorder))
    XCTAssertTrue(tile.performDragOperation(reorder))
    XCTAssertEqual(model.pinnedImages.map(\.id), [newPin.id, originalPin.id])
    XCTAssertEqual(model.items.count, 2)
  }

  @MainActor private func waitForDrop(_ model: WorkbenchModel) async throws {
    for _ in 0..<100 where model.pendingImports != 0 {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(model.pendingImports, 0)
  }

  @MainActor func testChromeDragWaitsForNotchAndClaimsTheTicketOnce() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let session = WorkbenchSession(root: root)
    let ticket = UUID()
    let advertised = "<span data-designer-notch-drag=\"\(ticket)\"></span>"
      + String(repeating: "图", count: BrowserImageDrop.htmlLimit)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    XCTAssertTrue(board.setString(advertised, forType: .init("org.chromium.image-html")))
    XCTAssertTrue(NativeWorkbenchDrop.canRead(board))

    let drag = ChromeNotchDrag(root: root)
    try drag.offer(ticket)
    XCTAssertFalse(NativeWorkbenchDrop.accept(board, session: session, pinImages: false))
    XCTAssertFalse(try drag.didDrop(ticket))
    XCTAssertTrue(NativeWorkbenchDrop.accept(board, session: session, pinImages: true, chromeNotchTarget: true))
    XCTAssertTrue(try drag.didDrop(ticket))
    XCTAssertFalse(NativeWorkbenchDrop.accept(board, session: session, pinImages: true, chromeNotchTarget: true))
    XCTAssertThrowsError(try drag.offer(ticket))
    XCTAssertTrue(session.model.items.isEmpty)
    XCTAssertTrue(session.model.pinnedImages.isEmpty)
  }

  @MainActor func testChromeNotchMayClaimBeforeHostConnects() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let drag = ChromeNotchDrag(root: root)
    let ticket = UUID()
    try drag.claim(ticket)
    try drag.offer(ticket)
    XCTAssertTrue(try drag.didDrop(ticket))
    XCTAssertNil(ChromeNotchDrag.token(in: Data("<span data-designer-notch-drag='invalid'></span>".utf8)))
    XCTAssertNil(ChromeNotchDrag.token(in: Data(repeating: 0, count: BrowserImageDrop.htmlLimit + 1)))
  }

  @MainActor func testNotchFileDropPinsCopiedImageAndRetainsOriginal() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let original = root.appendingPathComponent("TEST-image.png")
    try TestRaster.writePNG(to: original)
    let data = try Data(contentsOf: original)
    let session = WorkbenchSession(root: root.appendingPathComponent("state"))
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    XCTAssertTrue(board.writeObjects([original as NSURL]))
    XCTAssertTrue(NativeWorkbenchDrop.canRead(board))
    XCTAssertTrue(NativeWorkbenchDrop.accept(board, session: session, pinImages: true))
    for _ in 0..<100 {
      if session.model.pendingImports == 0 { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(session.model.items.count, 1)
    XCTAssertEqual(session.model.pinnedImages.count, 1)
    XCTAssertNil(session.model.error)
    XCTAssertEqual(try Data(contentsOf: original), data)
    let copy = try XCTUnwrap(session.model.items.first.flatMap { session.model.url(for: $0) })
    XCTAssertNotEqual(copy, original)
    XCTAssertEqual(try Data(contentsOf: copy), data)
    session.model.unpin(try XCTUnwrap(session.model.pinnedImages.first?.id))
    XCTAssertEqual(session.model.items.count, 1)
    XCTAssertEqual(try Data(contentsOf: copy), data)
  }
  @MainActor func testNativePNGDropPinsAndInternalDragNeverReimports() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let png = root.appendingPathComponent("TEST.png")
    try TestRaster.writePNG(to: png)
    let session = WorkbenchSession(root: root.appendingPathComponent("state"))
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setData(try Data(contentsOf: png), forType: .png)
    XCTAssertTrue(NativeWorkbenchDrop.accept(board, session: session, pinImages: true))
    for _ in 0..<100 {
      if session.model.pendingImports == 0 { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(session.model.pinnedImages.count, 1)
    XCTAssertNil(session.model.error)
    board.setData(Data(), forType: .init(PinnedImageDrag.typeIdentifier))
    XCTAssertFalse(NativeWorkbenchDrop.canRead(board))
    XCTAssertFalse(NativeWorkbenchDrop.accept(board, session: session, pinImages: true))
    XCTAssertEqual(session.model.items.count, 1)
  }
  @MainActor func testPromisedImageAutoPinSurvivesStageCleanup() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let stage = root.appendingPathComponent("stage")
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
    let image = stage.appendingPathComponent("TEST-promised.png")
    try TestRaster.writePNG(to: image)
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    let batch = PromisedFileBatch(
      folder: stage, model: model,
      generation: model.beginImports(count: 1), expected: 1, pinImages: true)
    batch.receive(image, failed: false)
    XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
    let id = try XCTUnwrap(model.pinnedImages.first?.id)
    XCTAssertNotNil(model.pinnedFile(id))
    XCTAssertTrue(WorkbenchModel(root: root.appendingPathComponent("state")).isPinned(id))
  }
}

/// Supplies a named drag pasteboard and native source identity without changing the user's clipboard.
@MainActor private final class TestDropInfo: NSObject, NSDraggingInfo {
  let draggingPasteboard: NSPasteboard
  let draggingSource: Any?
  let draggingSourceOperationMask: NSDragOperation
  let draggingDestinationWindow: NSWindow? = nil
  let draggingLocation = NSPoint.zero
  let draggedImageLocation = NSPoint.zero
  let draggedImage: NSImage? = nil
  let draggingSequenceNumber = 1
  var draggingFormation: NSDraggingFormation = .none
  var animatesToDestination = false
  var numberOfValidItemsForDrop = 1
  let springLoadingHighlight: NSSpringLoadingHighlight = .none

  init(board: NSPasteboard, source: Any? = nil, operation: NSDragOperation = .copy) {
    draggingPasteboard = board
    draggingSource = source
    draggingSourceOperationMask = operation
  }

  func slideDraggedImage(to screenPoint: NSPoint) {}
  func enumerateDraggingItems(
    options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?,
    classes classArray: [AnyClass],
    searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {}
  func resetSpringLoading() {}
}
