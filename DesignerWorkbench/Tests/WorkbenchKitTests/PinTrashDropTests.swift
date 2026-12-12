import AppKit
import IslandCore
import XCTest

@testable import WorkbenchKit

final class PinTrashDropTests: XCTestCase {
  @MainActor func testRedTargetTracksExactValidatedHitAndSuccessfulDropOnlyUnpins() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let original = root.appendingPathComponent("source.png")
    try TestRaster.writePNG(to: original)
    let bytes = try Data(contentsOf: original)
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    XCTAssertTrue(model.importFile(original))
    let item = try XCTUnwrap(model.items.first)
    XCTAssertTrue(model.pin(item))
    let transaction = try XCTUnwrap(model.beginPinDrag(item.id, intent: .reference))
    let source = PinDragSourceView(model: model, id: item.id, title: item.title, click: {})
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setData(transaction.payload, forType: PinDropView.type)
    let view = PinDropView(model: model, target: { _ in .trash })
    view.isFloatingTrashWell = true
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: CGRect(x: 100, y: 100, width: 56, height: 56),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = view
    defer { window.contentView = nil }
    let info = PinTrashDropInfo(board: board, source: source, point: CGPoint(x: 28, y: 28))
    XCTAssertEqual(view.draggingEntered(info), .generic)
    XCTAssertTrue(view.targeted, "The red background is exactly the validated native hit state")
    XCTAssertTrue(model.isPinned(item.id), "Hover does not unpin")
    view.draggingExited(info)
    XCTAssertFalse(view.targeted, "Leaving restores the default background")
    XCTAssertTrue(model.isPinned(item.id))
    info.draggingLocation = CGPoint(x: 1, y: 1)
    XCTAssertEqual(view.draggingEntered(info), [])
    XCTAssertFalse(view.targeted, "Transparent corner is outside the painted circle")
    info.draggingLocation = CGPoint(x: 28, y: 28)
    board.setData(Data("forged".utf8), forType: PinDropView.type)
    XCTAssertEqual(view.draggingUpdated(info), [])
    XCTAssertFalse(view.targeted)
    XCTAssertFalse(view.performDragOperation(info))
    XCTAssertTrue(model.isPinned(item.id))
    board.setData(transaction.payload, forType: PinDropView.type)
    XCTAssertTrue(view.prepareForDragOperation(info))
    XCTAssertTrue(view.targeted)
    XCTAssertTrue(view.performDragOperation(info))
    XCTAssertFalse(view.targeted)
    XCTAssertFalse(model.isPinned(item.id))
    XCTAssertEqual(model.items.map(\.id), [item.id])
    XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(model.url(for: item))), bytes)
    XCTAssertEqual(try Data(contentsOf: original), bytes)
    XCTAssertNil(model.activePinDrag)
  }

  @MainActor func testExportAndCancelledReferenceNeverBecomeTrashDrop() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let original = root.appendingPathComponent("source.png")
    try TestRaster.writePNG(to: original)
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    XCTAssertTrue(model.importFile(original))
    let item = try XCTUnwrap(model.items.first)
    XCTAssertTrue(model.pin(item))
    let exported = try XCTUnwrap(model.beginPinDrag(item.id, intent: .exportCopy))
    XCTAssertEqual(model.pinDropAction(exported.payload, target: .trash), .none)
    model.cancelPinDrag()
    let reference = try XCTUnwrap(model.beginPinDrag(item.id, intent: .reference))
    XCTAssertEqual(
      model.pinDropAction(reference.payload, target: .reference(CGPoint(x: 600, y: 400))),
      .reference(item.id, CGPoint(x: 600, y: 400)))
    model.cancelPinDrag()
    XCTAssertFalse(model.completePinDrop(reference.payload, target: .trash))
    XCTAssertTrue(model.isPinned(item.id))
    XCTAssertEqual(model.items.map(\.id), [item.id])
  }
}

@MainActor private final class PinTrashDropInfo: NSObject, NSDraggingInfo {
  let draggingPasteboard: NSPasteboard
  let draggingSource: Any?
  let draggingSourceOperationMask: NSDragOperation = .generic
  let draggingDestinationWindow: NSWindow? = nil
  var draggingLocation: NSPoint
  let draggedImageLocation = NSPoint.zero
  let draggedImage: NSImage? = nil
  let draggingSequenceNumber = 1
  var draggingFormation: NSDraggingFormation = .none
  var animatesToDestination = false
  var numberOfValidItemsForDrop = 1
  let springLoadingHighlight: NSSpringLoadingHighlight = .none
  init(board: NSPasteboard, source: Any?, point: NSPoint) {
    draggingPasteboard = board
    draggingSource = source
    draggingLocation = point
  }
  func slideDraggedImage(to screenPoint: NSPoint) {}
  func enumerateDraggingItems(
    options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?,
    classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {}
  func resetSpringLoading() {}
}
