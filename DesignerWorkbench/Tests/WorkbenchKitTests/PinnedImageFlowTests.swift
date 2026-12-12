import AppKit
import IslandCore
import XCTest

@testable import WorkbenchKit

final class PinnedImageFlowTests: XCTestCase {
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
    reopened.previewPinnedImage(item.id)
    XCTAssertNil(reopened.previewingImage)
    XCTAssertNotNil(reopened.error)
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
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
    XCTAssertTrue(model.pin(item))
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
    XCTAssertEqual(try Data(contentsOf: target), bytes)
    XCTAssertEqual(try Data(contentsOf: source), bytes)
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
