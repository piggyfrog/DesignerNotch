import AppKit
import Combine
import Foundation
import IslandCore
import XCTest
@testable import WorkbenchKit

@MainActor final class SelectedFileImportsTests: XCTestCase {
  private func makeFiles(_ count: Int) throws -> (URL, WorkbenchModel, [URL]) {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    let model = WorkbenchModel(root: dir.appendingPathComponent("State"))
    let files = try (0..<count).map { i in
      let url = dir.appendingPathComponent("样图 \(i).png")
      try TestRaster.writePNG(to: url, width: 20 + i, height: 30)
      return url
    }
    return (dir, model, files)
  }

  private func finish(_ model: WorkbenchModel) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while model.selectedFiles.importing && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertFalse(model.selectedFiles.importing)
    XCTAssertEqual(model.pendingImports, 0)
  }

  func testDuplicateDestinationsStaySeparateFromTheNewestImportAcrossQueuedDrops() async throws {
    let (dir, model, files) = try makeFiles(4)
    defer { try? FileManager.default.removeItem(at: dir) }
    model.selectedFiles.enqueue([files[0], files[1]], model: model, revealShelf: false)
    try await finish(model)
    let first = model.items[1], second = model.items[0]
    let alias = dir.appendingPathComponent("另一个\n文件名.png")
    try FileManager.default.copyItem(at: files[0], to: alias)
    model.selectedFiles.enqueue([files[1], files[2], alias], model: model, revealShelf: false)
    model.selectedFiles.enqueue([files[0], files[3]], model: model, revealShelf: false, source: .drop(pinImages: false))
    try await finish(model)
    let receipt = try XCTUnwrap(model.selectedFiles.receipt)
    XCTAssertEqual(receipt.processed, 5)
    XCTAssertEqual(receipt.added, 2)
    XCTAssertEqual(receipt.duplicates, 3)
    XCTAssertEqual(receipt.existing.map(\.id), [second.id, first.id])
    XCTAssertEqual(receipt.existing[1].names, ["另一个 文件名.png", files[0].lastPathComponent])
    XCTAssertEqual(receipt.latestID, model.items.first?.id)
    XCTAssertFalse(receipt.existing.contains { $0.id == receipt.latestID })
    XCTAssertEqual(model.items.count, 4)
    try model.applyImageContentTitles([first.id: "大海和礁石"], replacingExisting: true)
    for term in ["另一个", "礁石", files[0].lastPathComponent] {
      let filtered = try await ExistingImportSearch(term: term, entries: receipt.existing, items: model.items).results()
      XCTAssertEqual(filtered.map(\.id), [first.id], term)
    }
    let absent = try await ExistingImportSearch(term: dir.path, entries: receipt.existing, items: model.items).results()
    XCTAssertTrue(absent.isEmpty)
    model.selectedFiles.enqueue([files[1]], model: model, revealShelf: false)
    XCTAssertNil(model.selectedFiles.receipt)
    try await finish(model)
    XCTAssertEqual(model.selectedFiles.receipt?.existing.map(\.id), [second.id])
    XCTAssertEqual(model.items.count, 4)
  }

  func testRepetitionsWithinOneSelectionKeepOneDestinationEvenIfRemovedLater() async throws {
    let (dir, model, files) = try makeFiles(1)
    defer { try? FileManager.default.removeItem(at: dir) }
    model.selectedFiles.enqueue([files[0], files[0], files[0]], model: model, revealShelf: false)
    try await finish(model)
    let receipt = try XCTUnwrap(model.selectedFiles.receipt)
    let item = try XCTUnwrap(model.items.first)
    XCTAssertEqual(receipt.existing.map(\.id), [item.id])
    XCTAssertEqual(receipt.existing.first?.names.count, 2)
    XCTAssertEqual(receipt.duplicates, 2)
    XCTAssertEqual(model.items.count, 1)
    model.remove(item)
    let matches = try await ExistingImportSearch(term: "样图", entries: receipt.existing, items: model.items).results()
    XCTAssertEqual(matches.map(\.id), [item.id])
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertNil(model.store?.item(withID: item.id))
  }

  func testCancelBeforeStartingAndImmediatelyChooseAgain() async throws {
    let (dir, model, files) = try makeFiles(3)
    defer { try? FileManager.default.removeItem(at: dir) }
    model.selectedFiles.enqueue(files, model: model, revealShelf: false)
    XCTAssertEqual(model.pendingImports, 3)
    model.cancelPendingImports()
    XCTAssertEqual(model.pendingImports, 0)
    XCTAssertTrue(model.selectedFiles.receipt?.cancelled == true)
    model.selectedFiles.enqueue([files[2]], model: model, revealShelf: false)
    try await finish(model)
    XCTAssertEqual(model.items.count, 1)
    XCTAssertEqual(model.selectedFiles.receipt?.added, 1)
    XCTAssertEqual(model.selectedFiles.receipt?.latestID, model.items.first?.id)
    XCTAssertNil(model.error)
  }

  func testOverlappingSelectionsShowOneResultIncludingEarlierSuccessesAndFailures() async throws {
    let (dir, model, files) = try makeFiles(3)
    defer { try? FileManager.default.removeItem(at: dir) }
    let missing = dir.appendingPathComponent("已经移走的图片.png")
    var receipts: [SelectedFileImports.Receipt] = []
    let observation = model.selectedFiles.$receipt.compactMap { $0 }.sink { receipts.append($0) }
    defer { observation.cancel() }
    model.selectedFiles.enqueue([files[0], files[1], missing], model: model, revealShelf: false)
    model.selectedFiles.enqueue([files[1], files[2]], model: model, revealShelf: false, source: .drop(pinImages: false))
    XCTAssertEqual(model.pendingImports, 5)
    try await finish(model)
    let receipt = try XCTUnwrap(receipts.last)
    XCTAssertEqual(receipts.count, 1)
    XCTAssertEqual(receipt.total, 5)
    XCTAssertEqual(receipt.processed, 5)
    XCTAssertEqual(receipt.summary, "已导入 3 项 · 1 项已在库中 · 1 项失败")
    XCTAssertTrue(receipt.firstError?.contains(missing.lastPathComponent) == true)
    XCTAssertEqual(receipt.latestID, model.items.first?.id)
    XCTAssertEqual(model.items.compactMap(\.imageOrigin), [.drop, .file, .file])
    XCTAssertTrue(model.error?.contains(receipt.summary) == true)
    model.selectedFiles.enqueue([files[1]], model: model, revealShelf: false)
    try await finish(model)
    XCTAssertEqual(receipts.count, 2)
    XCTAssertEqual(receipts.last?.summary, "1 项已在库中")
  }

  func testFailureDetailKeepsOrderDisambiguatesNamesAndCopiesOnlyFailedItems() async throws {
    let (dir, model, files) = try makeFiles(1)
    defer { try? FileManager.default.removeItem(at: dir) }
    let a = dir.appendingPathComponent("春季/主视觉.png")
    let b = dir.appendingPathComponent("秋季/主视觉.png")
    let c = dir.appendingPathComponent("不公开的上级目录/蓝色\n花园.mov")
    model.selectedFiles.enqueue([a, files[0], b, c, files[0]], model: model, revealShelf: false)
    try await finish(model)
    let message = try XCTUnwrap(model.error)
    let report = try XCTUnwrap(model.selectedFiles.receipt(forError: message))
    XCTAssertNil(model.selectedFiles.receipt(forError: "另一个操作失败"))
    XCTAssertEqual(report.summary, "已导入 1 项 · 1 项已在库中 · 3 项失败")
    XCTAssertEqual(report.failureRows.map(\.name), ["春季 / 主视觉.png", "秋季 / 主视觉.png", "蓝色 花园.mov"])
    XCTAssertTrue(report.failures.allSatisfy { $0.reason == "找不到源文件" })
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    XCTAssertTrue(ClipboardWriter.write(report.failureList, to: board))
    let result = try XCTUnwrap(board.string(forType: .string))
    XCTAssertEqual(result.components(separatedBy: "\n").count, 3)
    XCTAssertFalse(result.contains(dir.path))
    XCTAssertFalse(result.contains("不公开的上级目录"))
    XCTAssertFalse(result.contains(files[0].lastPathComponent))
    XCTAssertEqual(model.items.map(\.title), [files[0].lastPathComponent])
  }

  func testFailureDetailsGiveDistinctLocalReasonsWithoutErrorPaths() {
    let file = URL(fileURLWithPath: "/private/directory/example.png")
    for (code, reason) in [(CocoaError.Code.fileReadNoPermission, "无法读取源文件"),
      (.fileWriteNoPermission, "无法写入灵感库"), (.fileWriteOutOfSpace, "资料库所在磁盘空间不足")] {
      let error = CocoaError(code, userInfo: [NSFilePathErrorKey: file.path])
      let failure = SelectedFileImports.Failure(file: file, error: error)
      XCTAssertEqual(failure.line, "example.png · " + reason)
    }
    XCTAssertEqual(SelectedFileImports.Failure(file: file, error: ShelfError.fileTooLarge).reason,
      ShelfError.fileTooLarge.localizedDescription)
  }

  func testIssueSearchCombinesFolderFilenameAndReasonInReportOrder() throws {
    let rows = [
      LibraryImportIssue(name: "春季 / 主视觉.png", reason: "找不到源文件"),
      LibraryImportIssue(name: "秋季 / 主视觉.PNG", reason: "找不到源文件"),
      LibraryImportIssue(name: "品牌动画.mov", reason: "文件已保存，信息待补全"),
      LibraryImportIssue(name: "主视觉 3.png", reason: "资料库已满，未添加"),
    ]
    XCTAssertEqual(try LibraryImportIssue.filtered(rows, by: " \t "), rows)
    XCTAssertEqual(try LibraryImportIssue.filtered(rows, by: " PNG 找不到 "), Array(rows.prefix(2)))
    XCTAssertEqual(try LibraryImportIssue.filtered(rows, by: "秋季  主视觉\t源文件"), [rows[1]])
    XCTAssertEqual(try LibraryImportIssue.filtered(rows, by: "待补全 MOV"), [rows[2]])
    XCTAssertEqual(try LibraryImportIssue.filtered(rows, by: "已满"), [rows[3]])
    XCTAssertTrue(try LibraryImportIssue.filtered(rows, by: "秋季 mov").isEmpty)
    XCTAssertEqual(try LibraryImportIssue.filtered(rows, by: "PNG 秋季").map(\.line),
      ["秋季 / 主视觉.PNG · 找不到源文件"])
  }

  func testReplacingAnIssueSearchCancelsThePreviousScan() async throws {
    let rows = Array(repeating: LibraryImportIssue(name: "样图.png", reason: "找不到源文件"), count: 10_000)
    let search = Task { @MainActor in try LibraryImportIssue.filtered(rows, by: "样图") }
    search.cancel()
    do {
      _ = try await search.value
      XCTFail("A cancelled search must not publish its previous results")
    } catch is CancellationError {}
  }

  func testHoverHelpExplainsAnImportLimitWithoutRevealingNamesOrPaths() throws {
    XCTAssertNil(SelectedFileImports.Receipt(total: 1).failureSummary)
    let url = URL(fileURLWithPath: "/private/client/未公开样图.png")
    let size = ByteCountFormatter.string(fromByteCount: Int64(ShelfLimits.library.maxFileBytes), countStyle: .file)
    let samples: [(Error, String)] = [
      (ShelfError.tooManyItems, ShelfLimits.library.maxItems.formatted()),
      (ShelfError.fileTooLarge, size),
      (CocoaError(.fileWriteOutOfSpace), "所在的磁盘"),
      (CocoaError(.fileReadNoSuchFile), "找不到源文件"),
    ]
    for (error, text) in samples {
      var result = SelectedFileImports.Receipt(total: 24)
      result.failures = Array(repeating: .init(file: url, error: error), count: result.total)
      let hint = try XCTUnwrap(result.failureSummary)
      XCTAssertTrue(hint.contains(text))
      XCTAssertFalse(hint.contains("未公开样图"))
      XCTAssertFalse(hint.contains("client"))
      XCTAssertEqual(hint.split(separator: "\n").count, 1)
    }
  }

  func testMixedFailureHelpCountsOnlyFailuresAndKeepsTheFullListIntact() throws {
    let url = URL(fileURLWithPath: "/private/client/样图.png")
    var result = SelectedFileImports.Receipt(total: 9)
    result.added = 2
    result.duplicates = 1
    let causes: [Error] = [ShelfError.tooManyItems, CocoaError(.fileReadNoSuchFile),
      CocoaError(.fileReadNoPermission), CocoaError(.fileReadNoSuchFile),
      CocoaError(.fileReadNoSuchFile), CocoaError(.fileReadNoPermission)]
    result.failures = causes.map { .init(file: url, error: $0) }
    let before = result.failureList
    let summary = try XCTUnwrap(result.failureSummary)
    XCTAssertEqual(summary, """
      3 项 · 找不到源文件
      2 项 · 无法读取源文件
      另有 1 项失败
      """)
    XCTAssertEqual(result.failureList, before)
    XCTAssertEqual(result.failureRows.count, 6)
    XCTAssertFalse(summary.contains("资料库管理"))
  }

  func testFailureHelpUsesFirstSeenOrderForTiesInALargeSelection() throws {
    let url = URL(fileURLWithPath: "/private/source/image.png")
    var result = SelectedFileImports.Receipt(total: 10_000)
    let a = SelectedFileImports.Failure(file: url, error: CocoaError(.fileWriteNoPermission))
    let b = SelectedFileImports.Failure(file: url, error: CocoaError(.fileReadNoSuchFile))
    result.failures = Array(repeating: a, count: 5_000) + Array(repeating: b, count: 5_000)
    let lines = try XCTUnwrap(result.failureSummary).split(separator: "\n")
    XCTAssertEqual(lines, ["5000 项 · 无法写入灵感库", "5000 项 · 找不到源文件"])
  }

  func testFailureGuidanceDistinguishesLibraryLimitLocalFileLimitAndVolumeSpace() throws {
    let file = URL(fileURLWithPath: "/private/directory/单张图片.png")
    let maximum = ByteCountFormatter.string(fromByteCount: Int64(ShelfLimits.library.maxFileBytes), countStyle: .file)
    let samples: [(Error, SelectedFileImports.Failure.Limit, String)] = [
      (ShelfError.tooManyItems, .items, ShelfLimits.library.maxItems.formatted()),
      (ShelfError.fileTooLarge, .file, maximum),
      (CocoaError(.fileWriteOutOfSpace), .disk, "所在的磁盘"),
    ]
    for (error, limit, expected) in samples {
      let failure = SelectedFileImports.Failure(file: file, error: error)
      var result = SelectedFileImports.Receipt(total: 1)
      result.failures = [failure]
      XCTAssertEqual(failure.limit, limit)
      XCTAssertTrue(try XCTUnwrap(result.failureGuidance).contains(expected))
      XCTAssertTrue(try XCTUnwrap(result.failureMessage).contains(file.lastPathComponent))
      XCTAssertFalse(try XCTUnwrap(result.failureMessage).contains(file.path))
      result.total += 1
      result.failures.append(failure)
      XCTAssertEqual(result.failureMessage, result.summary + "\n" + limit.guidance)
      result.total += 1
      result.failures.append(.init(file: file, error: CocoaError(.fileReadNoSuchFile)))
      XCTAssertNil(result.failureGuidance)
      XCTAssertEqual(result.failureMessage, result.summary + "\n" + failure.line)
    }
  }

  func testLastFailureSurvivesAlertDismissalUntilNextBatchWithoutChangingAnOpenReport() async throws {
    let (dir, model, files) = try makeFiles(1)
    defer { try? FileManager.default.removeItem(at: dir) }
    let missing = dir.appendingPathComponent("找不到.png")
    model.selectedFiles.enqueue([missing], model: model, revealShelf: false)
    try await finish(model)
    let alert = try XCTUnwrap(model.error)
    model.error = nil
    let snapshot = try XCTUnwrap(model.selectedFiles.receipt)
    XCTAssertEqual(snapshot.failed, 1)
    XCTAssertEqual(snapshot.failureList, "找不到.png · 找不到源文件")
    XCTAssertEqual(model.selectedFiles.receipt(forError: alert), snapshot)
    model.selectedFiles.enqueue(files, model: model, revealShelf: false)
    XCTAssertNil(model.selectedFiles.receipt)
    try await finish(model)
    XCTAssertEqual(model.selectedFiles.receipt?.failed, 0)
    XCTAssertNil(model.selectedFiles.receipt(forError: alert))
    XCTAssertEqual(snapshot.failureList, "找不到.png · 找不到源文件")
  }

  func testCancelOfMultipleQueuedSelectionsIncludesAllFilesAndAnyCompletedOnes() async throws {
    let (dir, model, files) = try makeFiles(4)
    defer { try? FileManager.default.removeItem(at: dir) }
    model.selectedFiles.enqueue([files[0]], model: model, revealShelf: false)
    model.selectedFiles.enqueue(Array(files.dropFirst()), model: model, revealShelf: false)
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while model.items.isEmpty && ContinuousClock.now < deadline { await Task.yield() }
    model.cancelPendingImports()
    let report = try XCTUnwrap(model.selectedFiles.receipt)
    XCTAssertTrue(report.cancelled)
    XCTAssertEqual(report.total, files.count)
    XCTAssertGreaterThan(report.added, 0)
    XCTAssertEqual(report.added, model.items.count)
    XCTAssertEqual(report.latestID, model.items.first?.id)
    XCTAssertEqual(model.pendingImports, 0)
  }

  func testDelayedImportKeepsWorkbenchNavigationAndSearchChangedWhileSaving() async throws {
    let (dir, model, files) = try makeFiles(3)
    defer { try? FileManager.default.removeItem(at: dir) }
    model.selectedFiles.enqueue([files[0]], model: model, revealShelf: true)
    model.selectedTab = 4
    try await finish(model)
    XCTAssertEqual(model.selectedTab, 4)
    model.selectedTab = 1
    model.selectedFiles.enqueue([files[1]], model: model, revealShelf: true, source: .drop(pinImages: true))
    model.shelfQuery = "新输入的搜索词"
    try await finish(model)
    XCTAssertEqual(model.shelfQuery, "新输入的搜索词")
    XCTAssertEqual(model.pinnedImages.map(\.id), [model.items.first?.id].compactMap { $0 })
    model.selectedTab = 4
    model.selectedFiles.enqueue([files[2]], model: model, revealShelf: true)
    try await finish(model)
    XCTAssertEqual(model.selectedTab, 1)
    XCTAssertEqual(model.shelfQuery, "")
  }

  func testLargePanelSelectionIsSerialAndCancellationKeepsOnlyCommittedItems() async throws {
    let (dir, model, files) = try makeFiles(31)
    defer { try? FileManager.default.removeItem(at: dir) }
    model.selectedTab = 3
    model.shelfQuery = "原来的筛选"
    model.selectedFiles.enqueue(files, model: model, revealShelf: false)
    XCTAssertEqual(model.pendingImports, files.count)
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while model.items.count < 2 && ContinuousClock.now < deadline { await Task.yield() }
    model.cancelPendingImports()
    let saved = model.items
    XCTAssertGreaterThanOrEqual(saved.count, 2)
    XCTAssertLessThan(saved.count, files.count)
    XCTAssertEqual(model.selectedFiles.receipt?.added, saved.count)
    XCTAssertTrue(model.selectedFiles.receipt?.cancelled == true)
    XCTAssertEqual(model.selectedTab, 3)
    XCTAssertEqual(model.shelfQuery, "原来的筛选")
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertEqual(model.items, saved)
    XCTAssertEqual(try ShelfStore(root: try XCTUnwrap(model.store?.root)).items, saved)
    XCTAssertTrue(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: XCTUnwrap(model.store?.root.path))
      .filter { $0.hasSuffix(".png") }.count, saved.count)
  }

  func testCancelAfterSavingDoesNotPinOrConsumeTheNextImport() async throws {
    let (dir, model, files) = try makeFiles(4)
    defer { try? FileManager.default.removeItem(at: dir) }
    let receipt = model.$imageSaveReceipt.compactMap { $0 }.prefix(1).sink { _ in
      model.cancelPendingImports()
      model.selectedFiles.enqueue([files[2], files[3]], model: model, revealShelf: false)
    }
    defer { receipt.cancel() }
    model.selectedFiles.enqueue([files[0], files[1]], model: model,
      revealShelf: true, source: .drop(pinImages: true))
    try await finish(model)
    XCTAssertEqual(model.items.map(\.title), [files[3], files[2], files[0]].map(\.lastPathComponent))
    XCTAssertEqual(model.items.compactMap(\.imageOrigin), [.file, .file, .drop])
    XCTAssertEqual(model.selectedFiles.receipt?.added, 2)
    XCTAssertTrue(model.pinnedImages.isEmpty)
    XCTAssertNil(model.error)
  }

  func testRemovingASavedImageDuringPinPreparationNeverResurrectsIt() async throws {
    let (dir, model, files) = try makeFiles(2)
    defer { try? FileManager.default.removeItem(at: dir) }
    try TestRaster.writePNG(to: files[0], width: 2200, height: 1600)
    var removal: Task<Void, Never>?
    let sub = model.$imageSaveReceipt.compactMap { $0 }.prefix(1).sink { receipt in
      removal = Task { @MainActor in
        if let item = model.store?.item(withID: receipt.itemID) { model.remove(item) }
      }
    }
    defer { sub.cancel() }
    model.selectedFiles.enqueue(files, model: model, revealShelf: true, source: .drop(pinImages: true))
    try await finish(model)
    await removal?.value
    XCTAssertEqual(model.items.map(\.title), [files[1].lastPathComponent])
    XCTAssertEqual(model.pinnedImages.map(\.id), model.items.map(\.id))
    XCTAssertEqual(model.deletedItems.count, 1)
    XCTAssertNil(model.error)
  }

  func testDuplicateFailureAndMixedMediaAreCountedWithoutStoppingTheBatch() async throws {
    let (dir, model, files) = try makeFiles(2)
    defer { try? FileManager.default.removeItem(at: dir) }
    let movie = dir.appendingPathComponent("动画.mov")
    try Data("movie fixture".utf8).write(to: movie)
    let missing = dir.appendingPathComponent("missing.png")
    model.selectedFiles.enqueue([files[0], files[0], missing, movie, files[1]], model: model, revealShelf: true)
    try await finish(model)
    let report = try XCTUnwrap(model.selectedFiles.receipt)
    XCTAssertEqual(report.added, 3)
    XCTAssertEqual(report.duplicates, 1)
    XCTAssertEqual(report.failed, 1)
    XCTAssertEqual(report.processed, report.total)
    XCTAssertFalse(report.cancelled)
    XCTAssertEqual(model.items.count, 3)
    XCTAssertTrue(model.error?.contains("missing.png") == true)
    XCTAssertEqual(model.items.filter { $0.autoDescribeImage == true }.count, 2)
    XCTAssertTrue(model.items[1].autoDescribeVideo == true)
    XCTAssertTrue(model.items[1].videoNamePending == true)
    XCTAssertEqual(model.imageSaveReceipt?.itemID, model.items.first?.id)
    XCTAssertEqual(report.latestID, model.items.first?.id)
  }
}
