import AppKit
import IslandCore
import XCTest

@testable import WorkbenchKit

@MainActor private final class FakeReferenceWindow: ReferenceWindowHosting {
  var state: ReferenceWindowState
  let changed: (ReferenceWindowState) -> Void
  let closed: () -> Void
  var shown = 0, hidden = 0, dismissed = 0, constrained = 0
  var imageDescription: String?
  init(
    _ state: ReferenceWindowState, _ changed: @escaping (ReferenceWindowState) -> Void,
    _ closed: @escaping () -> Void
  ) {
    self.state = state
    self.changed = changed
    self.closed = closed
  }
  func show() { shown += 1 }
  func hide() { hidden += 1 }
  func dismiss() { dismissed += 1 }
  func constrainToScreens() { constrained += 1 }
  func setImageDescription(_ description: String?) { imageDescription = description }
  func userClose() { closed() }
}
@MainActor private final class FakeReferenceFactory {
  var windows: [UUID: FakeReferenceWindow] = [:]
  func make(
    _ state: ReferenceWindowState, _ model: WorkbenchModel,
    _ changed: @escaping (ReferenceWindowState) -> Void, _ closed: @escaping () -> Void
  ) -> any ReferenceWindowHosting {
    let window = FakeReferenceWindow(state, changed, closed)
    windows[state.id] = window
    return window
  }
}
@MainActor private struct ReferenceFixture {
  let root: URL, original: URL
  let bytes: Data
  let model: WorkbenchModel
  let coordinator: ReferenceWindowCoordinator
  let factory: FakeReferenceFactory
  init(count: Int = 1) throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    original = root.appendingPathComponent("TEST-original.png")
    try TestRaster.writePNG(to: original)
    bytes = try Data(contentsOf: original)
    model = WorkbenchModel(root: root.appendingPathComponent("state"))
    for variant in 0..<count {
      let file = variant == 0 ? original : root.appendingPathComponent("TEST-reference-\(variant).png")
      if variant != 0 { try TestRaster.writePNG(to: file, variant: variant) }
      XCTAssertTrue(model.importFile(file))
      XCTAssertTrue(model.pin(try XCTUnwrap(model.items.first)))
    }
    factory = FakeReferenceFactory()
    coordinator = ReferenceWindowCoordinator(
      model: model,
      workAreas: { [CGRect(x: 0, y: 90, width: 1512, height: 859)] }, factory: factory.make)
    model.referenceCoordinator = coordinator
  }
  func cleanup() {
    coordinator.shutdown()
    try? FileManager.default.removeItem(at: root)
  }
}
final class ReferenceWindowFlowTests: XCTestCase {
  @MainActor func testSavedDescriptionsFollowIndividualOpenReferenceWindows() throws {
    let f = try ReferenceFixture(count: 2)
    defer { f.cleanup() }
    let items = f.model.items
    let old = "淡绿色椭圆与粉色矩形在深紫色背景上并置。"
    let short = "插画 · 几何 · 扁平"
    f.coordinator.updateImageDescriptions([items[0].id: old])
    for item in items { XCTAssertTrue(f.coordinator.open(item.id)) }
    let first = try XCTUnwrap(f.factory.windows[items[0].id])
    let second = try XCTUnwrap(f.factory.windows[items[1].id])
    XCTAssertEqual(first.imageDescription, old)
    XCTAssertNil(second.imageDescription)
    f.coordinator.updateImageDescriptions([items[0].id: old, items[1].id: short])
    XCTAssertEqual(first.imageDescription, old)
    XCTAssertEqual(second.imageDescription, short)
    XCTAssertEqual(first.shown, 1, "Updating text must not reorder or recreate an open reference")
    XCTAssertEqual(second.shown, 1)
    XCTAssertEqual(f.model.items, items)
    XCTAssertEqual(try Data(contentsOf: f.original), f.bytes)
  }

  @MainActor func testLockAndConcealHideReasonsRestoreOnlyAfterBothClear() throws {
    let f = try ReferenceFixture()
    defer { f.cleanup() }
    let item = try XCTUnwrap(f.model.items.first)
    XCTAssertTrue(f.coordinator.open(item.id))
    let window = try XCTUnwrap(f.factory.windows[item.id])
    f.coordinator.setHidden(true, reason: .islandConcealed)
    f.coordinator.setHidden(true, reason: .screenLock)
    f.coordinator.setHidden(true, reason: .screenLock)
    XCTAssertEqual(window.hidden, 1)
    XCTAssertFalse(f.coordinator.open(item.id))
    f.coordinator.setHidden(false, reason: .screenLock)
    XCTAssertEqual(window.shown, 1)
    f.coordinator.setHidden(false, reason: .islandConcealed)
    XCTAssertEqual(window.shown, 2)
    XCTAssertEqual(window.constrained, 1)
    f.coordinator.setHidden(false, reason: .islandConcealed)
    XCTAssertEqual(window.shown, 2)
    // Closing while hidden must not resurrect a dismissed reference on restore.
    f.coordinator.setHidden(true, reason: .screenLock)
    window.userClose()
    f.coordinator.setHidden(false, reason: .screenLock)
    XCTAssertEqual(window.shown, 2)
    XCTAssertEqual(f.model.pinnedImages.count, 1)
    XCTAssertEqual(try Data(contentsOf: f.original), f.bytes)
  }
  @MainActor func testExplicitPinPlacementResumesFoldConcealmentButNeverScreenLock() throws {
    let f = try ReferenceFixture(count: 2)
    defer { f.cleanup() }
    let first = f.model.items[0]
    let next = f.model.items[1]
    XCTAssertTrue(f.coordinator.open(first.id))
    let existing = try XCTUnwrap(f.factory.windows[first.id])
    f.model.setReferenceWindowsConcealed(true)
    f.model.setReferenceWindowsHidden(true)
    XCTAssertEqual(existing.hidden, 1)

    let point = CGPoint(x: 550, y: 440)
    let lockedDrop = try XCTUnwrap(f.model.beginPinDrag(next.id, intent: .reference))
    XCTAssertFalse(f.model.completePinDrop(lockedDrop.payload, target: .reference(point)))
    XCTAssertEqual(existing.shown, 1)
    XCTAssertNil(f.factory.windows[next.id])

    f.model.setReferenceWindowsHidden(false)
    XCTAssertFalse(f.coordinator.open(next.id))
    XCTAssertEqual(existing.shown, 1)

    let cancelled = try XCTUnwrap(f.model.beginPinDrag(next.id, intent: .reference))
    f.model.cancelPinDrag(nonce: cancelled.nonce)
    XCTAssertFalse(f.model.completePinDrop(cancelled.payload, target: .reference(point)))
    XCTAssertEqual(existing.shown, 1)

    let placement = try XCTUnwrap(f.model.beginPinDrag(next.id, intent: .reference))
    XCTAssertTrue(f.model.completePinDrop(placement.payload, target: .reference(point)))
    XCTAssertEqual(existing.shown, 2)
    let window = try XCTUnwrap(f.factory.windows[next.id])
    XCTAssertEqual(window.shown, 1)
    XCTAssertEqual(window.state.frame.midX, point.x, accuracy: 0.01)
    XCTAssertEqual(window.state.frame.midY, point.y, accuracy: 0.01)
    XCTAssertFalse(f.model.clipboardPauseReasons.contains("concealed"))
    XCTAssertEqual(f.model.pinnedImages.count, 2)
    XCTAssertEqual(try Data(contentsOf: f.original), f.bytes)
  }

  @MainActor func testOpenDeduplicatesLimitsAndRestoresOnlyOnExplicitRequest() throws {
    let f = try ReferenceFixture(count: 5)
    defer { f.cleanup() }
    let items = f.model.items
    for item in items.prefix(4) { XCTAssertTrue(f.coordinator.open(item.id)) }
    XCTAssertFalse(f.coordinator.open(items[4].id))
    XCTAssertEqual(f.model.referenceOpenCount, 4)
    XCTAssertTrue(f.coordinator.open(items[0].id))
    XCTAssertEqual(f.factory.windows.count, 4)
    XCTAssertEqual(f.factory.windows[items[0].id]?.shown, 2)
    f.coordinator.shutdown()
    let reopened = WorkbenchModel(root: f.model.root)
    let factory = FakeReferenceFactory()
    let c = ReferenceWindowCoordinator(
      model: reopened, workAreas: { [CGRect(x: 0, y: 90, width: 1512, height: 859)] },
      factory: factory.make)
    defer { c.shutdown() }
    XCTAssertEqual(reopened.referenceRestoreCount, 4)
    XCTAssertTrue(factory.windows.isEmpty)
    c.restore()
    XCTAssertEqual(reopened.referenceOpenCount, 4)
    XCTAssertEqual(try Data(contentsOf: f.original), f.bytes)
  }
  @MainActor func testCloseRemembersSettingsAndLateCallbacksCannotReopen() throws {
    let f = try ReferenceFixture()
    defer { f.cleanup() }
    let item = try XCTUnwrap(f.model.items.first)
    XCTAssertTrue(f.coordinator.open(item.id))
    let window = try XCTUnwrap(f.factory.windows[item.id])
    var state = window.state
    state.frame.size = CGSize(width: 320, height: 320)
    state.frame.origin = CGPoint(x: 300, y: 180)
    window.changed(state)
    f.coordinator.flush()
    window.userClose()
    window.changed(state)
    f.coordinator.flush()
    XCTAssertEqual(f.model.referenceOpenCount, 0)
    let stored = try ReferenceWindowStore(
      file: f.model.root.appendingPathComponent("reference-windows.json"))
    XCTAssertFalse(try XCTUnwrap(stored.items.first).isOpen)
    XCTAssertTrue(f.coordinator.open(item.id))
    let reopened = try XCTUnwrap(f.factory.windows[item.id])
    XCTAssertEqual(reopened.state.frame.size, CGSize(width: 320, height: 320))
    f.model.unpin(item.id)
    f.coordinator.reconcile()
    XCTAssertEqual(f.model.referenceOpenCount, 1)
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: try XCTUnwrap(f.model.url(for: item)).path))
  }
  @MainActor func testCloseAllReferenceWindowsPreservesPinsAndPreventsRestore() throws {
    let f = try ReferenceFixture(count: 2)
    defer { f.cleanup() }
    let items = f.model.items
    let originalBytes = try items.map { try Data(contentsOf: XCTUnwrap(f.model.url(for: $0))) }
    for item in items { XCTAssertTrue(f.coordinator.open(item.id)) }
    XCTAssertTrue(f.coordinator.closeAllOpenWindows())
    XCTAssertEqual(f.model.referenceOpenCount, 0)
    XCTAssertEqual(f.model.referenceRestoreCount, 0)
    for (item, bytes) in zip(items, originalBytes) {
      let window = try XCTUnwrap(f.factory.windows[item.id])
      XCTAssertEqual(window.dismissed, 1)
      window.changed(window.state)
      XCTAssertTrue(f.model.isPinned(item.id))
      XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(f.model.url(for: item))), bytes)
    }
    f.coordinator.restore()
    XCTAssertEqual(f.model.referenceOpenCount, 0)
    let stored = try ReferenceWindowStore(
      file: f.model.root.appendingPathComponent("reference-windows.json"))
    XCTAssertEqual(stored.items.count, 2)
    XCTAssertFalse(stored.items.contains(where: \.isOpen))
    XCTAssertEqual(try Data(contentsOf: f.original), f.bytes)
  }
  @MainActor func testMaterialRemovalClosesReferenceAndLockOnlyHides() throws {
    let f = try ReferenceFixture()
    defer { f.cleanup() }
    let item = try XCTUnwrap(f.model.items.first)
    XCTAssertTrue(f.coordinator.open(item.id))
    let window = try XCTUnwrap(f.factory.windows[item.id])
    f.coordinator.setHidden(true)
    XCTAssertEqual(window.hidden, 1)
    XCTAssertFalse(f.coordinator.open(item.id))
    XCTAssertEqual(f.model.referenceOpenCount, 1)
    f.coordinator.setHidden(false)
    XCTAssertEqual(window.shown, 2)
    f.model.remove(item)
    f.coordinator.reconcile()
    XCTAssertEqual(window.dismissed, 1)
    XCTAssertEqual(f.model.referenceOpenCount, 0)
    XCTAssertTrue(
      try ReferenceWindowStore(file: f.model.root.appendingPathComponent("reference-windows.json"))
        .items.isEmpty)
    XCTAssertEqual(try Data(contentsOf: f.original), f.bytes)
  }
  @MainActor func testStaleImageAndNonfiniteDropPointCannotOpenWindow() throws {
    let f = try ReferenceFixture()
    defer { f.cleanup() }
    let item = try XCTUnwrap(f.model.items.first)
    XCTAssertFalse(f.coordinator.open(item.id, at: CGPoint(x: Double.nan, y: 0)))
    let owned = try XCTUnwrap(f.model.url(for: item))
    try FileManager.default.removeItem(at: owned)
    try FileManager.default.createSymbolicLink(at: owned, withDestinationURL: f.original)
    XCTAssertFalse(f.coordinator.open(item.id))
    XCTAssertTrue(f.factory.windows.isEmpty)
    XCTAssertEqual(try Data(contentsOf: f.original), f.bytes)
  }
  @MainActor func testPinDropTrashOnlyUnpinsAndReplayedPayloadDoesNothing() throws {
    let f = try ReferenceFixture(count: 2)
    defer { f.cleanup() }
    let firstID = try XCTUnwrap(f.model.pinnedImages.first?.id)
    let item = try XCTUnwrap(f.model.items.first(where: { $0.id == firstID }))
    let other = try XCTUnwrap(f.model.pinnedImages.last)
    let transaction = try XCTUnwrap(f.model.beginPinDrag(item.id, intent: .reference))
    XCTAssertTrue(f.model.completePinDrop(transaction.payload, target: .pin(other.id)))
    XCTAssertEqual(f.model.pinnedImages.last?.id, item.id)
    XCTAssertFalse(f.model.completePinDrop(transaction.payload, target: .trash))
    let trash = try XCTUnwrap(f.model.beginPinDrag(item.id, intent: .reference))
    XCTAssertTrue(f.model.completePinDrop(trash.payload, target: .trash))
    XCTAssertFalse(f.model.isPinned(item.id))
    XCTAssertEqual(f.model.items.count, 2)
    XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(f.model.url(for: item))), f.bytes)
    XCTAssertTrue(f.factory.windows.isEmpty)
  }
  @MainActor func testReferencePlacementAndCancelledOrCopyDragStaySeparate() throws {
    let f = try ReferenceFixture()
    defer { f.cleanup() }
    let item = try XCTUnwrap(f.model.items.first)
    let cancelled = try XCTUnwrap(f.model.beginPinDrag(item.id, intent: .reference))
    f.model.cancelPinDrag(nonce: cancelled.nonce)
    XCTAssertFalse(f.model.completePinDrop(cancelled.payload, target: .reference(.zero)))
    let copy = try XCTUnwrap(f.model.beginPinDrag(item.id, intent: .exportCopy))
    for target in [PinDropTarget.trash, .reference(.zero), .externalCopy] {
      XCTAssertFalse(f.model.completePinDrop(copy.payload, target: target))
    }
    f.model.cancelPinDrag(nonce: copy.nonce)
    let place = try XCTUnwrap(f.model.beginPinDrag(item.id, intent: .reference))
    XCTAssertTrue(
      f.model.completePinDrop(place.payload, target: .reference(CGPoint(x: 1500, y: 980))))
    XCTAssertEqual(f.model.referenceOpenCount, 1)
    XCTAssertTrue(f.model.isPinned(item.id))
    let window = try XCTUnwrap(f.factory.windows[item.id])
    XCTAssertTrue(CGRect(x: 12, y: 102, width: 1488, height: 835).contains(window.state.frame))
    XCTAssertEqual(try Data(contentsOf: f.original), f.bytes)
  }
  @MainActor func testCorruptSettingsArePreservedAndWindowStillWorksTemporarily() throws {
    let f = try ReferenceFixture()
    defer { f.cleanup() }
    f.coordinator.shutdown()
    let file = f.model.root.appendingPathComponent("reference-windows.json")
    let bytes = Data("invalid test metadata".utf8)
    try bytes.write(to: file)
    let factory = FakeReferenceFactory()
    let c = ReferenceWindowCoordinator(
      model: f.model, workAreas: { [CGRect(x: 0, y: 90, width: 1512, height: 859)] },
      factory: factory.make)
    XCTAssertTrue(c.open(try XCTUnwrap(f.model.items.first).id))
    c.flush()
    c.shutdown()
    XCTAssertEqual(try Data(contentsOf: file), bytes)
    // The original fixture's coordinator must not write its valid empty state over this test.
    f.model.referenceCoordinator = nil
    XCTAssertNotNil(f.model.referenceNotice)
  }
  @MainActor func testExportPromisesCopyWithoutOverwritingOrFollowingReplacedSource() throws {
    let f = try ReferenceFixture()
    defer { f.cleanup() }
    let item = try XCTUnwrap(f.model.items.first)
    let owned = try XCTUnwrap(f.model.url(for: item))
    let promise = ShelfCopyPromise(file: owned, title: item.title)
    let destination = f.root.appendingPathComponent("TEST-export.png")
    try promise.exportCopy(to: destination)
    XCTAssertEqual(try Data(contentsOf: destination), f.bytes)
    XCTAssertThrowsError(try promise.exportCopy(to: destination))
    try FileManager.default.removeItem(at: owned)
    try FileManager.default.createSymbolicLink(at: owned, withDestinationURL: f.original)
    XCTAssertThrowsError(
      try promise.exportCopy(to: f.root.appendingPathComponent("TEST-rejected.png")))
    XCTAssertEqual(try Data(contentsOf: f.original), f.bytes)
    XCTAssertEqual(try Data(contentsOf: destination), f.bytes)
  }
  @MainActor func testReadOnlyDragCannotSortOrUnpinButMayShowTemporaryReference() throws {
    let f = try ReferenceFixture()
    defer { f.cleanup() }
    let readonly = WorkbenchModel(root: f.model.root, storageWritable: false)
    let factory = FakeReferenceFactory()
    let c = ReferenceWindowCoordinator(
      model: readonly,
      workAreas: { [CGRect(x: 0, y: 90, width: 1512, height: 859)] }, factory: factory.make)
    readonly.referenceCoordinator = c
    defer { c.shutdown() }
    let id = try XCTUnwrap(readonly.items.first?.id)
    let transaction = try XCTUnwrap(readonly.beginPinDrag(id, intent: .reference))
    XCTAssertFalse(readonly.completePinDrop(transaction.payload, target: .trash))
    XCTAssertTrue(readonly.isPinned(id))
    XCTAssertTrue(
      readonly.completePinDrop(transaction.payload, target: .reference(CGPoint(x: 600, y: 400))))
    XCTAssertEqual(readonly.referenceOpenCount, 1)
    XCTAssertEqual(readonly.items.count, 1)
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: readonly.root.appendingPathComponent("reference-windows.json").path))
    XCTAssertEqual(try Data(contentsOf: f.original), f.bytes)
  }

  @MainActor func testNewReferenceSharesTheFourWindowBudgetWithPendingRestoration() throws {
    let f = try ReferenceFixture(count: 5)
    defer { f.cleanup() }
    let items = f.model.items
    for item in items.prefix(4) { XCTAssertTrue(f.coordinator.open(item.id)) }
    f.coordinator.shutdown()
    let model = WorkbenchModel(root: f.model.root)
    let factory = FakeReferenceFactory()
    let c = ReferenceWindowCoordinator(
      model: model,
      workAreas: { [CGRect(x: 0, y: 90, width: 1512, height: 859)] }, factory: factory.make)
    defer { c.shutdown() }
    XCTAssertTrue(c.open(items[4].id))
    XCTAssertEqual(model.referenceRestoreCount, 3)
    c.restore()
    c.flush()
    XCTAssertEqual(model.referenceOpenCount, 4)
    let store = try ReferenceWindowStore(
      file: model.root.appendingPathComponent("reference-windows.json"))
    XCTAssertEqual(store.items.filter(\.isOpen).count, 4)
    XCTAssertEqual(store.items.count, 5)
    XCTAssertEqual(try Data(contentsOf: f.original), f.bytes)
  }

}
