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
  var descriptionUpdates = 0
  init(
    _ state: ReferenceWindowState, _ changed: @escaping (ReferenceWindowState) -> Void,
    _ closed: @escaping () -> Void
  ) {
    self.state = state
    self.changed = changed
    self.closed = closed
  }
  func show() { shown += 1 }
  func place(at point: CGPoint, in areas: [CGRect]) {
    let size = state.frame.insetBy(dx: ReferenceFrameGeometry.border, dy: ReferenceFrameGeometry.border).size
    state.frame = ReferenceFrameGeometry.placed(state.frame, at: point, imageSize: size, in: areas)
    changed(state)
  }
  func hide() { hidden += 1 }
  func dismiss() { dismissed += 1 }
  func constrainToScreens() { constrained += 1 }
  func setImageDescription(_ description: String?) {
    imageDescription = description
    descriptionUpdates += 1
  }
  func userClose() { closed() }
}
@MainActor private final class FakeReferenceFactory {
  var windows: [UUID: FakeReferenceWindow] = [:]
  var lastDetails: ReferenceImageDetails?
  func make(
    _ state: ReferenceWindowState, _ model: WorkbenchModel, _ details: ReferenceImageDetails,
    _ changed: @escaping (ReferenceWindowState) -> Void, _ closed: @escaping () -> Void
  ) -> any ReferenceWindowHosting {
    lastDetails = details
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
  @MainActor func testReferenceDetailsOnlyAppearWhileHoveringTheSurface() async throws {
    let f = try ReferenceFixture()
    defer { f.cleanup() }
    let item = try XCTUnwrap(f.model.items.first)
    _ = NSApplication.shared
    let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 368, height: 248),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let surface = ReferenceImageSurface(model: f.model, id: item.id, pixelSize: CGSize(width: 4, height: 4),
      frameChanged: { _ in }, sizeChanged: { _ in }, close: { XCTFail("Unexpected close") })
    window.contentView = surface
    defer {
      surface.shutdown()
      window.contentView = nil
      window.close()
    }
    for _ in 0..<200 where surface.image == nil { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertNotNil(surface.image)
    let close = try XCTUnwrap(surface.subviews.first { $0 is NSButton })
    let button = CGPoint(x: close.frame.midX, y: close.frame.midY)
    let center = CGPoint(x: surface.bounds.midX, y: surface.bounds.midY)
    func event(_ point: CGPoint, _ kind: NSEvent.EventType = .mouseMoved) throws -> NSEvent {
      try XCTUnwrap(NSEvent.mouseEvent(with: kind, location: surface.convert(point, to: nil),
        modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
    }
    func snapshot() throws -> Data {
      let bitmap = try XCTUnwrap(surface.bitmapImageRepForCachingDisplay(in: surface.bounds))
      surface.cacheDisplay(in: surface.bounds, to: bitmap)
      return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }
    let menu = try XCTUnwrap(surface.menu(for: try event(center, .rightMouseDown)))
    let copy = try XCTUnwrap(menu.item(withTitle: "复制图片"))
    XCTAssertTrue(copy.isEnabled)
    XCTAssertTrue(copy.target === surface)
    XCTAssertTrue(surface.responds(to: try XCTUnwrap(copy.action)))
    XCTAssertEqual(menu.item(withTitle: "重新载入图片")?.isEnabled, true)
    XCTAssertEqual(menu.item(withTitle: "关闭参考图")?.isEnabled, true)
    let initial = try snapshot()
    let tags = "渐变 · 几何构成 · 色彩"
    surface.setImageDescription(tags)
    XCTAssertTrue(close.isHidden)
    XCTAssertEqual(try snapshot(), initial)
    surface.mouseEntered(with: try event(center))
    XCTAssertFalse(close.isHidden)
    let active = try snapshot()
    XCTAssertNotEqual(initial, active)
    surface.setImageDescription(nil)
    XCTAssertNotEqual(try snapshot(), active)
    surface.setImageDescription(tags)
    surface.mouseMoved(with: try event(button))
    XCTAssertFalse(close.isHidden)
    XCTAssertEqual(close.toolTip, "关闭参考图")
    surface.mouseMoved(with: try event(center))
    XCTAssertNil(close.toolTip)
    XCTAssertEqual(try snapshot(), active)
    surface.mouseExited(with: try event(center))
    XCTAssertTrue(close.isHidden)
    XCTAssertEqual(try snapshot(), initial)
    for point in [center, CGPoint(x: 2, y: center.y)] {
      surface.mouseMoved(with: try event(point))
      XCTAssertFalse(close.isHidden)
      surface.mouseDown(with: try event(point, .leftMouseDown))
      XCTAssertTrue(close.isHidden)
      let farther = CGPoint(x: point.x + 12, y: point.y + 5)
      surface.mouseDragged(with: try event(farther, .leftMouseDragged))
      XCTAssertTrue(close.isHidden)
      if point != center { XCTAssertEqual(try snapshot(), initial) }
      surface.mouseUp(with: try event(CGPoint(x: -5, y: -5), .leftMouseUp))
      XCTAssertTrue(close.isHidden)
      XCTAssertEqual(try snapshot(), initial)
    }
    XCTAssertFalse(window.isVisible)
  }

  @MainActor func testDropShowsVerifiedThumbnailImmediatelyThenRefinesAtTheSameAspect() async throws {
    let f = try ReferenceFixture()
    defer { f.cleanup() }
    let item = try XCTUnwrap(f.model.items.first)
    let file = try XCTUnwrap(f.model.pinnedFile(item.id))
    try TestRaster.writePNG(to: file, width: 2049, height: 983)
    let drag = try XCTUnwrap(f.model.beginPinDrag(item.id, intent: .reference, thumbnail: nil))
    XCTAssertTrue(f.model.completePinDrop(drag.transaction.payload, target: .reference(.zero)))
    let details = try XCTUnwrap(f.factory.lastDetails)
    XCTAssertTrue(details.thumbnail.image === drag.pixels)
    XCTAssertEqual(details.pixelSize, CGSize(width: 2049, height: 983))

    _ = NSApplication.shared
    let surface = ReferenceImageSurface(
      model: f.model, id: item.id, pixelSize: details.pixelSize, preview: details.thumbnail,
      frameChanged: { _ in }, sizeChanged: { _ in XCTFail("Refining the image must not move the frame") },
      close: {})
    defer { surface.shutdown() }
    surface.setFrameSize(CGSize(width: 401, height: 241))
    let firstFrame = surface.imageFrame
    XCTAssertEqual(firstFrame.width / firstFrame.height, 2049 / 983, accuracy: 0.00001)
    let first = try XCTUnwrap(surface.image)
    XCTAssertEqual(first.size.width, 96)
    for _ in 0..<200 where surface.image === first { try await Task.sleep(for: .milliseconds(5)) }
    let refined = try XCTUnwrap(surface.image)
    XCTAssertEqual(refined.size.width, 1600)
    XCTAssertEqual(surface.imageFrame, firstFrame)
    XCTAssertEqual(try Data(contentsOf: f.original), f.bytes)
  }

  @MainActor func testDropRechecksTheFileAfterDraggingBeforeShowingAnyThumbnail() throws {
    let f = try ReferenceFixture()
    defer { f.cleanup() }
    let item = try XCTUnwrap(f.model.items.first)
    let file = try XCTUnwrap(f.model.pinnedFile(item.id))
    let drag = try XCTUnwrap(f.model.beginPinDrag(item.id, intent: .reference, thumbnail: nil))
    try TestRaster.writePNG(to: file, width: 28, height: 65)
    XCTAssertTrue(f.model.completePinDrop(drag.transaction.payload, target: .reference(.zero)))
    let replacement = try XCTUnwrap(f.factory.lastDetails)
    XCTAssertFalse(replacement.thumbnail.image === drag.pixels)
    XCTAssertEqual(replacement.pixelSize, CGSize(width: 28, height: 65))
    XCTAssertTrue(f.coordinator.closeAllOpenWindows())
    let next = try XCTUnwrap(f.model.beginPinDrag(item.id, intent: .reference))
    try Data("broken".utf8).write(to: file, options: .atomic)
    XCTAssertFalse(f.model.completePinDrop(next.payload, target: .reference(.zero)))
    XCTAssertNil(f.model.activePinDrag)
    XCTAssertEqual(f.model.referenceOpenCount, 0)
    XCTAssertEqual(try Data(contentsOf: f.original), f.bytes)
  }

  @MainActor func testReferenceRetainsVisibleImageOnReactivationAndTracksRenamesAndReplacements() async throws {
    let f = try ReferenceFixture()
    defer { f.cleanup() }
    let item = try XCTUnwrap(f.model.items.first)
    _ = NSApplication.shared
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 160, height: 160),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let surface = ReferenceImageSurface(
      model: f.model, id: item.id, pixelSize: CGSize(width: 4, height: 4),
      frameChanged: { _ in }, sizeChanged: { _ in }, close: {})
    window.contentView = surface
    defer {
      surface.shutdown()
      window.contentView = nil
      window.close()
    }
    for _ in 0..<200 where surface.image == nil { try await Task.sleep(for: .milliseconds(5)) }
    let initial = try XCTUnwrap(surface.image)
    f.model.refreshImageViews()
    surface.refresh()
    XCTAssertTrue(initial === surface.image)

    try f.model.applyImageContentTitles([item.id: "玻璃器皿"], replacingExisting: true)
    let current = try XCTUnwrap(f.model.items.first)
    XCTAssertNotEqual(current.title, item.title)
    for _ in 0..<100 where window.title != current.title + " · 悬浮参考" {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(window.title, current.title + " · 悬浮参考")
    XCTAssertEqual(surface.accessibilityLabel(), "悬浮参考图：" + current.title)
    XCTAssertTrue(initial === surface.image)

    let file = try XCTUnwrap(f.model.url(for: current))
    let plan = try await MediaFormatConverter.prepare(file: file, kind: .images)
    let output = f.root.appendingPathComponent("converted.jpg")
    try await MediaFormatConverter.convert(file: file, version: plan.version, to: .image(.jpeg), output: output)
    let replacement = try f.model.commitFormatConversion(output, item: current, version: plan.version,
      destination: .replace)
    for _ in 0..<200 where surface.image == nil || surface.image === initial {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertNotNil(surface.image)
    XCTAssertFalse(initial === surface.image)
    XCTAssertEqual(window.title, replacement.item.title + " · 悬浮参考")
    XCTAssertEqual(surface.accessibilityLabel(), "悬浮参考图：" + replacement.item.title)

    let converted = try XCTUnwrap(f.model.url(for: replacement.item))
    let validPixels = try Data(contentsOf: converted)
    surface.setImageDescription("玻璃")
    XCTAssertEqual(surface.accessibilityHelp(), "玻璃")
    try Data("invalid".utf8).write(to: converted, options: .atomic)
    f.model.refreshImageViews()
    for _ in 0..<200 where surface.image != nil { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertNil(surface.image, "A failed replacement must not leave the old image visible")
    XCTAssertEqual(surface.accessibilityHelp(), ReferenceMissingImageBadge.help)
    let center = CGPoint(x: surface.bounds.midX, y: surface.bounds.midY)
    let hover = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: center, modifierFlags: [],
      timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
    surface.mouseMoved(with: hover)
    func help(at point: CGPoint) -> String {
      surface.view(surface, stringForToolTip: 0, point: point, userData: nil)
    }
    XCTAssertEqual(help(at: center), "右键可重新载入图片")
    XCTAssertEqual(help(at: CGPoint(x: 3, y: center.y)), "")
    XCTAssertEqual(help(at: ReferenceFrameGeometry.badgeRect(in: surface.bounds).origin), "")
    surface.mouseExited(with: hover)
    XCTAssertEqual(help(at: center), "")
    surface.mouseMoved(with: hover)
    try validPixels.write(to: converted, options: .atomic)
    f.model.refreshImageViews()
    for _ in 0..<200 where surface.image == nil { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertNotNil(surface.image)
    XCTAssertEqual(surface.accessibilityHelp(), "玻璃")
    XCTAssertEqual(help(at: center), "")
    XCTAssertFalse(window.isVisible)
    XCTAssertEqual(try Data(contentsOf: f.original), f.bytes)
  }

  @MainActor func testDroppingTheSamePinAgainPlacesItsExistingWindowWithoutLosingScale() throws {
    let f = try ReferenceFixture(count: 4)
    defer { f.cleanup() }
    let model = f.model
    for pin in model.pinnedImages { XCTAssertTrue(model.openReference(pin.id)) }
    let id = try XCTUnwrap(model.pinnedImages.first?.id)
    let window = try XCTUnwrap(f.factory.windows[id])
    let original = CGRect(x: 114, y: 158, width: 184, height: 184)
    window.state.frame = original
    window.changed(window.state)
    let point = CGPoint(x: 845, y: 568)
    let target = PinDropTarget.reference(point)
    let drag = try XCTUnwrap(model.beginPinDrag(id, intent: .reference))
    XCTAssertEqual(model.pinDropAction(drag.payload, target: target), .reference(id, point))
    XCTAssertEqual(window.state.frame, original)
    XCTAssertTrue(model.completePinDrop(drag.payload, target: target))
    XCTAssertEqual(model.referenceOpenCount, 4)
    XCTAssertTrue(window === f.factory.windows[id])
    XCTAssertEqual(window.state.frame.size, original.size)
    XCTAssertEqual(window.state.frame.midX, point.x, accuracy: 0.01)
    XCTAssertEqual(window.state.frame.midY, point.y, accuracy: 0.01)
    let placed = window.state.frame
    XCTAssertTrue(model.openReference(id))
    XCTAssertFalse(model.openReference(id, at: CGPoint(x: CGFloat.nan, y: 20)))
    XCTAssertEqual(window.state.frame, placed)
    f.coordinator.flush()
    let store = try ReferenceWindowStore(file: model.root.appendingPathComponent("reference-windows.json"))
    XCTAssertEqual(store.items.first(where: { $0.id == id })?.frame, placed)
    XCTAssertEqual(try Data(contentsOf: f.original), f.bytes)
  }

  @MainActor func testFullReferenceSetOnlyBlocksNewWindowsAndUpdatesPinHelpWhenSpaceReturns() throws {
    let f = try ReferenceFixture(count: 5)
    defer { f.cleanup() }
    let model = f.model
    let pins = model.pinnedImages
    guard pins.count == 5 else { return XCTFail("Missing test pins") }
    let existing = pins[0]
    let other = pins[4]
    let tile = PinDragSourceView(model: model, id: other.id, title: other.title, click: {})
    XCTAssertEqual(tile.toolTip, other.title)
    for pin in pins.prefix(4) { XCTAssertTrue(f.coordinator.open(pin.id)) }
    XCTAssertEqual(model.referenceAction(for: existing.id), .show)
    XCTAssertEqual(model.referenceAction(for: other.id), .full)
    tile.updateTitle(other.title)
    XCTAssertTrue(tile.toolTip?.contains("请先关闭一张") == true)
    let menu = try XCTUnwrap(tile.pinMenu())
    XCTAssertEqual(menu.item(withTitle: ReferenceAction.full.menuTitle)?.isEnabled, false)
    XCTAssertEqual(menu.item(withTitle: "取消固定")?.isEnabled, true)
    let showTile = PinDragSourceView(model: model, id: existing.id, title: existing.title, click: {})
    XCTAssertEqual(showTile.pinMenu()?.item(withTitle: ReferenceAction.show.menuTitle)?.isEnabled, true)
    let drag = try XCTUnwrap(model.beginPinDrag(other.id, intent: .reference))
    let point = CGPoint(x: 135, y: 411)
    XCTAssertEqual(model.pinDropAction(drag.payload, target: .reference(point)), .none)
    XCTAssertEqual(model.pinDropAction(drag.payload, target: .pin(existing.id)), .reorder(other.id, existing.id))
    XCTAssertEqual(model.pinDropAction(drag.payload, target: .trash), .unpin(other.id))
    XCTAssertFalse(model.completePinDrop(drag.payload, target: .reference(point)))
    XCTAssertNil(model.activePinDrag)
    XCTAssertEqual(model.referenceNotice, ReferenceAction.full.unavailableReason)
    XCTAssertEqual(model.pinnedImages, pins)
    f.factory.windows[existing.id]?.userClose()
    tile.updateTitle(other.title)
    XCTAssertEqual(tile.toolTip, other.title)
    XCTAssertNil(model.referenceNotice)
    XCTAssertEqual(tile.pinMenu()?.item(withTitle: ReferenceAction.open.menuTitle)?.isEnabled, true)
    XCTAssertTrue(model.openReference(other.id))
    XCTAssertEqual(model.referenceOpenCount, 4)
  }

  @MainActor func testSavedDescriptionsFollowIndividualOpenReferenceWindows() throws {
    let f = try ReferenceFixture(count: 2)
    defer { f.cleanup() }
    let items = f.model.items
    let old = "淡绿色椭圆与粉色矩形在深紫色背景上并置。"
    let short = "插画 · 几何 · 扁平"
    f.coordinator.updateImageTags([items[0].id: [old]])
    for item in items { XCTAssertTrue(f.coordinator.open(item.id)) }
    let first = try XCTUnwrap(f.factory.windows[items[0].id])
    let second = try XCTUnwrap(f.factory.windows[items[1].id])
    XCTAssertEqual(first.imageDescription, old)
    XCTAssertNil(second.imageDescription)
    f.coordinator.updateImageTags([items[0].id: [old], items[1].id: ["插画", "几何", "扁平", "冬季"]])
    XCTAssertEqual(first.imageDescription, old)
    XCTAssertEqual(second.imageDescription, short)
    XCTAssertEqual(first.descriptionUpdates, 1)
    XCTAssertEqual(second.descriptionUpdates, 2)
    f.coordinator.updateImageTags([items[0].id: [old], items[1].id: ["插画", "几何", "扁平", "夏季"],
      UUID(): ["其他素材"]])
    XCTAssertEqual(second.descriptionUpdates, 2, "Unrelated and search-only tags should not redraw the window")
    f.coordinator.updateImageTags([items[1].id: ["夏季", "插画", "几何", "扁平"]])
    XCTAssertNil(first.imageDescription)
    XCTAssertEqual(second.imageDescription, "夏季 · 插画 · 几何")
    XCTAssertEqual(second.descriptionUpdates, 3)
    XCTAssertEqual(first.shown, 1, "Updating text must not reorder or recreate an open reference")
    XCTAssertEqual(second.shown, 1)
    first.userClose()
    f.coordinator.updateImageTags([items[0].id: ["重新打开", "新标签"]])
    XCTAssertEqual(first.descriptionUpdates, 2)
    XCTAssertTrue(f.coordinator.open(items[0].id))
    XCTAssertEqual(f.factory.windows[items[0].id]?.imageDescription, "重新打开 · 新标签")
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
    XCTAssertEqual(f.model.pinDropAction(lockedDrop.payload, target: .reference(point)), .none)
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
    XCTAssertEqual(f.model.pinDropAction(placement.payload, target: .reference(point)), .reference(next.id, point))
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
