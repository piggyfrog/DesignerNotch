import Foundation
import IslandCore
import XCTest

@testable import WorkbenchKit

final class EagleLibraryImportTests: XCTestCase {
  private func temporary() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private func asset(file: URL, id: String = "EAGLE1", name: String = "雨后的街道",
    kind: EagleImportAsset.Kind = .image, tags: [String] = ["城市", "暖色"],
    description: String = "雨后街道的暖黄色灯光", folderIDs: [String] = ["LEAF"]
  ) throws -> EagleImportAsset {
    EagleImportAsset(id: id, fileURL: file, name: name, kind: kind, tags: tags,
      description: description, sourceURL: URL(string: "https://example.com/reference"),
      folderIDs: folderIDs, created: Date(timeIntervalSince1970: 1_600_000_000),
      modified: Date(timeIntervalSince1970: 1_600_000_100),
      byteCount: Int64(try Data(contentsOf: file).count))
  }

  private func plan(asset: EagleImportAsset, root: URL) -> EagleImportPlan {
    EagleImportPlan(root: root, assets: [asset], folders: [
      EagleImportFolder(id: "ROOT", name: "收藏", path: ["收藏"], description: "原文件夹"),
      EagleImportFolder(id: "LEAF", name: "摄影", path: ["收藏", "摄影"], description: "街道与色彩"),
    ], skipped: [])
  }

  @MainActor private func environment(root: URL) -> (WorkbenchModel, ImagePromptCoordinator, InspirationFolders) {
    let model = WorkbenchModel(root: root.appendingPathComponent("Library"))
    let prompts = ImagePromptCoordinator(model: model, root: model.root.appendingPathComponent("LocalModels"),
      writeAccess: { model.mayWrite })
    return (model, prompts, InspirationFolders(model: model))
  }

  @MainActor func testImageImportMapsNameDatesSourceTagsDescriptionAndNestedFolder() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("original.png")
    try TestRaster.writePNG(to: file)
    let original = try Data(contentsOf: file)
    let source = try asset(file: file)
    let plan = plan(asset: source, root: root)
    let (model, prompts, folders) = environment(root: root)
    let names = try EagleLibraryImport.folderNames(for: [source], plan: plan, existing: [])
    XCTAssertEqual(names, ["LEAF": "收藏 / 摄影"])
    let destinations = try EagleLibraryImport.createFolders(names: names, plan: plan, folders: folders)

    let result = try EagleLibraryImport.importAsset(source, plan: plan, into: model,
      prompts: prompts, folders: folders, destinations: destinations)
    XCTAssertFalse(result.wasDuplicate)
    XCTAssertEqual(result.item.title, "雨后的街道.png")
    XCTAssertEqual(result.item.created, source.created)
    XCTAssertEqual(result.item.sourceURL, source.sourceURL)
    XCTAssertEqual(prompts.imageTags[result.item.id], source.tags)
    XCTAssertEqual(prompts.savedImageDescriptions[result.item.id], source.description)
    XCTAssertEqual(folders.folderID(for: result.item.id), destinations["LEAF"]?.id)
    XCTAssertNotEqual(result.item.autoDescribeImage, true)
    XCTAssertFalse(result.item.needsImageContentTitle)
    XCTAssertEqual(try Data(contentsOf: file), original)

    let restarted = WorkbenchModel(root: model.root)
    XCTAssertEqual(restarted.items.first, result.item)
    XCTAssertEqual(InspirationFolders(model: restarted).folderID(for: result.item.id), destinations["LEAF"]?.id)
    let metadata = PinnedImageDescriptionStore(root: model.root, writeAccess: { false })
    XCTAssertEqual(metadata.tagsByImage[result.item.id], source.tags)
    XCTAssertEqual(metadata.descriptionsByImage[result.item.id], source.description)
    XCTAssertEqual(try EagleLibraryImport.previousImports(in: model), [source.id: [result.item.id]])
  }

  @MainActor func testRepeatedVideoImportReusesPreviousIdentityAndKeepsExistingEdits() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("original.mov")
    try Data("video original bytes".utf8).write(to: file)
    let first = try asset(file: file, name: "海面上的飞鸟", kind: .video)
    let plan = plan(asset: first, root: root)
    let (model, prompts, folders) = environment(root: root)
    let names = try EagleLibraryImport.folderNames(for: [first], plan: plan, existing: [])
    let destinations = try EagleLibraryImport.createFolders(names: names, plan: plan, folders: folders)
    let initial = try EagleLibraryImport.importAsset(first, plan: plan, into: model,
      prompts: prompts, folders: folders, destinations: destinations)
    let previous = try EagleLibraryImport.previousImports(in: model)
    XCTAssertEqual(previous[first.id], [initial.item.id])
    let updated = try asset(file: file, name: "来自新文件包的名称", kind: .video,
      tags: ["新标签"], description: "新文件包的描述", folderIDs: [])

    let duplicate = try EagleLibraryImport.importAsset(updated, plan: plan, into: model,
      prompts: prompts, folders: folders, destinations: [:], previous: previous[first.id] ?? [])
    XCTAssertTrue(duplicate.wasDuplicate)
    XCTAssertEqual(model.items.count, 1)
    XCTAssertEqual(duplicate.item, initial.item)
    XCTAssertEqual(duplicate.item.title, "海面上的飞鸟.mov")
    XCTAssertEqual(duplicate.item.created, first.created)
    XCTAssertNotEqual(duplicate.item.autoDescribeVideo, true)
    XCTAssertEqual(duplicate.item.videoNamePending, false)
    XCTAssertEqual(prompts.imageTags[initial.item.id], first.tags)
    XCTAssertEqual(prompts.savedImageDescriptions[initial.item.id], first.description)
    XCTAssertEqual(folders.folderID(for: initial.item.id), destinations["LEAF"]?.id)
  }

  @MainActor func testChangedVideoBytesWithSameEagleIDProduceANewAsset() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("original.mov")
    try Data("video version A".utf8).write(to: file)
    let first = try asset(file: file, kind: .video, folderIDs: [])
    let plan = plan(asset: first, root: root)
    let (model, prompts, folders) = environment(root: root)
    let initial = try EagleLibraryImport.importAsset(first, plan: plan, into: model,
      prompts: prompts, folders: folders, destinations: [:])
    let previous = try EagleLibraryImport.previousImports(in: model)
    // Equal lengths ensure that the duplicate check must compare bytes, not just size.
    try Data("video version B".utf8).write(to: file)
    let changed = try asset(file: file, kind: .video, folderIDs: [])
    let next = try EagleLibraryImport.importAsset(changed, plan: plan, into: model,
      prompts: prompts, folders: folders, destinations: [:], previous: previous[first.id] ?? [])
    XCTAssertFalse(next.wasDuplicate)
    XCTAssertNotEqual(next.item.id, initial.item.id)
    XCTAssertEqual(model.items.count, 2)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(model.url(for: initial.item))), Data("video version A".utf8))
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(model.url(for: next.item))), Data("video version B".utf8))
  }

  @MainActor func testExistingImageMetadataAndFolderAreKeptWhenBytesAlreadyExist() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("original.png")
    try TestRaster.writePNG(to: file)
    let (model, prompts, folders) = environment(root: root)
    let store = try XCTUnwrap(model.store)
    let created = Date(timeIntervalSince1970: 1_500_000_000)
    let existing = try store.importCopy(from: file, title: "原有名称", imageOrigin: .file,
      preservingMetadata: true, created: created).item
    model.items = store.items
    try prompts.importMetadata(tags: ["原有标签"], description: "原有描述", for: existing.id)
    let existingFolder = try folders.save(name: "原有文件夹", description: "")
    try folders.move([existing.id], into: existingFolder)
    let source = try asset(file: file)
    let plan = plan(asset: source, root: root)
    let names = try EagleLibraryImport.folderNames(for: [source], plan: plan, existing: folders.folders)
    let destinations = try EagleLibraryImport.createFolders(names: names, plan: plan, folders: folders)
    let result = try EagleLibraryImport.importAsset(source, plan: plan, into: model,
      prompts: prompts, folders: folders, destinations: destinations)
    XCTAssertTrue(result.wasDuplicate)
    XCTAssertEqual(result.item, existing)
    XCTAssertEqual(model.items.count, 1)
    XCTAssertEqual(prompts.imageTags[existing.id], ["原有标签"])
    XCTAssertEqual(prompts.savedImageDescriptions[existing.id], "原有描述")
    XCTAssertEqual(folders.folderID(for: existing.id), existingFolder.id)
  }

  @MainActor func testRawReceiptPreservesFieldsBeyondEditorLimitsAndAllFolderMemberships() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("original.png")
    try TestRaster.writePNG(to: file)
    let tags = ["valid", "包含标点！", String(repeating: "longtag", count: 10)]
    let annotation = String(repeating: "完整的原始描述。", count: 300)
    var source = try asset(file: file, tags: tags, description: annotation, folderIDs: ["LEAF", "ROOT"])
    source.originalMetadata = Data("{\"unknownEagleField\":\"preserved\",\"width\":2400}".utf8)
    let plan = plan(asset: source, root: root)
    let (model, prompts, folders) = environment(root: root)
    let result = try EagleLibraryImport.importAsset(source, plan: plan, into: model,
      prompts: prompts, folders: folders, destinations: [:])
    let directory = model.root.appendingPathComponent("EagleImports/\(result.item.id.uuidString)")
    let fileURL = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory,
      includingPropertiesForKeys: nil).first)
    let receipt = try JSONDecoder().decode(EagleImportReceipt.self, from: Data(contentsOf: fileURL))
    XCTAssertEqual(receipt.tags, tags)
    XCTAssertEqual(receipt.annotation, annotation)
    XCTAssertEqual(receipt.name, source.name)
    XCTAssertEqual(receipt.sourceURL, source.sourceURL)
    XCTAssertEqual(receipt.created, source.created)
    XCTAssertEqual(receipt.modified, source.modified)
    XCTAssertEqual(receipt.originalMetadata, source.originalMetadata)
    XCTAssertEqual(receipt.folders, [["收藏", "摄影"], ["收藏"]])
    XCTAssertLessThanOrEqual(prompts.savedImageDescriptions[result.item.id]?.utf8.count ?? 0,
      PinnedImageDescriptionStore.maximumDescriptionBytes)
  }

  @MainActor func testMetadataFailureReportsSavedVideoAndRetryReusesIt() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("original.mov")
    try Data("video original bytes".utf8).write(to: file)
    let source = try asset(file: file, kind: .video, folderIDs: [])
    let plan = plan(asset: source, root: root)
    let (model, prompts, folders) = environment(root: root)
    let refusing = ImagePromptCoordinator(model: model, root: model.root.appendingPathComponent("LocalModels"),
      writeAccess: { false })
    var failure: EagleImportAssetFailure?
    do {
      _ = try EagleLibraryImport.importAsset(source, plan: plan, into: model,
        prompts: refusing, folders: folders, destinations: [:])
      XCTFail("A denied metadata write should report the saved copy.")
    } catch let error as EagleImportAssetFailure {
      failure = error
    }
    let saved = try XCTUnwrap(failure)
    XCTAssertTrue(saved.wasNew)
    XCTAssertEqual(model.items, [saved.savedItem])
    XCTAssertNotNil(model.url(for: saved.savedItem))
    let pending = try EagleLibraryImport.previousImports(in: model)
    XCTAssertEqual(pending[source.id], [saved.savedItem.id])

    let retried = try EagleLibraryImport.importAsset(source, plan: plan, into: model,
      prompts: prompts, folders: folders, destinations: [:], previous: pending[source.id] ?? [])
    XCTAssertTrue(retried.wasDuplicate)
    XCTAssertEqual(retried.item.id, saved.savedItem.id)
    XCTAssertEqual(model.items.count, 1)
    XCTAssertEqual(prompts.imageTags[retried.item.id], source.tags)
    XCTAssertEqual(prompts.savedImageDescriptions[retried.item.id], source.description)
    XCTAssertEqual(try EagleLibraryImport.previousImports(in: model)[source.id], [retried.item.id])
  }
}
