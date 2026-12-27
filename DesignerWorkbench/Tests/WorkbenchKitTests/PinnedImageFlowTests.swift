import AppKit
import IslandCore
import XCTest

@testable import WorkbenchKit

final class PinnedImageFlowTests: XCTestCase {
  func testIslandPreviewStaysCompactAndFitsTheOriginalAspectRatio() {
    let desktop = CGSize(width: 1440, height: 900)
    for ratio: CGFloat in [1, 1.5, 2.0 / 3, 16.0 / 9, 1.0 / 4, 6] {
      let size = IslandPreviewLayout.size(aspectRatio: ratio, available: desktop)
      XCTAssertEqual(size.width / ratio, size.height, accuracy: 0.5)
      XCTAssertTrue(size.width == 480 || size.height == 400)
    }
    XCTAssertEqual(IslandPreviewLayout.size(aspectRatio: 1.5, available: desktop), CGSize(width: 480, height: 320))
    XCTAssertEqual(IslandPreviewLayout.size(aspectRatio: 0.8, available: desktop), CGSize(width: 320, height: 400))
    XCTAssertEqual(IslandPreviewLayout.size(aspectRatio: 1, available: desktop), CGSize(width: 400, height: 400))
  }

  func testIslandPreviewKeepsCloseAndUnpinSeparateOnNarrowImages() {
    let small = CGSize(width: 640, height: 480)
    let wide = IslandPreviewLayout.size(aspectRatio: 100, available: small)
    let narrow = IslandPreviewLayout.size(aspectRatio: 0.01, available: small)
    XCTAssertEqual(wide, CGSize(width: 384, height: 80))
    XCTAssertEqual(narrow, CGSize(width: 100, height: 288))
    let controlsWidth = 2 * IslandPreviewLayout.buttonSize + 3 * IslandPreviewLayout.inset
    XCTAssertGreaterThanOrEqual(narrow.width, controlsWidth)
  }

  @MainActor func testStripFillsTheShortSideAtHoverScaleAndBoundsPanoramas() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let target = Int(ceil(PinnedStripMetrics.thumbnail * PinThumbnailSizing.hoverScale * 2))
    XCTAssertEqual(PinThumbnailSizing.pixelLimit(for: nil), target)
    for (width, height) in [(320, 320), (640, 360), (360, 640), (960, 120), (120, 960)] {
      let file = root.appendingPathComponent("\(width)-\(height).png")
      try TestRaster.writePNG(to: file, width: width, height: height)
      var state = PinImageState.loading
      let request = ThumbnailRequest(file: file)
      await state.load(request, maxPixelSize: PinThumbnailSizing.maxLongEdge, fillsPin: true) { state = $0 }
      let image = try XCTUnwrap(state.thumbnail?.image)
      let long = max(image.width, image.height)
      XCTAssertLessThanOrEqual(long, 288)
      if max(width, height) > min(width, height) * 3 {
        XCTAssertEqual(long, 288)
      } else {
        XCTAssertGreaterThanOrEqual(min(image.width, image.height), target - 1)
      }
      let refreshed = ThumbnailRequest(file: file, revision: 1)
      await state.load(refreshed, maxPixelSize: PinThumbnailSizing.maxLongEdge, fillsPin: true) {
        XCTAssertTrue($0.thumbnail?.image === image)
      }
    }
  }

  @MainActor func testPinPressUsesTheVisibleThumbnailAndOnlyChangesTabForAValidPreview() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root)
    let source = root.appendingPathComponent("sample.png")
    try TestRaster.writePNG(to: source, width: 304, height: 170)
    XCTAssertTrue(model.importDroppedFile(source, pinImage: true))
    let pin = try XCTUnwrap(model.pinnedImages.first)
    let file = try XCTUnwrap(model.pinnedFile(pin.id))
    let preview = try XCTUnwrap(PinDragThumbnail.verified(for: file, revision: model.assetRevision, reusing: nil))
    var expansions = 0
    let tile = PinDragSourceView(model: model, id: pin.id, title: pin.title, click: { expansions += 1 })
    tile.updateImage(.ready(preview))
    model.selectedTab = 4
    model.clipboardQuery = "字体"
    model.shelfQuery = "排版"
    let drag = try XCTUnwrap(model.beginPinDrag(pin.id, intent: .reference))
    XCTAssertFalse(tile.accessibilityPerformPress())
    XCTAssertEqual(expansions, 0)
    model.cancelPinDrag(nonce: drag.nonce)
    XCTAssertTrue(tile.accessibilityPerformPress())
    XCTAssertEqual(expansions, 1)
    XCTAssertEqual(model.selectedTab, 1)
    XCTAssertEqual(model.shelfQuery, "排版")
    XCTAssertEqual(model.previewingImage?.id, pin.id)
    XCTAssertTrue(model.previewPlaceholder?.image === preview.image)
    model.previewingImage = nil
    XCTAssertNil(model.previewPlaceholder)

    model.selectedTab = 4
    try Data("broken".utf8).write(to: file, options: .atomic)
    XCTAssertTrue(tile.accessibilityPerformPress())
    XCTAssertNil(model.previewingImage)
    XCTAssertNil(model.previewPlaceholder)
    XCTAssertNotNil(model.error)
    XCTAssertEqual(model.selectedTab, 4)
    XCTAssertEqual(model.clipboardQuery, "字体")
    XCTAssertEqual(model.shelfQuery, "排版")
    XCTAssertTrue(model.unpin(pin.id))
    XCTAssertFalse(tile.accessibilityPerformPress())
    XCTAssertFalse(model.pin(try XCTUnwrap(model.items.first), preview: preview))
  }

  @MainActor func testPinRetainsUnchangedPixelsAndExplainsAnUnreadableSourceUntilRestored() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root)
    let source = root.appendingPathComponent("sample.png")
    try TestRaster.writePNG(to: source, width: 224, height: 160)
    XCTAssertTrue(model.importDroppedFile(source, pinImage: true))
    let pin = try XCTUnwrap(model.pinnedImages.first)
    let file = try XCTUnwrap(model.pinnedFile(pin.id))
    let tile = PinDragSourceView(model: model, id: pin.id, title: pin.title, click: {})
    var state = PinImageState.loading
    func refresh() async {
      model.refreshImageViews()
      let next = ThumbnailRequest(file: file, revision: model.assetRevision)
      await state.load(next, maxPixelSize: 96) {
        state = $0
        tile.updateImage($0)
      }
    }
    await refresh()
    let first = try XCTUnwrap(tile.thumbnail)
    model.refreshImageViews()
    let current = ThumbnailRequest(file: file, revision: model.assetRevision)
    await state.load(current, maxPixelSize: 96) {
      XCTAssertTrue($0.thumbnail?.image === first.image)
      state = $0
      tile.updateImage($0)
    }
    XCTAssertEqual(tile.thumbnail?.request, current)
    XCTAssertEqual(tile.toolTip, pin.title)

    try Data("broken".utf8).write(to: file, options: .atomic)
    await refresh()
    XCTAssertNil(tile.thumbnail)
    XCTAssertEqual(tile.toolTip, pin.title + "\n无法读取图片")
    XCTAssertEqual(tile.accessibilityHelp(), "无法读取图片")
    let menu = try XCTUnwrap(tile.pinMenu())
    XCTAssertEqual(menu.item(withTitle: "复制图片")?.isEnabled, false)
    XCTAssertEqual(menu.item(withTitle: ReferenceAction.open.menuTitle)?.isEnabled, false)
    XCTAssertEqual(menu.item(withTitle: ReferenceAction.open.menuTitle)?.toolTip, "无法读取图片")
    XCTAssertEqual(menu.item(withTitle: "取消固定")?.isEnabled, true)
    try TestRaster.writePNG(to: file, variant: 1, width: 40, height: 80)
    await refresh()
    XCTAssertEqual(tile.thumbnail?.image.width, 40)
    XCTAssertEqual(tile.toolTip, pin.title)
    XCTAssertEqual(tile.pinMenu()?.item(withTitle: ReferenceAction.open.menuTitle)?.isEnabled, true)
  }

  @MainActor func testDragSharesOnlyTheCurrentTilePixelsAndRechecksTheSource() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? files.removeItem(at: root) }
    let model = WorkbenchModel(root: root)
    let source = root.appendingPathComponent("source.png")
    try TestRaster.writePNG(to: source, width: 80, height: 45)
    XCTAssertTrue(model.importDroppedFile(source, pinImage: true))
    let pin = try XCTUnwrap(model.pinnedImages.first)
    let file = try XCTUnwrap(model.pinnedFile(pin.id))
    let thumbnail = PinDragThumbnail(request: ThumbnailRequest(file: file, revision: model.assetRevision),
      image: try XCTUnwrap(ThumbnailLoader.load(file)))
    for intent in [PinDragIntent.reference, .exportCopy] {
      let start = try XCTUnwrap(model.beginPinDrag(pin.id, intent: intent, thumbnail: thumbnail))
      XCTAssertTrue(start.pixels === thumbnail.image)
      XCTAssertEqual(start.file, file)
      XCTAssertEqual(model.activePinDrag, start.transaction)
      model.cancelPinDrag()
    }
    model.refreshImageViews()
    let refreshed = try XCTUnwrap(model.beginPinDrag(pin.id, intent: .reference, thumbnail: thumbnail))
    XCTAssertFalse(refreshed.pixels === thumbnail.image)
    model.cancelPinDrag()

    let old = PinDragThumbnail(request: ThumbnailRequest(file: file, revision: model.assetRevision),
      image: refreshed.pixels)
    try TestRaster.writePNG(to: file, width: 24, height: 64)
    let replaced = try XCTUnwrap(model.beginPinDrag(pin.id, intent: .reference, thumbnail: old))
    XCTAssertEqual(replaced.pixels.width, 24)
    XCTAssertEqual(replaced.pixels.height, 64)
    model.cancelPinDrag()

    try Data("invalid".utf8).write(to: file, options: .atomic)
    XCTAssertNil(model.beginPinDrag(pin.id, intent: .reference, thumbnail: old))
    try files.removeItem(at: file)
    try files.createSymbolicLink(at: file, withDestinationURL: source)
    XCTAssertNil(model.beginPinDrag(pin.id, intent: .exportCopy, thumbnail: old))
    XCTAssertNil(model.activePinDrag)
  }

  @MainActor func testPinRestartUnpinAndRemoveKeepOriginalBytes() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("TEST-reference.png")
    try TestRaster.writePNG(to: file)
    let original = try Data(contentsOf: file)
    let state = root.appendingPathComponent("state")
    let model = WorkbenchModel(root: state)
    XCTAssertTrue(model.importFile(file))
    let item = try XCTUnwrap(model.items.first)
    XCTAssertTrue(model.pin(item))
    let copy = try XCTUnwrap(model.url(for: item))
    let reopened = WorkbenchModel(root: state)
    XCTAssertEqual(reopened.pinnedImages.map(\.id), [item.id])
    reopened.unpin(item.id)
    XCTAssertEqual(reopened.items.count, 1)
    XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
    XCTAssertEqual(try Data(contentsOf: file), original)
    XCTAssertTrue(reopened.pin(item))
    reopened.remove(item)
    XCTAssertTrue(reopened.pinnedImages.isEmpty)
    XCTAssertEqual(try Data(contentsOf: file), original)
  }
  @MainActor func testMissingPinnedSourceRemainsVisibleAsAnInvalidReference() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("TEST.png")
    try TestRaster.writePNG(to: file)
    let state = root.appendingPathComponent("state")
    let model = WorkbenchModel(root: state)
    XCTAssertTrue(model.importFile(file))
    let item = try XCTUnwrap(model.items.first)
    XCTAssertTrue(model.pin(item))
    try FileManager.default.removeItem(at: try XCTUnwrap(model.url(for: item)))
    let reopened = WorkbenchModel(root: state)
    XCTAssertEqual(reopened.pinnedImages.count, 1)
    XCTAssertNil(reopened.pinnedFile(item.id))
    let tile = PinDragSourceView(model: reopened, id: item.id, title: item.title, click: {})
    let menu = try XCTUnwrap(tile.pinMenu())
    XCTAssertEqual(menu.item(withTitle: "打开悬浮参考图")?.isEnabled, false)
    XCTAssertEqual(menu.item(withTitle: "取消固定")?.isEnabled, true)
    reopened.previewPinnedImage(item.id)
    XCTAssertNil(reopened.previewingImage)
    XCTAssertNotNil(reopened.error)
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
  }
  @MainActor func testPinMenuTracksReorderingAndIgnoresPendingClipboardPositions() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("TEST-menu.png")
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    for variant in 0..<2 {
      try TestRaster.writePNG(to: file, variant: variant)
      XCTAssertTrue(model.importDroppedFile(file, pinImage: true))
    }
    let first = try XCTUnwrap(model.pinnedImages.first)
    let tile = PinDragSourceView(model: model, id: first.id, title: first.title, click: {})
    XCTAssertEqual(tile.toolTip, first.title)
    tile.updateTitle("新名称")
    XCTAssertEqual(tile.toolTip, "新名称")
    XCTAssertEqual(tile.accessibilityLabel(), "固定图片：新名称")
    let left = try XCTUnwrap(tile.pinMenu())
    XCTAssertFalse(left.autoenablesItems)
    let copy = try XCTUnwrap(left.item(withTitle: "复制图片"))
    XCTAssertTrue(copy.isEnabled)
    XCTAssertTrue(copy.target === tile)
    XCTAssertTrue(tile.responds(to: try XCTUnwrap(copy.action)))
    XCTAssertEqual(left.item(withTitle: "向左移")?.isEnabled, false)
    XCTAssertEqual(left.item(withTitle: "向右移")?.isEnabled, true)
    model.movePin(first.id, by: 1)

    try TestRaster.writePNG(to: file, variant: 2)
    XCTAssertTrue(try model.saveClipboardContents(.image(Data(contentsOf: file))))
    let pending = try XCTUnwrap(model.clipboardIntents.first)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    XCTAssertTrue(model.copyPinnedImage(pending.clipboardID, to: board))
    XCTAssertNotNil(board.data(forType: .png))
    XCTAssertEqual(model.clipboardIntents.first?.clipboardID, pending.clipboardID)
    XCTAssertEqual(model.items.count, 2)
    let right = try XCTUnwrap(tile.pinMenu())
    XCTAssertEqual(right.item(withTitle: "向左移")?.isEnabled, true)
    XCTAssertEqual(right.item(withTitle: "向右移")?.isEnabled, false)
    let drag = try XCTUnwrap(model.beginPinDrag(first.id, intent: .reference))
    XCTAssertEqual(model.pinDropAction(drag.payload, target: .pin(pending.clipboardID)), .none)
    XCTAssertFalse(model.completePinDrop(drag.payload, target: .pin(pending.clipboardID)))
    model.cancelPinDrag()

    model.libraryOperationActive = true
    let busy = try XCTUnwrap(tile.pinMenu())
    XCTAssertEqual(busy.item(withTitle: "打开悬浮参考图")?.isEnabled, true)
    XCTAssertEqual(busy.item(withTitle: "向左移")?.isEnabled, false)
    XCTAssertEqual(busy.item(withTitle: "取消固定")?.isEnabled, false)
    model.libraryOperationActive = false
    model.unpin(first.id)
    XCTAssertNil(tile.pinMenu())
  }

  @MainActor func testCopyPinAndDeletedImagePreservesOriginalDimensionsAndLibraryState() throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let file = root.appendingPathComponent("picture.png")
    try TestRaster.writePNG(to: file, width: 1800, height: 900)
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    XCTAssertTrue(model.importDroppedFile(file, pinImage: true))
    let item = try XCTUnwrap(model.items.first)
    XCTAssertTrue(model.copyPinnedImage(item.id, to: board))
    let png = try XCTUnwrap(board.data(forType: .png))
    let bitmap = try XCTUnwrap(NSBitmapImageRep(data: png))
    XCTAssertEqual(bitmap.pixelsWide, 1800)
    XCTAssertEqual(bitmap.pixelsHigh, 900)
    XCTAssertNil(board.string(forType: .fileURL))
    XCTAssertTrue(ClipboardWriter.isOwnWrite(board.changeCount, on: board))
    XCTAssertEqual(model.items, [item])
    XCTAssertTrue(model.unpin(item.id))
    let revision = board.changeCount
    XCTAssertFalse(model.copyPinnedImage(item.id, to: board))
    XCTAssertEqual(board.changeCount, revision)
    model.remove(item)
    let deleted = try XCTUnwrap(model.deletedItems.first)
    board.clearContents()
    XCTAssertTrue(model.copyImage(deleted.item, to: board, deleted: deleted))
    XCTAssertEqual(board.data(forType: .png), png)
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertEqual(model.deletedItems, [deleted])
    XCTAssertTrue(model.restoreDeleted(item.id))
    let restoredRevision = board.changeCount
    XCTAssertFalse(model.copyImage(deleted.item, to: board, deleted: deleted))
    XCTAssertEqual(board.changeCount, restoredRevision)
  }

  @MainActor func testInternalReorderDropCannotImportADuplicateImage() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root)
    let provider = NSItemProvider()
    provider.registerDataRepresentation(
      forTypeIdentifier: PinnedImageDrag.typeIdentifier, visibility: .ownProcess
    ) { done in
      done(Data(UUID().uuidString.utf8), nil)
      return nil
    }
    provider.registerDataRepresentation(forTypeIdentifier: "public.png", visibility: .all) { done in
      done(Data(), nil)
      return nil
    }
    XCTAssertFalse(WorkbenchDropReceiver.accept([provider], model: model))
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertEqual(model.pendingImports, 0)
  }
  @MainActor func testClearRemovesPinReferencesAndReadOnlyCannotPin() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("TEST.png")
    try TestRaster.writePNG(to: file)
    let state = root.appendingPathComponent("state")
    let model = WorkbenchModel(root: state)
    XCTAssertTrue(model.importFile(file))
    let item = try XCTUnwrap(model.items.first)
    let readonly = WorkbenchModel(root: state, storageWritable: false)
    XCTAssertFalse(readonly.pin(item))
    XCTAssertEqual(readonly.pinActionUnavailableReason(for: item.id), "资料库不可写")
    XCTAssertEqual(model.pinActionUnavailableReason(for: item.id, imageIssue: "正在读取图片"), "正在读取图片")
    XCTAssertTrue(model.pin(item))
    model.libraryOperationActive = true
    XCTAssertEqual(model.pinActionUnavailableReason(for: item.id), "资料库操作进行中")
    model.libraryOperationActive = false
    XCTAssertNil(model.pinActionUnavailableReason(for: item.id, imageIssue: "无法读取图片"))
    model.clear()
    XCTAssertTrue(model.pinnedImages.isEmpty)
    XCTAssertTrue(WorkbenchModel(root: state).pinnedImages.isEmpty)
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
  }
  @MainActor func testSessionCountsAndPreviewGuardFollowImageState() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let image = root.appendingPathComponent("TEST-session.png")
    try TestRaster.writePNG(to: image)
    let session = WorkbenchSession(root: root.appendingPathComponent("state"))
    defer { session.shutdown() }
    XCTAssertTrue(session.model.importFile(image))
    let item = try XCTUnwrap(session.model.items.first)
    XCTAssertTrue(session.model.pin(item))
    XCTAssertEqual(session.pinnedImageCount, 1)
    session.model.previewPinnedImage(item.id)
    XCTAssertTrue(session.isPresentingDialog)
    session.model.previewingImage = nil
    XCTAssertFalse(session.isPresentingDialog)
    session.model.unpin(item.id)
    XCTAssertEqual(session.pinnedImageCount, 0)
    XCTAssertEqual(session.itemCount, 1)
  }
  @MainActor func testMisnamedFileCannotBecomePinnedImage() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("TEST-not-an-image.png")
    try Data("invalid image bytes".utf8).write(to: file)
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    XCTAssertTrue(model.importFile(file))
    XCTAssertFalse(model.pin(try XCTUnwrap(model.items.first)))
    XCTAssertTrue(model.pinnedImages.isEmpty)
    XCTAssertEqual(model.items.count, 1)
  }

  @MainActor func testExportAvailabilityAndCopyKeepThePinnedOriginal() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? files.removeItem(at: root) }
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    let source = root.appendingPathComponent("sample.png")
    try TestRaster.writePNG(to: source)
    let state = root.appendingPathComponent("state")
    let model = WorkbenchModel(root: state)
    let item = try XCTUnwrap(model.saveImportedFile(source)?.item)
    XCTAssertTrue(model.pin(item))
    XCTAssertNil(model.exportUnavailableReason(for: item))
    let copy = root.appendingPathComponent("copy.png")
    model.libraryOperationActive = true
    XCTAssertEqual(model.exportUnavailableReason(for: item), "资料库操作进行中")
    XCTAssertFalse(model.exportOwnedCopy(item, to: copy, move: false))
    XCTAssertFalse(files.fileExists(atPath: copy.path))
    model.libraryOperationActive = false
    model.error = nil
    let readonly = WorkbenchModel(root: state, storageWritable: false)
    XCTAssertEqual(readonly.exportUnavailableReason(for: item), "资料库不可写")
    XCTAssertTrue(model.exportOwnedCopy(item, to: copy, move: false))
    XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: source))
    XCTAssertEqual(model.items, [item])
    XCTAssertTrue(model.isPinned(item.id))
    XCTAssertTrue(model.deletedItems.isEmpty)
    let owned = try XCTUnwrap(model.url(for: item))
    try files.removeItem(at: owned)
    XCTAssertEqual(model.exportUnavailableReason(for: item), "无法读取素材文件")
    try files.copyItem(at: source, to: owned)
    XCTAssertNil(model.exportUnavailableReason(for: item))
  }

  @MainActor func testMovingOwnedCopyOutAlsoRemovesItsPin() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let source = root.appendingPathComponent("TEST-original.png")
    try TestRaster.writePNG(to: source)
    let bytes = try Data(contentsOf: source)
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    XCTAssertTrue(model.importFile(source))
    let item = try XCTUnwrap(model.items.first)
    XCTAssertTrue(model.pin(item))
    let target = root.appendingPathComponent("TEST-exported.png")
    XCTAssertTrue(model.exportOwnedCopy(item, to: target, move: true))
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertTrue(model.pinnedImages.isEmpty)
    XCTAssertEqual(model.deletedItems.map(\.id), [item.id])
    XCTAssertTrue(try XCTUnwrap(model.deletedItems.first).wasPinned)
    XCTAssertNotNil(model.exportUnavailableReason(for: item))
    XCTAssertEqual(try Data(contentsOf: target), bytes)
    XCTAssertEqual(try Data(contentsOf: source), bytes)
    let reopened = WorkbenchModel(root: model.root)
    XCTAssertTrue(reopened.restoreDeleted(item.id))
    XCTAssertTrue(reopened.isPinned(item.id))
    XCTAssertEqual(try Data(contentsOf: target), bytes)
  }

  @MainActor func testMovingPinnedFileReportsSuccessfulExportIfThePinIndexCannotBeWritten() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? files.removeItem(at: root) }
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    let source = root.appendingPathComponent("sample.png")
    try TestRaster.writePNG(to: source)
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    let item = try XCTUnwrap(model.saveImportedFile(source)?.item)
    XCTAssertTrue(model.pin(item))
    let index = model.root.appendingPathComponent("pinned-images.json")
    try files.moveItem(at: index, to: root.appendingPathComponent("saved-index.json"))
    try files.createDirectory(at: index, withIntermediateDirectories: false)
    let target = root.appendingPathComponent("export.png")
    XCTAssertTrue(model.exportOwnedCopy(item, to: target, move: true))
    XCTAssertEqual(try Data(contentsOf: target), try Data(contentsOf: source))
    XCTAssertEqual(model.deletedItems.map(\.id), [item.id])
    XCTAssertTrue(model.pinnedImages.isEmpty)
    XCTAssertNil(model.error)
    XCTAssertTrue(model.shelfNotice?.contains("图钉状态未能保存") == true)
  }

  @MainActor func testPinIntentAndPreviewFollowCommittedChanges() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let image = root.appendingPathComponent("TEST.png")
    try TestRaster.writePNG(to: image)
    let session = WorkbenchSession(root: root.appendingPathComponent("state"))
    defer { session.shutdown() }
    let model = session.model
    for variant in 0..<3 {
      try TestRaster.writePNG(to: image, variant: variant)
      XCTAssertTrue(model.importFile(image))
    }
    let items = model.items
    for item in items { XCTAssertTrue(model.pin(item)) }
    XCTAssertEqual(session.pinRequestRevision, 3)
    XCTAssertTrue(model.pin(items[0]))
    XCTAssertEqual(session.pinRequestRevision, 3)
    model.previewPinnedImage(items[0].id)
    model.movePin(items[0].id, to: items[2].id)
    XCTAssertEqual(model.pinnedImages.last?.id, items[0].id)
    model.unpin(items[0].id)
    XCTAssertEqual(model.previewingImage, items[0])
    XCTAssertEqual(session.pinRequestRevision, 3)
    model.remove(items[1])
    XCTAssertEqual(model.previewingImage, items[0])
    model.remove(items[0])
    XCTAssertNil(model.previewingImage)
    model.previewPinnedImage(items[2].id)
    model.previewPinnedImage(UUID())
    XCTAssertNil(model.previewingImage)
    model.previewPinnedImage(items[2].id)
    model.clear()
    XCTAssertNil(model.previewingImage)
    XCTAssertEqual(session.pinRequestRevision, 3)
    XCTAssertTrue(FileManager.default.fileExists(atPath: image.path))
  }

  @MainActor func testFailedRemovalKeepsPreviewAndPin() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let image = root.appendingPathComponent("TEST.png")
    try TestRaster.writePNG(to: image)
    var writable = true
    let model = WorkbenchModel(
      root: root.appendingPathComponent("state"), writeAccess: { writable })
    XCTAssertTrue(model.importFile(image))
    let item = try XCTUnwrap(model.items.first)
    XCTAssertTrue(model.pin(item))
    model.previewPinnedImage(item.id)
    writable = false
    model.remove(item)
    model.unpin(item.id)
    XCTAssertFalse(model.pin(item))
    XCTAssertEqual(model.previewingImage, item)
    XCTAssertEqual(model.pinnedImages.map(\.id), [item.id])
    XCTAssertEqual(model.pinRequestRevision, 1)
  }

  @MainActor func testFunctionSelectionRejectsInvalidIndicesAndActiveDialogs() {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let session = WorkbenchSession(root: root)
    defer { session.shutdown() }
    XCTAssertEqual(session.selectedTab, 1)
    session.selectTab(4)
    XCTAssertEqual(session.selectedTab, 4)
    for invalidTab in [-1, 0, 2, 5] {
      session.selectTab(invalidTab)
      XCTAssertEqual(session.selectedTab, 4)
    }
    session.model.presentingDialog = true
    session.selectTab(1)
    XCTAssertEqual(session.selectedTab, 4)
    session.model.presentingDialog = false
    session.selectTab(1)
    XCTAssertEqual(session.selectedTab, 1)
    XCTAssertTrue(session.model.items.isEmpty)
    session.selectTab(3)
    XCTAssertEqual(session.selectedTab, 3)
    XCTAssertEqual(session.terminal.phase, .idle)
    session.terminal.requestClose()
    XCTAssertFalse(session.terminal.confirmingClose)
  }

}
