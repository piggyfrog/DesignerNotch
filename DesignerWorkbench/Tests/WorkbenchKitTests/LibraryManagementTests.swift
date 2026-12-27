import Combine
import Foundation
import IslandCore
import XCTest

@testable import WorkbenchKit

final class LibraryManagementTests: XCTestCase {
  @MainActor private func waitForManagement(_ manager: LibraryManagement) async throws {
    for _ in 0..<250 where manager.busy { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertFalse(manager.busy)
  }

  @MainActor func testFirstLaunchAndDisconnectedLaunchResolveDifferentlyAcrossTheSameConfig() throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let config = folder.appendingPathComponent("test-location.json")
    let first = WorkbenchSession.initialLibrary(configuration: config)
    XCTAssertFalse(first.reconnectPrevious)
    XCTAssertTrue(first.createIfMissing)
    // Do not instantiate a session at the returned default URL.
    let (previous, _) = try library(in: folder)
    try LibraryLocation.select(previous, in: config)
    let attached = WorkbenchSession.initialLibrary(configuration: config)
    XCTAssertEqual(attached.root.path, previous.standardizedFileURL.path)
    XCTAssertFalse(attached.createIfMissing)
    XCTAssertFalse(attached.reconnectPrevious)
    let unplugged = folder.appendingPathComponent("disconnected")
    try FileManager.default.moveItem(at: previous, to: unplugged)
    let offline = WorkbenchSession.initialLibrary(configuration: config)
    XCTAssertEqual(offline.root, first.root)
    XCTAssertTrue(offline.reconnectPrevious)
    XCTAssertThrowsError(try WorkbenchSession.configuredLibrary(configuration: config),
      "A background receiver cannot silently send a capture to the fallback library")
    try FileManager.default.moveItem(at: unplugged, to: previous)
    let restored = try WorkbenchSession.configuredLibrary(configuration: config)
    XCTAssertEqual(restored.root, attached.root)
    XCTAssertTrue(offline.reconnectPrevious, "The session already opened on the default library")
    XCTAssertEqual(offline.root, first.root)
  }

  @MainActor func testEmptyWindowOffersTheGuideOrRecoveryWithoutWritingToTheLibrary() throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let root = folder.appendingPathComponent("New")
    let session = WorkbenchSession(root: root)
    defer { session.shutdown() }
    let model = session.model
    var actions: [String] = []
    func presentation() -> LibraryEmptyState {
      .emptyLibrary(model: model, inWindow: true, manage: { actions.append("manage") },
        recentlyDeleted: { actions.append("recover") }, guide: { actions.append("guide") })
    }
    let welcome = presentation()
    XCTAssertEqual(welcome.action?.title, "导入素材…")
    XCTAssertNil(welcome.detail)
    welcome.secondaryAction?.perform()
    XCTAssertEqual(actions, ["guide"])
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Shelf/shelf.json").path))
    XCTAssertTrue(model.addText("可以恢复的说明"))
    model.remove(try XCTUnwrap(model.items.first))
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertEqual(presentation().secondaryAction?.title, "最近删除 · 1")
    presentation().secondaryAction?.perform()
    XCTAssertEqual(actions, ["guide", "recover"])
    XCTAssertEqual(model.deletedItems.count, 1)
    let readOnly = WorkbenchSession(root: root)
    defer { readOnly.shutdown() }
    let disabled = LibraryEmptyState.emptyLibrary(model: readOnly.model, inWindow: true,
      manage: { XCTFail() }, recentlyDeleted: { XCTFail() }, guide: { XCTFail() })
    XCTAssertNil(disabled.action)
    XCTAssertNil(disabled.secondaryAction)
  }

  @MainActor func testOnlyHiddenLinksOfferManagementAtTheLimitInEitherGallery() throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    for count in [3, ShelfLimits.library.maxItems] {
      let root = folder.appendingPathComponent("legacy-\(count)")
      let shelf = root.appendingPathComponent("Shelf")
      try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
      let items = (0..<count).map { ShelfItem(title: "旧收藏", text: "https://example.invalid/\($0)") }
      let data = try JSONEncoder().encode(items)
      let index = shelf.appendingPathComponent("shelf.json")
      try data.write(to: index)
      let session = WorkbenchSession(root: root)
      defer { session.shutdown() }
      var opened = 0
      for inWindow in [true, false] {
        let state = LibraryEmptyState.emptyLibrary(model: session.model, inWindow: inWindow, manage: { opened += 1 })
        XCTAssertTrue(try XCTUnwrap(state.detail).contains(count.formatted()))
        XCTAssertFalse(try XCTUnwrap(state.detail).contains("example.invalid"))
        if count == ShelfLimits.library.maxItems {
          XCTAssertEqual(state.action?.title, "资料库管理…")
          state.action?.perform()
        } else {
          XCTAssertEqual(state.action?.title, "导入素材…")
        }
      }
      XCTAssertEqual(opened, count == ShelfLimits.library.maxItems ? 2 : 0)
      XCTAssertEqual(try Data(contentsOf: index), data)
    }
  }

  @MainActor func testExplicitEmptyLibraryStaysSeparateAndCanReturnAfterConfirmation() async throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (source, item) = try library(in: folder)
    let models = source.appendingPathComponent("LocalModels")
    try FileManager.default.createDirectory(at: models, withIntermediateDirectories: false)
    let fixture = models.appendingPathComponent("model-sample")
    try Data("model sample".utf8).write(to: fixture)
    let initial = WorkbenchSession(root: source)
    let manager = initial.libraryManagement
    let config = folder.appendingPathComponent("selection.json")
    try LibraryLocation.select(source, in: config)
    let originalConfig = try Data(contentsOf: config)
    let index = source.appendingPathComponent("Shelf/shelf.json")
    let originalIndex = try Data(contentsOf: index)
    let new = folder.appendingPathComponent("图形研究", isDirectory: true)
    var requests: [URL] = []
    initial.onRequestLibrarySwitch = { requests.append($0) }
    manager.createLibrary(at: new)
    try await waitForManagement(manager)
    XCTAssertNil(manager.error)
    let summary = try XCTUnwrap(manager.candidate)
    XCTAssertTrue(summary.stillMatchesPreview)
    XCTAssertEqual(summary.assetBytes, 0)
    XCTAssertEqual(summary.itemCount, 0)
    XCTAssertEqual(summary.modelBytes, 0)
    XCTAssertFalse(summary.awaitingFirstItem)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: new.path), ["Shelf"])
    XCTAssertEqual(try Data(contentsOf: new.appendingPathComponent("Shelf/shelf.json")), Data("[]".utf8))
    XCTAssertTrue(requests.isEmpty)
    manager.cancelSwitch()
    XCTAssertNil(manager.candidate)
    XCTAssertTrue(initial.libraryReady)
    XCTAssertEqual(try LibraryArchive.inspect(new).itemCount, 0)
    XCTAssertEqual(try Data(contentsOf: config), originalConfig)
    manager.previewLibrary(new)
    try await waitForManagement(manager)
    manager.confirmSwitch()
    XCTAssertEqual(requests.map(\.path), [new.path])
    let second = WorkbenchSession(root: new, createIfMissing: false)
    try LibraryLocation.select(new, in: config)
    second.rememberPreviousLibrary(initial)
    initial.shutdown()
    defer { second.shutdown() }
    XCTAssertTrue(second.libraryReady)
    XCTAssertTrue(second.model.items.isEmpty)
    XCTAssertEqual(second.libraryManagement.previousLibrary?.path, source.path)
    XCTAssertTrue(second.model.addText("只在新库中显示"))
    second.onRequestLibrarySwitch = { requests.append($0) }
    second.libraryManagement.previewLibrary(try XCTUnwrap(second.libraryManagement.previousLibrary))
    try await waitForManagement(second.libraryManagement)
    XCTAssertEqual(second.libraryManagement.candidate?.itemCount, 1)
    XCTAssertEqual(requests.count, 1)
    second.libraryManagement.confirmSwitch()
    XCTAssertEqual(requests.map(\.path), [new.path, source.path])
    XCTAssertEqual(try Data(contentsOf: index), originalIndex)
    XCTAssertEqual(try Data(contentsOf: fixture), Data("model sample".utf8))
    XCTAssertEqual(try ShelfStore(root: source.appendingPathComponent("Shelf")).items, [item])
    XCTAssertEqual(try ShelfStore(root: new.appendingPathComponent("Shelf")).items.first?.text, "只在新库中显示")
    XCTAssertTrue(second.isUsingLibrary(try XCTUnwrap(LibraryLocation.selected(in: config))))
  }

  func testCreatingAnEmptyLibraryRejectsExistingNestedAndLinkedDestinations() throws {
    let folder = try temporary()
    let files = FileManager.default
    defer { try? files.removeItem(at: folder) }
    let (source, _) = try library(in: folder)
    let other = folder.appendingPathComponent("other")
    _ = try LibraryArchive.createEmpty(at: other, outside: source)
    let backup = folder.appendingPathComponent("copy.designerlibrary")
    _ = try LibraryArchive.create(from: source, at: backup)
    let linked = folder.appendingPathComponent("linked")
    try files.createSymbolicLink(at: linked, withDestinationURL: source)
    let document = folder.appendingPathComponent("keep")
    try Data("keep".utf8).write(to: document)
    let original = try Data(contentsOf: source.appendingPathComponent("Shelf/shelf.json"))
    for directory in [source, source.appendingPathComponent("Shelf"), other, backup, linked] {
      let inside = directory.appendingPathComponent("nested")
      XCTAssertThrowsError(try LibraryArchive.createEmpty(at: inside, outside: source))
      XCTAssertFalse(files.fileExists(atPath: inside.path))
    }
    for occupied in [source, folder, document, other, backup, linked] {
      XCTAssertThrowsError(try LibraryArchive.createEmpty(at: occupied, outside: source))
    }
    XCTAssertEqual(try Data(contentsOf: document), Data("keep".utf8))
    XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("Shelf/shelf.json")), original)
    XCTAssertFalse(try files.contentsOfDirectory(atPath: folder.path).contains { $0.hasPrefix(".designer-library-") })
  }

  @MainActor func testCreatingAnEmptyLibraryHonorsBusyStateAndEarlyCancellation() async throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appendingPathComponent("default")
    let destination = folder.appendingPathComponent("cancelled")
    let active = WorkbenchSession(root: source)
    defer { active.shutdown() }
    let manager = active.libraryManagement
    let generation = active.model.beginImports(count: 1)
    manager.createLibrary(at: destination)
    XCTAssertFalse(manager.busy)
    active.model.completeImport(generation) {}
    manager.createLibrary(at: destination)
    manager.cancel()
    try await waitForManagement(manager)
    XCTAssertNil(manager.candidate)
    XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: source.appendingPathComponent("Shelf/shelf.json").path))
    XCTAssertTrue(active.libraryReady)
  }

  @MainActor func testRecoveredLocationIsPreviewedBeforeLeavingTheFallbackLibrary() async throws {
    let folder = try temporary()
    let files = FileManager.default
    defer { try? files.removeItem(at: folder) }
    let (previous, item) = try library(in: folder)
    let previousIndex = previous.appendingPathComponent("Shelf/shelf.json")
    let bytes = try Data(contentsOf: previousIndex)
    let configuration = folder.appendingPathComponent("test-location.json")
    try LibraryLocation.select(previous, in: configuration)
    let settings = try Data(contentsOf: configuration)
    let disconnected = folder.appendingPathComponent("offline")
    try files.moveItem(at: previous, to: disconnected)
    let fallback = folder.appendingPathComponent("fallback")
    let otherStore = try ShelfStore(root: fallback.appendingPathComponent("Shelf"), limits: .library)
    try otherStore.add(text: "留在默认库")
    let otherIndex = fallback.appendingPathComponent("Shelf/shelf.json")
    let otherBytes = try Data(contentsOf: otherIndex)
    let active = WorkbenchSession(root: fallback)
    defer { active.shutdown() }
    let manager = active.libraryManagement
    var targets: [URL] = []
    active.onRequestLibrarySwitch = { targets.append($0) }
    XCTAssertFalse(manager.offersReconnection)
    manager.offerReconnection(configuration: configuration)
    manager.reconnectPreviousLibrary()
    try await waitForManagement(manager)
    XCTAssertNil(manager.candidate)
    XCTAssertEqual(manager.error, LibraryManagementError.disconnected.localizedDescription)
    XCTAssertFalse(files.fileExists(atPath: previous.path))
    manager.showing = false
    manager.showing = true
    XCTAssertTrue(manager.offersReconnection)
    try files.moveItem(at: disconnected, to: previous)
    let remembered = try XCTUnwrap(LibraryLocation.selected(in: configuration))
    XCTAssertTrue(active.isUsingLibrary(fallback))
    XCTAssertFalse(active.isUsingLibrary(remembered))
    manager.reconnectPreviousLibrary()
    try await waitForManagement(manager)
    XCTAssertEqual(manager.candidate?.itemCount, 1)
    XCTAssertNil(manager.error)
    XCTAssertTrue(targets.isEmpty)
    manager.cancelSwitch()
    XCTAssertTrue(manager.offersReconnection)
    XCTAssertEqual(try Data(contentsOf: configuration), settings)
    let generation = active.model.beginImports(count: 1)
    manager.reconnectPreviousLibrary()
    XCTAssertFalse(manager.busy)
    XCTAssertNil(manager.candidate)
    active.model.completeImport(generation) {}
    manager.reconnectPreviousLibrary()
    try await waitForManagement(manager)
    manager.confirmSwitch()
    XCTAssertEqual(targets.map(\.path), [previous.path])
    let replacement = WorkbenchSession(root: try XCTUnwrap(targets.first), createIfMissing: false)
    defer { replacement.shutdown() }
    XCTAssertTrue(replacement.libraryReady)
    XCTAssertTrue(replacement.isUsingLibrary(remembered))
    XCTAssertEqual(replacement.model.items, [item])
    XCTAssertFalse(replacement.libraryManagement.offersReconnection)
    XCTAssertEqual(try Data(contentsOf: previousIndex), bytes)
    try replacement.model.store?.add(text: "重新连接后添加")
    XCTAssertEqual(try LibraryArchive.inspect(previous).itemCount, 2)
    XCTAssertEqual(try Data(contentsOf: otherIndex), otherBytes)
    XCTAssertEqual(try Data(contentsOf: configuration), settings)
  }

  @MainActor func testLockedLibraryCanBeRetriedBeforePreviewAndBeforeOpening() async throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (target, _) = try library(in: folder)
    let current = WorkbenchSession(root: folder.appendingPathComponent("current"))
    defer { current.shutdown() }
    var requests: [URL] = []
    current.onRequestLibrarySwitch = { requests.append($0) }
    let manager = current.libraryManagement
    let occupied = try DirectoryLease(root: target)
    manager.previewLibrary(target)
    try await waitForManagement(manager)
    XCTAssertNil(manager.candidate)
    XCTAssertEqual(manager.error, LibraryManagementError.inUse.errorDescription)
    occupied.release()
    manager.previewLibrary(target)
    try await waitForManagement(manager)
    XCTAssertEqual(manager.candidate?.itemCount, 1)
    XCTAssertNil(manager.error)
    let occupiedAgain = try DirectoryLease(root: target)
    manager.confirmSwitch()
    XCTAssertEqual(manager.error, LibraryManagementError.inUse.errorDescription)
    XCTAssertTrue(requests.isEmpty)
    XCTAssertTrue(manager.showing)
    XCTAssertNotNil(manager.candidate)
    occupiedAgain.release()
    manager.confirmSwitch()
    XCTAssertEqual(requests.map(\.path), [target.path])
    XCTAssertFalse(manager.showing)
  }

  @MainActor func testConfirmationAfterRemovalOrReplacementNeverOpensOrRecreatesTheTarget() async throws {
    let folder = try temporary()
    let files = FileManager.default
    defer { try? files.removeItem(at: folder) }
    let (previous, _) = try library(in: folder)
    let active = WorkbenchSession(root: folder.appendingPathComponent("fallback"))
    defer { active.shutdown() }
    let manager = active.libraryManagement
    active.onRequestLibrarySwitch = { _ in XCTFail("Opened a different library from the preview") }
    manager.previewLibrary(previous)
    try await waitForManagement(manager)
    XCTAssertTrue(try XCTUnwrap(manager.candidate).stillMatchesPreview)
    let disconnected = folder.appendingPathComponent("unplugged")
    try files.moveItem(at: previous, to: disconnected)
    manager.confirmSwitch()
    XCTAssertNil(manager.candidate)
    XCTAssertEqual(manager.error, LibraryManagementError.previewChanged.localizedDescription)
    XCTAssertFalse(files.fileExists(atPath: previous.path))
    XCTAssertThrowsError(try DirectoryLease(root: previous, createIfMissing: false))
    let vanished = WorkbenchSession(root: previous, createIfMissing: false)
    XCTAssertFalse(vanished.libraryReady)
    vanished.shutdown()
    XCTAssertFalse(files.fileExists(atPath: previous.path))
    try files.moveItem(at: disconnected, to: previous)
    manager.previewLibrary(previous)
    try await waitForManagement(manager)
    let preview = try XCTUnwrap(manager.candidate)
    let index = previous.appendingPathComponent("Shelf/shelf.json")
    let contents = try Data(contentsOf: index)
    try contents.write(to: index, options: .atomic)
    XCTAssertFalse(preview.stillMatchesPreview)
    manager.confirmSwitch()
    XCTAssertNil(manager.candidate)
    XCTAssertEqual(manager.error, LibraryManagementError.previewChanged.localizedDescription)
    XCTAssertTrue(active.libraryReady)
    XCTAssertEqual(try Data(contentsOf: index), contents)
  }

  @MainActor func testFilePickerBlocksCompetingIslandActionsUntilAcceptedOrCancelled() throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let session = WorkbenchSession(root: folder)
    defer { session.shutdown() }
    let manager = session.libraryManagement
    let result = folder.appendingPathComponent("fixture.designerpack")
    for choice in [result, nil] {
      XCTAssertTrue(session.canSwitchLibrary)
      let selected = manager.withFilePicker {
        XCTAssertTrue(session.isPresentingDialog)
        XCTAssertFalse(session.canSwitchLibrary)
        XCTAssertNotNil(manager.unavailableReason)
        session.selectTab(4)
        XCTAssertEqual(session.selectedTab, 1)
        XCTAssertNil(manager.withFilePicker { XCTFail("A second picker must not open"); return result })
        XCTAssertTrue(session.isPresentingDialog)
        return choice
      }
      XCTAssertEqual(selected, choice)
      XCTAssertFalse(session.isPresentingDialog)
      XCTAssertTrue(session.canSwitchLibrary)
      XCTAssertNil(manager.unavailableReason)
    }
    session.selectTab(4)
    XCTAssertEqual(session.selectedTab, 4)
  }

  @MainActor func testClosingOrCancellingSwitchClearsOnlyThePendingChoice() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let session = WorkbenchSession(root: root.appendingPathComponent("isolated"))
    defer { session.shutdown() }
    let (candidate, _) = try library(in: root)
    let manager = session.libraryManagement
    let original = manager.root
    for close in [true, false] {
      manager.showing = true
      manager.previewLibrary(candidate)
      for _ in 0..<200 where manager.busy {
        try await Task.sleep(for: .milliseconds(10))
      }
      XCTAssertFalse(manager.busy)
      XCTAssertEqual(manager.candidate?.root.standardizedFileURL.path, candidate.standardizedFileURL.path)
      manager.reportSwitchFailure("目标资料库暂时不可用")
      XCTAssertNotNil(manager.error)
      if close {
        manager.showing = false
        manager.showing = true
      } else {
        manager.cancelSwitch()
      }
      XCTAssertNil(manager.candidate)
      XCTAssertNil(manager.error)
      XCTAssertNil(manager.notice)
      XCTAssertEqual(manager.root, original)
      XCTAssertEqual(try LibraryArchive.inspect(candidate).itemCount, 1)
    }
  }

  @MainActor func testOpenManagementSheetTracksImportAndCaptureAvailability() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let session = WorkbenchSession(root: root.appendingPathComponent("isolated"))
    defer { session.shutdown() }
    let model = session.model
    let manager = session.libraryManagement
    manager.showing = true
    var updates = 0
    let observer = manager.objectWillChange.sink { updates += 1 }
    defer { observer.cancel() }
    XCTAssertNil(manager.unavailableReason)
    let generation = model.beginImports(count: 2)
    XCTAssertEqual(manager.unavailableReason, "正在导入素材")
    XCTAssertEqual(updates, 1)
    model.completeImport(generation) {}
    XCTAssertEqual(updates, 1, "An intermediate progress update does not change availability")
    model.completeImport(generation) {}
    XCTAssertEqual(updates, 2)
    XCTAssertNil(manager.unavailableReason)

    model.capturing = true
    XCTAssertEqual(manager.unavailableReason, "正在截屏")
    model.capturing = false
    model.sampling = true
    XCTAssertEqual(manager.unavailableReason, "正在取色")
    model.sampling = false
    model.presentingDialog = true
    XCTAssertNotNil(manager.unavailableReason)
    model.presentingDialog = false
    XCTAssertNil(manager.unavailableReason)
    manager.showing = false
    let before = updates
    let next = model.beginImports(count: 1)
    model.completeImport(next) {}
    XCTAssertEqual(updates, before)
  }

  @MainActor func testNewLibraryShowsZeroWithoutWritingAnIndexOrTreatingItAsABackup() async throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let root = folder.appendingPathComponent("new-library")
    let session = WorkbenchSession(root: root)
    defer { session.shutdown() }
    let manager = session.libraryManagement
    let index = root.appendingPathComponent("Shelf/shelf.json")
    await manager.refresh()
    let summary = try XCTUnwrap(manager.summary)
    XCTAssertTrue(summary.awaitingFirstItem)
    XCTAssertEqual(summary.itemCount, 0)
    XCTAssertEqual(summary.assetBytes, 0)
    XCTAssertNil(manager.summaryError)
    XCTAssertNil(manager.unavailableReason, "Import and restore must still be possible")
    XCTAssertNotNil(manager.snapshotHint)
    XCTAssertFalse(FileManager.default.fileExists(atPath: index.path))
    XCTAssertThrowsError(try LibraryArchive.inspect(root))
    XCTAssertThrowsError(try LibraryArchive.create(from: root, at: folder.appendingPathComponent("snapshot")))
    XCTAssertFalse(FileManager.default.fileExists(atPath: index.path))

    let source = folder.appendingPathComponent("test.png")
    try TestRaster.writePNG(to: source)
    XCTAssertTrue(session.model.importFile(source))
    await manager.refresh()
    XCTAssertEqual(manager.summary?.itemCount, 1)
    XCTAssertNil(manager.snapshotHint)
    let item = try XCTUnwrap(session.model.items.first)
    session.model.remove(item)
    await manager.refresh()
    XCTAssertEqual(manager.summary?.itemCount, 0)
    XCTAssertEqual(manager.summary?.awaitingFirstItem, false)
    XCTAssertNil(manager.snapshotHint)
    let backup = try LibraryArchive.create(from: root, at: folder.appendingPathComponent("backup"))
    XCTAssertEqual(backup.itemCount, 0)
    XCTAssertGreaterThan(backup.deletedBytes, 0)
  }

  @MainActor func testMissingIndexWithUnclaimedAssetsShowsAnErrorUntilRetrySucceeds() async throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let root = folder.appendingPathComponent("library")
    let session = WorkbenchSession(root: root)
    defer { session.shutdown() }
    let manager = session.libraryManagement
    await manager.refresh()
    XCTAssertNotNil(manager.summary)
    let file = root.appendingPathComponent("Shelf/orphan.png")
    try TestRaster.writePNG(to: file)
    await manager.refresh()
    XCTAssertNil(manager.summary)
    XCTAssertNotNil(manager.summaryError)
    XCTAssertNotNil(manager.snapshotHint)
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    try FileManager.default.moveItem(at: file, to: folder.appendingPathComponent("preserved.png"))
    await manager.refresh()
    XCTAssertNil(manager.summaryError)
    XCTAssertNotNil(manager.summary)
  }

  private func temporary() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    return directory
  }

  private func library(in folder: URL) throws -> (URL, ShelfItem) {
    let root = folder.appendingPathComponent("library")
    let shelf = try ShelfStore(root: root.appendingPathComponent("Shelf"), limits: .library)
    let input = folder.appendingPathComponent("image.png")
    try Data("library asset fixture".utf8).write(to: input)
    let item = try shelf.importCopy(from: input, imageOrigin: .file).item
    return (root, item)
  }

  func testVerifiedBackupAndRestorePreserveAssetsAndExcludeTransientState() throws {
    let temporary = try temporary()
    defer { try? FileManager.default.removeItem(at: temporary) }
    let (root, item) = try library(in: temporary)
    let pins = try PinnedImageStore(file: root.appendingPathComponent("pinned-images.json"))
    try pins.add(id: item.id, title: item.title)
    for directory in ["ChromeInbox", "ChromeNotchDrags", "LocalModels"] {
      let excluded = root.appendingPathComponent(directory)
      try FileManager.default.createDirectory(at: excluded, withIntermediateDirectories: false)
      try Data("not in backup".utf8).write(to: excluded.appendingPathComponent("fixture"))
    }
    try Data().write(to: root.appendingPathComponent(".writer-lock"))
    let backup = temporary.appendingPathComponent("backup.designerlibrary")
    let summary = try LibraryArchive.create(from: root, at: backup)
    XCTAssertEqual(summary.itemCount, 1)
    XCTAssertTrue(LibraryArchive.isBackup(backup))
    XCTAssertEqual(summary.modelBytes, 0)
    for omitted in ["ChromeInbox", "ChromeNotchDrags", "LocalModels", ".writer-lock"] {
      XCTAssertFalse(FileManager.default.fileExists(atPath: backup.appendingPathComponent(omitted).path))
    }
    let destination = temporary.appendingPathComponent("restored")
    let restored = try LibraryArchive.restore(from: backup, at: destination)
    XCTAssertEqual(restored.itemCount, 1)
    let reopened = try ShelfStore(root: destination.appendingPathComponent("Shelf"), limits: .library,
      createIfMissing: false, writeAccess: { false })
    XCTAssertEqual(reopened.items, [item])
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(reopened.fileURL(for: item))), Data("library asset fixture".utf8))
    XCTAssertEqual(try PinnedImageStore(file: destination.appendingPathComponent("pinned-images.json"),
      writeAccess: { false }).items, pins.items)
    XCTAssertFalse(LibraryArchive.isBackup(destination))
  }

  func testBackupRejectsNestedDestinationAndSymlinkWithoutTouchingUserFiles() throws {
    let temporary = try temporary()
    defer { try? FileManager.default.removeItem(at: temporary) }
    let (root, _) = try library(in: temporary)
    XCTAssertThrowsError(try LibraryArchive.create(from: root, at: root.appendingPathComponent("nested")))
    let external = temporary.appendingPathComponent("external.txt")
    try Data("keep".utf8).write(to: external)
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("linked.txt"),
      withDestinationURL: external)
    let destination = temporary.appendingPathComponent("failed.designerlibrary")
    XCTAssertThrowsError(try LibraryArchive.create(from: root, at: destination))
    XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    XCTAssertEqual(try Data(contentsOf: external), Data("keep".utf8))
  }

  func testRestoreRejectsChangedPayloadAndTraversalReceipt() throws {
    let temporary = try temporary()
    defer { try? FileManager.default.removeItem(at: temporary) }
    let (root, item) = try library(in: temporary)
    let backup = temporary.appendingPathComponent("backup.designerlibrary")
    _ = try LibraryArchive.create(from: root, at: backup)
    let receipt = backup.appendingPathComponent("designer-library-backup.json")
    let original = try Data(contentsOf: receipt)
    var encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
    var inventory = try XCTUnwrap(encoded["inventory"] as? [String: Any])
    var files = try XCTUnwrap(inventory["files"] as? [[String: Any]])
    files[0]["path"] = "../escape"
    inventory["files"] = files
    encoded["inventory"] = inventory
    try JSONSerialization.data(withJSONObject: encoded).write(to: receipt)
    let restored = temporary.appendingPathComponent("should-not-exist")
    XCTAssertThrowsError(try LibraryArchive.restore(from: backup, at: restored))
    XCTAssertFalse(FileManager.default.fileExists(atPath: restored.path))
    try original.write(to: receipt)
    let payload = backup.appendingPathComponent("Shelf").appendingPathComponent(try XCTUnwrap(item.filename))
    try Data("corrupted".utf8).write(to: payload)
    XCTAssertThrowsError(try LibraryArchive.restore(from: backup, at: restored))
    XCTAssertFalse(FileManager.default.fileExists(atPath: restored.path))
  }

  func testInspectRejectsMalformedFoldersBeforeSwitching() throws {
    let temporary = try temporary()
    defer { try? FileManager.default.removeItem(at: temporary) }
    let (root, _) = try library(in: temporary)
    try Data("{broken".utf8).write(to: root.appendingPathComponent("inspiration-folders.json"))
    XCTAssertThrowsError(try LibraryArchive.inspect(root))
  }
}
