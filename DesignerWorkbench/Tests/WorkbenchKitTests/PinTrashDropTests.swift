import AppKit
import IslandCore
import XCTest

@testable import WorkbenchKit

final class PinTrashDropTests: XCTestCase {
  @MainActor func testDesktopHoverDoesNotPollWriteAccessButTrashStillRequiresIt() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    var writable = true
    var checks = 0
    let model = WorkbenchModel(root: root, writeAccess: {
      checks += 1
      return writable
    })
    let file = root.appendingPathComponent("tile.png")
    try TestRaster.writePNG(to: file)
    XCTAssertTrue(model.importDroppedFile(file, pinImage: true))
    let pin = try XCTUnwrap(model.pinnedImages.first)
    let drag = try XCTUnwrap(model.beginPinDrag(pin.id, intent: .reference))
    checks = 0
    writable = false
    for x in 0..<120 {
      let point = CGPoint(x: x, y: 120)
      XCTAssertEqual(model.pinDropAction(drag.payload, target: .reference(point)), .reference(pin.id, point))
    }
    XCTAssertEqual(checks, 0)
    XCTAssertEqual(model.pinDropAction(drag.payload, target: .trash), .none)
    XCTAssertGreaterThan(checks, 0)
    model.cancelPinDrag()
  }

  @MainActor func testReorderIndicatesTheInsertionEdgeOverAnOpaqueTileAndClearsOnExit() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root)
    let file = root.appendingPathComponent("source.png")
    for variant in 0..<3 {
      try TestRaster.writePNG(to: file, variant: variant)
      XCTAssertTrue(model.importDroppedFile(file, pinImage: true))
    }
    let pins = model.pinnedImages
    guard pins.count == 3 else { return XCTFail("Missing test pins") }
    let center = pins[1]
    let tile = PinDragSourceView(model: model, id: center.id, title: center.title, click: {})
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    _ = NSApplication.shared
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 48, height: 48),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = tile
    defer { window.contentView = nil }
    let photo = OpaquePinImage()
    tile.setContent(photo)
    func snapshot() throws -> NSBitmapImageRep {
      let bitmap = try XCTUnwrap(tile.bitmapImageRepForCachingDisplay(in: tile.bounds))
      tile.cacheDisplay(in: tile.bounds, to: bitmap)
      return bitmap
    }
    for index in [0, 2] {
      photo.fill = index == 0 ? .black : .white
      let original = try snapshot()
      let pin = pins[index]
      let drag = try XCTUnwrap(model.beginPinDrag(pin.id, intent: .reference))
      let source = PinDragSourceView(model: model, id: pin.id, title: pin.title, click: {})
      board.setData(drag.payload, forType: PinDropView.type)
      let info = PinTrashDropInfo(board: board, source: source, point: CGPoint(x: 24, y: 24))
      XCTAssertEqual(tile.draggingEntered(info), .generic)
      XCTAssertNil(tile.toolTip)
      let active = try snapshot()
      let y = active.pixelsHigh / 2
      let changed = (0..<active.pixelsWide).filter { active.colorAt(x: $0, y: y) != original.colorAt(x: $0, y: y) }
      XCTAssertFalse(changed.isEmpty)
      XCTAssertTrue(changed.allSatisfy { index == 0 ? $0 > active.pixelsWide / 2 : $0 < active.pixelsWide / 2 })
      tile.draggingExited(info)
      XCTAssertEqual(tile.toolTip, center.title)
      let idle = try snapshot()
      XCTAssertTrue((0..<idle.pixelsWide).allSatisfy { idle.colorAt(x: $0, y: y) == original.colorAt(x: $0, y: y) })
      XCTAssertEqual(model.pinnedImages, pins)
      XCTAssertTrue(tile.prepareForDragOperation(info))
      XCTAssertTrue(tile.performDragOperation(info))
      XCTAssertFalse(tile.targeted)
      XCTAssertEqual(tile.toolTip, center.title)
      var reordered = pins
      reordered.swapAt(index, 1)
      XCTAssertEqual(model.pinnedImages, reordered)
      XCTAssertTrue(model.movePin(pin.id, to: center.id))
      XCTAssertEqual(model.pinnedImages, pins)
    }
  }

  @MainActor func testStorageConflictDoesNotReportThatAnUnpinOrReorderSucceeded() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let files = FileManager.default
    defer { try? files.removeItem(at: root) }
    let model = WorkbenchModel(root: root)
    let file = root.appendingPathComponent("source.png")
    for variant in 0..<2 {
      try TestRaster.writePNG(to: file, variant: variant)
      XCTAssertTrue(model.importDroppedFile(file, pinImage: true))
    }
    let pins = model.pinnedImages
    guard pins.count == 2 else { return XCTFail("Missing test pins") }
    let manifest = root.appendingPathComponent("pinned-images.json")
    try files.moveItem(at: manifest, to: root.appendingPathComponent("previous.json"))
    try files.createDirectory(at: manifest, withIntermediateDirectories: false)
    for target in [PinDropTarget.trash, .pin(pins[1].id)] {
      let drag = try XCTUnwrap(model.beginPinDrag(pins[0].id, intent: .reference))
      XCTAssertFalse(model.completePinDrop(drag.payload, target: target))
      XCTAssertNil(model.activePinDrag)
      XCTAssertEqual(model.pinnedImages, pins)
      XCTAssertNotNil(model.error)
      model.error = nil
    }
  }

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
    let view = PinDropDisplaySpy(model: model, target: { _ in .trash })
    view.isFloatingTrashWell = true
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: CGRect(x: 100, y: 100, width: 56, height: 56),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = view
    defer { window.contentView = nil }
    XCTAssertNotNil(view.hitTest(CGPoint(x: 28, y: 28)))
    XCTAssertNil(view.hitTest(CGPoint(x: 1, y: 1)))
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
    let beforeEntry = view.displayRequests
    XCTAssertEqual(view.draggingEntered(info), .generic)
    XCTAssertGreaterThan(view.displayRequests, beforeEntry)
    let afterEntry = view.displayRequests
    XCTAssertEqual(view.draggingUpdated(info), .generic)
    XCTAssertEqual(view.displayRequests, afterEntry, "Movement inside the well should not request a redraw")
    info.draggingLocation = CGPoint(x: 1, y: 1)
    XCTAssertFalse(view.performDragOperation(info))
    XCTAssertFalse(view.targeted, "A late miss must clear the red highlight")
    XCTAssertTrue(model.isPinned(item.id))
    info.draggingLocation = CGPoint(x: 28, y: 28)
    XCTAssertEqual(view.draggingEntered(info), .generic)
    view.draggingEnded(info)
    XCTAssertFalse(view.targeted)
    XCTAssertTrue(model.isPinned(item.id))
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

@MainActor private final class OpaquePinImage: NSView {
  var fill: NSColor = .black
  override func draw(_ dirtyRect: NSRect) {
    fill.setFill()
    bounds.fill()
  }
}

// Offscreen views can remain dirty until AppKit draws them. Count explicit invalidations.
@MainActor private final class PinDropDisplaySpy: PinDropView {
  private(set) var displayRequests = 0
  override var needsDisplay: Bool {
    get { super.needsDisplay }
    set {
      if newValue { displayRequests += 1 }
      super.needsDisplay = newValue
    }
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
