import AppKit
import Foundation
import IslandCore
import XCTest

@testable import WorkbenchKit

final class InspirationFolderTests: XCTestCase {
  func testReviewDoesNotRecommendImagesMatchingExplicitExclusions() {
    let plain = ShelfItem(title: "几何海报", filename: "1.jpg")
    let portrait = ShelfItem(title: "红色人像", filename: "2.jpg")
    let label = ShelfItem(title: "海报", filename: "3.jpg")
    let description = ShelfItem(title: "封面", filename: "4.jpg")
    let items = [plain, portrait, label, description]
    let tags = [plain.id: ["红色"], label.id: ["红色", "人像"], description.id: ["红色"]]
    let texts = [description.id: "人像在右侧"]
    for request in ["红色，不要人像", "排除人像的红色", "红色 不含人像", "红色，不要汽车和人像",
      "排除人像、汽车或动物的红色"] {
      let result = InspirationFolderMatcher(description: request).candidates(for: items,
        tags: tags, descriptions: texts)
      XCTAssertEqual(result.map(\.id), [plain.id], request)
      XCTAssertEqual(result.first?.terms, ["红色"])
    }
    XCTAssertTrue(InspirationFolderMatcher(description: "不要人像")
      .candidates(for: items, tags: tags, descriptions: texts).isEmpty)
  }

  @MainActor func testInternalImageDropAndUndoKeepOriginalPinMetadataAndFinderCopy() async throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root.appendingPathComponent("Library"))
    let file = root.appendingPathComponent("cover.png")
    try TestRaster.writePNG(to: file)
    let item = try XCTUnwrap(model.saveImportedFile(file)?.item)
    XCTAssertTrue(model.pin(item))
    let descriptions = PinnedImageDescriptionStore(root: model.root, writeAccess: { true })
    try descriptions.mergeImported(tags: ["海报"], description: "新年海报", for: item.id)
    let owned = try XCTUnwrap(model.url(for: item))
    let bytes = try Data(contentsOf: owned)
    let folders = InspirationFolders(model: model)
    let target = try folders.save(name: "新年", description: "")
    let provider = folders.dragProvider(for: item, file: owned)
    XCTAssertTrue(provider.hasItemConformingToTypeIdentifier("public.png"))
    XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(InspirationFolders.dragType))
    XCTAssertFalse(WorkbenchDropReceiver.accept([provider], model: model))
    XCTAssertEqual(model.pendingImports, 0)
    XCTAssertTrue(folders.accept([provider], into: target))
    for _ in 0..<120 where folders.lastMove == nil { try await Task.sleep(for: .milliseconds(5)) }
    let receipt = try XCTUnwrap(folders.lastMove)
    XCTAssertEqual(receipt.summary, "已移入「新年」")
    XCTAssertEqual(InspirationFolders(model: model).folderID(for: item.id), target.id)
    XCTAssertFalse(folders.accept([provider], into: target))
    try folders.undo(receipt)
    XCTAssertNil(folders.lastMove)
    XCTAssertNil(InspirationFolders(model: model).folderID(for: item.id))
    XCTAssertThrowsError(try folders.undo(receipt))
    XCTAssertEqual(model.items.map(\.id), [item.id])
    XCTAssertEqual(model.pinnedImages.map(\.id), [item.id])
    let saved = PinnedImageDescriptionStore(root: model.root, writeAccess: { false })
    XCTAssertEqual(saved.tagsByImage[item.id], ["海报"])
    XCTAssertEqual(saved.descriptionsByImage[item.id], "新年海报")
    XCTAssertEqual(try Data(contentsOf: owned), bytes)
  }

  @MainActor func testMovingVideoBetweenFoldersAndRemovingItCanBeUndone() async throws {
    let root = try LibraryVideo.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("clip.mov")
    try await TestVideo.write(to: file)
    let model = WorkbenchModel(root: root.appendingPathComponent("Library"))
    let item = try XCTUnwrap(model.saveImportedFile(file)?.item)
    let folders = InspirationFolders(model: model)
    let source = try folders.save(name: "短片", description: "")
    let target = try folders.save(name: "春季", description: "")
    try folders.move([item.id], into: source)
    let provider = folders.dragProvider(for: item, file: try XCTUnwrap(model.url(for: item)))
    XCTAssertFalse(folders.acceptsDrag(into: source))
    XCTAssertFalse(folders.accept([provider], into: source))
    XCTAssertTrue(folders.accept([provider], into: target))
    for _ in 0..<120 where folders.lastMove == nil { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertEqual(folders.folderID(for: item.id), target.id)
    try folders.undo(XCTUnwrap(folders.lastMove))
    XCTAssertEqual(folders.folderID(for: item.id), source.id)
    try folders.file(item, into: nil)
    let removed = try XCTUnwrap(folders.lastMove)
    XCTAssertEqual(removed.summary, "已移出「短片」")
    try folders.undo(removed)
    XCTAssertEqual(folders.folderID(for: item.id), source.id)
    try folders.file(item, into: target)
    let old = try XCTUnwrap(folders.lastMove)
    try folders.move([item.id], into: nil)
    try folders.move([item.id], into: target)
    XCTAssertThrowsError(try folders.undo(old))
    XCTAssertEqual(folders.folderID(for: item.id), target.id)
  }

  @MainActor func testFolderDropRejectsOtherSessionsOldTicketsUnsupportedAndStaleChanges() async throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root.appendingPathComponent("Library"))
    let file = root.appendingPathComponent("sample.png")
    try TestRaster.writePNG(to: file)
    let item = try XCTUnwrap(model.saveImportedFile(file)?.item)
    let folders = InspirationFolders(model: model)
    let target = try folders.save(name: "冬季", description: "")
    let other = try folders.save(name: "商拍", description: "")
    let owned = try XCTUnwrap(model.url(for: item))
    let stale = folders.dragProvider(for: item, file: owned)
    let provider = folders.dragProvider(for: item, file: owned)
    XCTAssertFalse(folders.accept([provider, stale], into: target))
    XCTAssertFalse(folders.accept([ShelfDragProvider.make(file: file, title: "outside.png")], into: target))
    XCTAssertFalse(InspirationFolders(model: model).accept([provider], into: target))
    model.libraryOperationActive = true
    XCTAssertFalse(folders.accept([provider], into: target))
    model.libraryOperationActive = false
    _ = folders.accept([stale], into: target)
    let fake = NSItemProvider(item: item.id.uuidString as NSString, typeIdentifier: InspirationFolders.dragType)
    _ = folders.accept([fake], into: target)
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertNil(folders.folderID(for: item.id))
    XCTAssertTrue(folders.accept([provider], into: target))
    try folders.move([item.id], into: other)
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(folders.folderID(for: item.id), other.id)
    XCTAssertNil(folders.lastMove)
    _ = folders.dragProvider(for: item, file: owned)
    try folders.remove(target)
    XCTAssertFalse(folders.acceptsDrag(into: target))
    let note = ShelfItem(title: "note", text: "文字")
    XCTAssertFalse(folders.dragProvider(for: note, file: file)
      .hasItemConformingToTypeIdentifier(InspirationFolders.dragType))
  }

  @MainActor func testMovingAndRemovingFoldersPreservesTheShelfAndPin() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let state = root.appendingPathComponent("Library")
    let model = WorkbenchModel(root: state)
    let file = root.appendingPathComponent("sample.png")
    try TestRaster.writePNG(to: file)
    let item = try XCTUnwrap(model.saveImportedFile(file)?.item)
    XCTAssertTrue(model.pin(item))
    let shelf = try XCTUnwrap(model.url(for: item))
    let original = try Data(contentsOf: shelf)
    let folders = InspirationFolders(model: model)
    let initial = try folders.save(name: " 海报 ", description: "紫色 圆环")
    let other = try folders.save(name: "插画", description: "几何构图")
    let duplicateStore = InspirationFolders(model: model)

    try folders.move([item.id], into: initial)
    XCTAssertThrowsError(try duplicateStore.move([item.id], into: other))
    let reopened = InspirationFolders(model: model)
    XCTAssertEqual(reopened.folderID(for: item.id), initial.id)
    XCTAssertThrowsError(try reopened.move([item.id, UUID()], into: other))
    XCTAssertEqual(reopened.folderID(for: item.id), initial.id)
    let edited = try reopened.save(name: "海报精选", description: initial.description, replacing: initial)
    XCTAssertEqual(edited.id, initial.id)
    XCTAssertEqual(reopened.folderID(for: item.id), edited.id)
    try reopened.move([item.id], into: other)
    XCTAssertEqual(reopened.folderID(for: item.id), other.id)
    try reopened.remove(other)
    XCTAssertNil(InspirationFolders(model: model).folderID(for: item.id))
    XCTAssertEqual(model.items.map(\.id), [item.id])
    XCTAssertTrue(model.isPinned(item.id))
    XCTAssertEqual(try Data(contentsOf: shelf), original)
  }

  func testMatcherUsesTitleTagsAndDescriptionAndRequiresMultipleTerms() {
    let full = ShelfItem(title: "海报", filename: "poster.png")
    let partial = ShelfItem(title: "紫色海报", filename: "second.png")
    let unrelated = ShelfItem(title: "浅紫色家具", filename: "chair.png")
    let matches = InspirationFolderMatcher(description: "紫色 圆环 海报").candidates(
      for: [partial, unrelated, full],
      tags: [full.id: ["紫色插画"]],
      descriptions: [full.id: "居中放置一个圆环"])
    XCTAssertEqual(matches.map(\.id), [full.id, partial.id])
    XCTAssertTrue(matches[0].terms.contains("圆环"))
    XCTAssertEqual(matches[0].summary, "标签 · 紫色　名称 · 海报　描述 · 圆环")
  }

  @MainActor func testReviewExcludesMissingFilesAndOtherMediaAndDoesNotMoveFiledImagesByDefault() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root.appendingPathComponent("Library"))
    let folders = InspirationFolders(model: model)
    let destination = try folders.save(name: "风景", description: "蓝色")
    let other = try folders.save(name: "首页", description: "")
    var images = [ShelfItem]()
    for i in 0..<4 {
      let file = root.appendingPathComponent("\(i).png")
      try TestRaster.writePNG(to: file, variant: i)
      images.append(try XCTUnwrap(model.saveImportedFile(file, title: "蓝色 \(i)")?.item))
    }
    try folders.move([images[0].id], into: destination)
    try folders.move([images[1].id], into: other)
    try FileManager.default.removeItem(at: XCTUnwrap(model.url(for: images[3])))
    let items = model.items + [ShelfItem(title: "蓝色视频", filename: "blue.mov"),
      ShelfItem(title: "蓝色", text: "蓝色")]
    let request = FolderReviewRequest(folder: destination, items: items, assignments: folders.assignments,
      tags: [:], descriptions: [images[1].id: "蓝色海报"], revision: 0, canDescribe: true)
    let result = await request.resolve(in: model)
    let review = try XCTUnwrap(result)
    XCTAssertEqual(review.ids, [images[1].id, images[2].id])
    XCTAssertEqual(review.unfiled, [images[2].id])
    XCTAssertEqual(review.missing, [images[2].id])
    XCTAssertEqual(folders.folderID(for: images[1].id), other.id)
    XCTAssertNil(folders.folderID(for: images[2].id))
    let task = Task { @MainActor in await request.resolve(in: model) }
    task.cancel()
    let cancelled = await task.value
    XCTAssertNil(cancelled)
  }

  func testReviewRefreshKeepsManualChoicesAndEvidenceWithoutChoosingNewOrMovedMatches() throws {
    let folder = InspirationFolder(id: UUID(), name: "海报", description: "紫色 圆环 海报")
    let a = ShelfItem(title: "图一", filename: "1.png")
    let b = ShelfItem(title: "圆环海报", filename: "2.png")
    let c = ShelfItem(title: "圆环海报", filename: "3.png")
    func review(_ images: [ShelfItem], assigned: [UUID: UUID]) -> FolderReviewResults {
      let input = FolderReviewRequest(folder: folder, items: images, assignments: assigned,
        tags: [a.id: ["紫色"]], descriptions: [a.id: "中心有白色圆环"], revision: 1, canDescribe: false)
      let matcher = InspirationFolderMatcher(description: folder.description)
      let candidates = matcher.candidates(for: images, tags: input.tags, descriptions: input.descriptions)
      return FolderReviewResults(request: input, terms: matcher.terms, candidates: candidates, missing: [])
    }
    let previous = review([a, b], assigned: [:])
    let latest = review([a, b, c], assigned: [b.id: UUID()])
    XCTAssertEqual(latest.selection(retaining: nil, from: nil), [a.id, c.id])
    XCTAssertEqual(latest.selection(retaining: [a.id, b.id], from: previous), [a.id])
    XCTAssertEqual(latest.selection(retaining: [], from: previous), [])
    let match = try XCTUnwrap(latest.candidates.first { $0.id == a.id })
    XCTAssertEqual(latest.evidence(for: match), "标签 · 紫色　描述 · 圆环\n中心有白色圆环\n未匹配 · 海报")
  }
}
