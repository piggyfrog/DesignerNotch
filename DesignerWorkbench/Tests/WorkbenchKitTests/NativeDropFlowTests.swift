import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import XCTest

@testable import WorkbenchKit

final class NativeDropFlowTests: XCTestCase {
  @MainActor private func ticketData(_ provider: NSItemProvider) async throws -> Data {
    try await withCheckedThrowingContinuation { continuation in
      provider.loadDataRepresentation(forTypeIdentifier: InspirationFolders.dragType) { data, error in
        if let data { continuation.resume(returning: data) }
        else { continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
      }
    }
  }

  @MainActor func testLibraryToStripPinsOwnedItemWithoutReadingItsExportOrChangingFolder() async throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root.appendingPathComponent("Library"))
    let file = root.appendingPathComponent("source.png")
    try TestRaster.writePNG(to: file)
    let image = try XCTUnwrap(model.saveImportedFile(file, title: "海报原稿")?.item)
    let owned = try XCTUnwrap(model.url(for: image))
    let folders = InspirationFolders(model: model)
    let folder = try folders.save(name: "版式", description: "")
    try folders.file(image, into: folder)
    let receipt = folders.lastMove
    let ticket = try await ticketData(folders.dragProvider(for: image, file: owned))
    // The public representation may be a transcoded copy. The private one
    // should be enough to pin the owned image, with no second library entry.
    try TestRaster.writePNG(to: file, variant: 15)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let entry = NSPasteboardItem()
    entry.setData(try Data(contentsOf: file), forType: .png)
    entry.setData(ticket, forType: .init(InspirationFolders.dragType))
    XCTAssertTrue(board.writeObjects([entry]))
    let strip = PinnedStripDropView(model: model, rootView: Color.black)
    let drag = TestDropInfo(board: board, source: NSView())
    XCTAssertEqual(strip.draggingEntered(drag), .copy)
    XCTAssertTrue(strip.prepareForDragOperation(drag))
    XCTAssertTrue(strip.performDragOperation(drag))
    XCTAssertEqual(model.pendingImports, 0)
    try await waitForDrop(model)
    XCTAssertEqual(model.items.map(\.id), [image.id])
    XCTAssertEqual(model.pinnedImages.map(\.id), [image.id])
    XCTAssertEqual(model.pinnedFile(image.id), owned)
    XCTAssertEqual(model.requestedPinID, image.id)
    XCTAssertEqual(model.pinnedImages.first?.title, image.title)
    XCTAssertEqual(folders.folderID(for: image.id), folder.id)
    XCTAssertEqual(folders.lastMove, receipt)
    XCTAssertEqual(strip.draggingUpdated(drag), [])
    XCTAssertFalse(strip.performDragOperation(drag))
    XCTAssertEqual(model.pendingImports, 0)
  }

  @MainActor func testOnlyCurrentLocalTicketCanPinAtNotchOrOnWing() async throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    let session = WorkbenchSession(root: root.appendingPathComponent("Library"))
    let model = session.model
    let file = root.appendingPathComponent("sample.png")
    try TestRaster.writePNG(to: file)
    let image = try XCTUnwrap(model.saveImportedFile(file)?.item)
    let owned = try XCTUnwrap(model.url(for: image))
    let folders = session.inspirationFolders
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let view = PromiseAwareHostingView(rootView: Color.black)
    view.workbenchSession = session
    view.pinsDroppedImages = true
    var reveals = 0
    view.didEnterExternalDrag = { reveals += 1 }
    let drag = TestDropInfo(board: board, source: NSView())
    func loadTicket() async throws {
      let ticket = try await ticketData(folders.dragProvider(for: image, file: owned))
      board.clearContents()
      let entry = NSPasteboardItem()
      entry.setData(ticket, forType: .init(InspirationFolders.dragType))
      XCTAssertTrue(board.writeObjects([entry]))
    }
    try await loadTicket()
    XCTAssertFalse(NativeWorkbenchDrop.canRead(board))
    XCTAssertFalse(NativeWorkbenchDrop.acceptAtNotch(TestDropInfo(board: board), session: session))
    XCTAssertTrue(NativeWorkbenchDrop.canReceiveAtNotch(drag, session: session))
    XCTAssertEqual(view.draggingEntered(drag), .copy)
    XCTAssertEqual(view.draggingUpdated(drag), .copy)
    XCTAssertEqual(reveals, 1)
    XCTAssertTrue(model.pinnedImages.isEmpty)
    let fresh = folders.dragProvider(for: image, file: owned)
    XCTAssertFalse(NativeWorkbenchDrop.acceptAtNotch(drag, session: session))
    XCTAssertFalse(view.performDragOperation(drag))
    XCTAssertTrue(model.pinnedImages.isEmpty)
    XCTAssertFalse(session.acceptDrop([fresh]))
    model.libraryOperationActive = true
    XCTAssertFalse(session.acceptDrop([fresh], pinImages: true))
    model.libraryOperationActive = false
    try await loadTicket()
    XCTAssertTrue(view.prepareForDragOperation(drag))
    XCTAssertTrue(view.performDragOperation(drag))
    XCTAssertEqual(model.pinnedImages.map(\.id), [image.id])
    XCTAssertFalse(NativeWorkbenchDrop.acceptAtNotch(drag, session: session))
    let revision = model.pinRequestRevision
    try await loadTicket()
    XCTAssertTrue(NativeWorkbenchDrop.acceptAtNotch(drag, session: session))
    XCTAssertEqual(model.pinnedImages.map(\.id), [image.id])
    XCTAssertEqual(model.pinRequestRevision, revision + 1)
    XCTAssertEqual(model.requestedPinID, image.id)
    XCTAssertEqual(model.pendingImports, 0)
    XCTAssertTrue(model.unpin(image.id))
    try await loadTicket()
    model.remove(image)
    XCTAssertFalse(NativeWorkbenchDrop.canReceiveAtNotch(drag, session: session))
    XCTAssertFalse(NativeWorkbenchDrop.acceptAtNotch(drag, session: session))
    XCTAssertTrue(model.pinnedImages.isEmpty)
  }

  @MainActor func testLibraryPinProviderRejectsVideosAndFullStripAndPreservesFolderMove() async throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root.appendingPathComponent("Library"))
    let file = root.appendingPathComponent("photo.png")
    let folders = InspirationFolders(model: model)
    let folder = try folders.save(name: "候选", description: "")
    let clip = root.appendingPathComponent("clip.mov")
    try await TestVideo.write(to: clip)
    let video = try XCTUnwrap(model.saveImportedFile(clip)?.item)
    let movie = folders.dragProvider(for: video, file: try XCTUnwrap(model.url(for: video)))
    XCTAssertFalse(WorkbenchDropReceiver.accept([movie], model: model, pinImages: true))
    XCTAssertTrue(folders.acceptsDrag(into: folder))
    for variant in 0..<24 {
      try TestRaster.writePNG(to: file, variant: variant)
      XCTAssertTrue(model.pin(try XCTUnwrap(model.saveImportedFile(file)?.item)))
    }
    try TestRaster.writePNG(to: file, variant: 25)
    let image = try XCTUnwrap(model.saveImportedFile(file)?.item)
    let provider = folders.dragProvider(for: image, file: try XCTUnwrap(model.url(for: image)))
    XCTAssertFalse(WorkbenchDropReceiver.accept([provider], model: model, pinImages: true))
    XCTAssertTrue(folders.acceptsDrag(into: folder))
    XCTAssertTrue(model.unpin(try XCTUnwrap(model.pinnedImages.first?.id)))
    XCTAssertFalse(WorkbenchDropReceiver.accept([provider, movie], model: model, pinImages: true))
    XCTAssertTrue(WorkbenchDropReceiver.accept([provider], model: model, pinImages: true))
    for _ in 0..<120 where !model.isPinned(image.id) { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertTrue(model.isPinned(image.id))
    XCTAssertFalse(folders.accept([provider], into: folder))
    XCTAssertNil(folders.folderID(for: image.id))
    XCTAssertEqual(model.pendingImports, 0)
    XCTAssertNil(model.error)
  }

  @MainActor func testWindowDragRoutesToFolderInsteadOfReimportingIntoGrid() async throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root.appendingPathComponent("Library"))
    let original = root.appendingPathComponent("photo.png")
    try TestRaster.writePNG(to: original)
    let image = try XCTUnwrap(model.saveImportedFile(original)?.item)
    let folders = InspirationFolders(model: model)
    let target = try folders.save(name: "项目", description: "")
    let provider = folders.dragProvider(for: image, file: try XCTUnwrap(model.url(for: image)))
    let type = InspirationFolders.dragType
    XCTAssertTrue(try XCTUnwrap(UTType(type)).conforms(to: .data))
    let ticket = try await ticketData(provider)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let entry = NSPasteboardItem()
    entry.setData(try Data(contentsOf: original), forType: .png)
    entry.setData(ticket, forType: .init(type))
    XCTAssertTrue(board.writeObjects([entry]))

    let host = PromiseAwareHostingView(rootView: HStack(spacing: 0) {
      Color.black.modifier(LibraryFolderTarget(folders: folders, folder: target))
      Color.black
    })
    let window = NSWindow(contentRect: CGRect(x: -6000, y: -5000, width: 320, height: 48),
      styleMask: .borderless, backing: .buffered, defer: false)
    host.sizingOptions = []
    window.contentView = host
    defer { window.contentView = nil }
    host.layoutSubtreeIfNeeded()
    let drag = TestDropInfo(board: board, source: host, operation: [.move, .copy])
    drag.draggingDestinationWindow = window
    let grid = try drag.receiver(in: host, at: CGPoint(x: 240, y: 24))
    XCTAssertEqual(grid.draggingEntered(drag), [])
    grid.draggingExited(drag)
    let row = try drag.receiver(in: host, at: CGPoint(x: 80, y: 24))
    XCTAssertEqual(row.draggingEntered(drag), .move)
    XCTAssertEqual(row.draggingUpdated(drag), .move)
    row.draggingExited(drag)
    XCTAssertNil(folders.folderID(for: image.id))
    XCTAssertEqual(row.draggingEntered(drag), .move)
    XCTAssertTrue(row.prepareForDragOperation(drag))
    XCTAssertTrue(row.performDragOperation(drag))
    row.concludeDragOperation(drag)
    row.draggingEnded(drag)
    for _ in 0..<120 where folders.lastMove == nil { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertEqual(folders.folderID(for: image.id), target.id)
    XCTAssertEqual(model.items, [image])
    XCTAssertEqual(model.pendingImports, 0)
  }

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

  @MainActor func testProviderFileURLsArriveOutOfOrderButKeepOneOrderedReceipt() async throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root.appendingPathComponent("Library"))
    let a = root.appendingPathComponent("第一张.png"), b = root.appendingPathComponent("第二张.png")
    try TestRaster.writePNG(to: a)
    try TestRaster.writePNG(to: b, variant: 8)
    func provider(_ url: URL, delay: Int) -> NSItemProvider {
      let result = NSItemProvider()
      result.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { done in
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay)) {
          done(url.dataRepresentation, nil)
        }
        return nil
      }
      return result
    }
    let group = [provider(a, delay: 50), provider(b, delay: 5), provider(b, delay: 1)]
    XCTAssertTrue(WorkbenchDropReceiver.accept(group, model: model, pinImages: true))
    XCTAssertEqual(model.pendingImports, 3)
    try await waitForDrop(model)
    XCTAssertNil(model.error)
    XCTAssertEqual(model.selectedFiles.receipt?.summary, "已导入 2 项 · 1 项已在库中")
    XCTAssertEqual(model.items.map(\.title), [b.lastPathComponent, a.lastPathComponent])
    XCTAssertEqual(model.pinnedImages.map(\.title), [a.lastPathComponent, b.lastPathComponent])
    XCTAssertEqual(model.selectedFiles.receipt?.latestID, model.items.first?.id)
    let committed = model.items
    XCTAssertTrue(WorkbenchDropReceiver.accept([provider(a, delay: 60), provider(b, delay: 1)], model: model))
    model.cancelPendingImports()
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(model.items, committed)
    XCTAssertEqual(model.pendingImports, 0)
    XCTAssertNil(model.error)
  }

  @MainActor func testNativeLocalFileBatchShowsOneReceiptAndPreservesDragOrderAndOrigin() async throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    let session = WorkbenchSession(root: root.appendingPathComponent("Library"))
    defer { session.shutdown() }
    let model = session.model
    let a = root.appendingPathComponent("样图 A.png"), b = root.appendingPathComponent("样图 B.png")
    try TestRaster.writePNG(to: a)
    try TestRaster.writePNG(to: b, variant: 22)
    let movie = root.appendingPathComponent("clip.mov")
    try await TestVideo.write(to: movie)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    XCTAssertTrue(board.writeObjects([a, movie, b, a].map { $0 as NSURL }))
    var changes = 0
    let observed = model.$items.dropFirst().sink { _ in changes += 1 }
    defer { observed.cancel() }
    let wing = PromiseAwareHostingView(rootView: Color.black)
    wing.workbenchSession = session
    wing.pinsDroppedImages = true
    let drag = TestDropInfo(board: board)
    XCTAssertEqual(wing.draggingEntered(drag), .copy)
    XCTAssertFalse(model.libraryDropTargeted)
    XCTAssertTrue(wing.performDragOperation(drag))
    XCTAssertTrue(model.selectedFiles.importing)
    XCTAssertEqual(model.pendingImports, 4)
    try await waitForDrop(model)
    let report = try XCTUnwrap(model.selectedFiles.receipt)
    XCTAssertEqual(report.added, 3)
    XCTAssertEqual(report.duplicates, 1)
    XCTAssertEqual(report.failed, 0)
    XCTAssertEqual(changes, 3, "Pinning and duplicate detection should not republish the entire library")
    XCTAssertEqual(model.items.compactMap(\.imageOrigin), [.drop, .drop])
    XCTAssertEqual(model.items.map(\.title), [b, movie, a].map(\.lastPathComponent))
    XCTAssertEqual(model.items.filter { $0.autoDescribeVideo == true }.count, 1)
    XCTAssertEqual(model.pinnedImages.map(\.id), [model.items.last?.id, model.items.first?.id].compactMap { $0 })
    XCTAssertEqual(report.latestID, model.items.first?.id)
    XCTAssertTrue([a, b, movie].allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    XCTAssertNil(model.error)
  }

  @MainActor func testFirstDropThroughLibraryViewKeepsFinderNamesAndOneBatchReceipt() async throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    let session = WorkbenchSession(root: root.appendingPathComponent("Library"))
    defer { session.shutdown() }
    let model = session.model
    let first = root.appendingPathComponent("橙色楼梯 01.png")
    let second = root.appendingPathComponent("蓝色窗格.png")
    try TestRaster.writePNG(to: first)
    try TestRaster.writePNG(to: second, variant: 86)
    let host = PromiseAwareHostingView(rootView: InspirationLibraryView(
      model: model, prompts: session.imagePrompts, folders: session.inspirationFolders,
      management: session.libraryManagement))
    host.workbenchSession = session
    host.sizingOptions = []
    let window = NSWindow(contentRect: CGRect(x: -6000, y: -5000, width: 820, height: 500),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let drag = TestDropInfo(board: board)
    drag.draggingDestinationWindow = window
    for (file, count) in [(first, 1), (second, 2)] {
      board.clearContents()
      XCTAssertTrue(board.writeObjects([file, first].map { $0 as NSURL }))
      host.layoutSubtreeIfNeeded()
      // A nested SwiftUI drop handler can replace a file URL with PNG data,
      // losing both its original name and the ordered batch receipt.
      let target = try drag.receiver(in: host, at: CGPoint(x: 310, y: 240))
      XCTAssertEqual(target.draggingEntered(drag), .copy)
      XCTAssertTrue(model.libraryDropTargeted)
      target.draggingExited(drag)
      XCTAssertFalse(model.libraryDropTargeted)
      XCTAssertEqual(target.draggingEntered(drag), .copy)
      XCTAssertEqual(target.draggingUpdated(drag), .copy)
      XCTAssertTrue(target.prepareForDragOperation(drag))
      XCTAssertTrue(target.performDragOperation(drag))
      XCTAssertFalse(model.libraryDropTargeted)
      board.clearContents()
      try await waitForDrop(model)
      let receipt = try XCTUnwrap(model.selectedFiles.receipt)
      XCTAssertEqual(receipt.added, 1)
      XCTAssertEqual(receipt.duplicates, 1)
      XCTAssertEqual(receipt.failed, 0)
      XCTAssertEqual(model.items.count, count)
      XCTAssertEqual(model.items.first?.title, file.lastPathComponent)
      XCTAssertEqual(model.items.first?.imageOrigin, .drop)
      XCTAssertTrue(model.pinnedImages.isEmpty)
    }
  }

  @MainActor func testNativeLibraryDropRespectsQueueBoundsCancellationAndPickerLifetime() async throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    let session = WorkbenchSession(root: root.appendingPathComponent("Library"))
    defer { session.shutdown() }
    let model = session.model
    let first = root.appendingPathComponent("first.png"), second = root.appendingPathComponent("second.png")
    try TestRaster.writePNG(to: first)
    try TestRaster.writePNG(to: second, variant: 77)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    XCTAssertTrue(board.writeObjects(Array(repeating: first as NSURL, count: 25)))
    let host = PromiseAwareHostingView(rootView: Color.black)
    host.workbenchSession = session
    let drag = TestDropInfo(board: board)
    XCTAssertEqual(host.draggingEntered(drag), .copy)
    XCTAssertTrue(model.libraryDropTargeted)
    host.draggingExited(drag)
    XCTAssertFalse(model.libraryDropTargeted)
    XCTAssertEqual(host.draggingEntered(drag), .copy)
    XCTAssertFalse(host.performDragOperation(drag))
    XCTAssertFalse(model.libraryDropTargeted)
    XCTAssertTrue(model.error?.contains("24") == true)
    XCTAssertFalse(model.selectedFiles.importing)
    model.error = nil
    board.clearContents()
    XCTAssertTrue(board.writeObjects([first as NSURL]))
    XCTAssertTrue(NativeWorkbenchDrop.accept(board, session: session, pinImages: true))
    model.cancelPendingImports()
    XCTAssertTrue(model.selectedFiles.receipt?.cancelled == true)
    board.clearContents()
    XCTAssertTrue(board.writeObjects([second as NSURL]))
    XCTAssertEqual(host.draggingEntered(drag), .copy)
    XCTAssertTrue(host.prepareForDragOperation(drag))
    XCTAssertTrue(host.performDragOperation(drag))
    XCTAssertFalse(model.libraryDropTargeted)
    board.clearContents()
    try await waitForDrop(model)
    XCTAssertEqual(model.items.map(\.title), ["second.png"])
    XCTAssertTrue(model.pinnedImages.isEmpty)
    XCTAssertEqual(model.selectedFiles.receipt?.added, 1)
    XCTAssertNil(model.error)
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
  weak var draggingDestinationWindow: NSWindow?
  var draggingLocation = NSPoint.zero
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
  // Match by registered region, without depending on SwiftUI class names.
  func receiver(in host: NSView, at point: CGPoint) throws -> NSView {
    draggingLocation = point
    func search(_ view: NSView) -> NSView? {
      guard view.convert(view.bounds, to: nil).contains(point) else { return nil }
      for child in view.subviews.reversed() {
        if let found = search(child) { return found }
      }
      return view.registeredDraggedTypes.isEmpty ? nil : view
    }
    return try XCTUnwrap(search(host))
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
