import Combine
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

  @MainActor private func importAsset(_ asset: EagleImportAsset, plan: EagleImportPlan,
    into model: WorkbenchModel, prompts: ImagePromptCoordinator,
    folders: InspirationFolders, folderNames: [String: String],
    previous: [UUID] = []) async throws -> ShelfImportResult {
    let store = try XCTUnwrap(model.store)
    let result = try await EagleLibraryImport.transfer(asset, into: store, previous: previous)
    try EagleLibraryImport.record(result, for: asset, plan: plan, into: model,
      prompts: prompts, folders: folders, folderNames: folderNames)
    return result
  }

  @MainActor func testImageImportMapsNameDatesSourceTagsDescriptionAndNestedFolder() async throws {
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

    let result = try await importAsset(source, plan: plan, into: model,
      prompts: prompts, folders: folders, folderNames: names)
    XCTAssertFalse(result.wasDuplicate)
    XCTAssertEqual(result.item.title, "雨后的街道.png")
    XCTAssertEqual(result.item.created, source.created)
    XCTAssertEqual(result.item.sourceURL, source.sourceURL)
    XCTAssertEqual(prompts.imageTags[result.item.id], source.tags)
    XCTAssertEqual(prompts.savedImageDescriptions[result.item.id], source.description)
    XCTAssertEqual(folders.folders.map(\.name), ["收藏 / 摄影"])
    XCTAssertEqual(folders.folderID(for: result.item.id), folders.folders.first?.id)
    XCTAssertNotEqual(result.item.autoDescribeImage, true)
    XCTAssertFalse(result.item.needsImageContentTitle)
    XCTAssertEqual(try Data(contentsOf: file), original)

    let restarted = WorkbenchModel(root: model.root)
    XCTAssertEqual(restarted.items.first, result.item)
    XCTAssertEqual(InspirationFolders(model: restarted).folderID(for: result.item.id), folders.folders.first?.id)
    let metadata = PinnedImageDescriptionStore(root: model.root, writeAccess: { false })
    XCTAssertEqual(metadata.tagsByImage[result.item.id], source.tags)
    XCTAssertEqual(metadata.descriptionsByImage[result.item.id], source.description)
    XCTAssertEqual(try EagleLibraryImport.previousImports(in: model), [source.id: [result.item.id]])
  }

  @MainActor func testImportingSameNamedFoldersInReverseKeepsBothDestinationsStable() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let a = root.appendingPathComponent("first.png")
    let b = root.appendingPathComponent("second.png")
    try TestRaster.writePNG(to: a, variant: 10)
    try TestRaster.writePNG(to: b, variant: 50)
    let first = try asset(file: a, id: "1", folderIDs: ["A"])
    let second = try asset(file: b, id: "2", folderIDs: ["B"])
    let plan = EagleImportPlan(root: root, assets: [first, second], folders: [
      EagleImportFolder(id: "A", name: "Night", path: ["Night"], description: "首组"),
      EagleImportFolder(id: "B", name: "NIGHT", path: ["NIGHT"], description: "次组"),
    ], skipped: [])
    let (model, prompts, folders) = environment(root: root)
    let both = try EagleLibraryImport.folderNames(for: plan.assets, plan: plan, existing: [])
    let secondOnly = try EagleLibraryImport.folderNames(for: [second], plan: plan, existing: [])
    XCTAssertEqual(secondOnly, ["B": try XCTUnwrap(both["B"])])
    XCTAssertNotEqual(both["B"]?.lowercased(), both["A"]?.lowercased())
    let savedB = try await importAsset(second, plan: plan, into: model,
      prompts: prompts, folders: folders, folderNames: secondOnly)
    XCTAssertEqual(folders.folders.map(\.description), ["次组"])
    let firstOnly = try EagleLibraryImport.folderNames(for: [first], plan: plan, existing: folders.folders)
    let savedA = try await importAsset(first, plan: plan, into: model,
      prompts: prompts, folders: folders, folderNames: firstOnly)
    let reopened = InspirationFolders(model: model)
    XCTAssertEqual(reopened.folders.map(\.description), ["次组", "首组"])
    XCTAssertEqual(reopened.folderID(for: savedB.item.id), reopened.folders.first?.id)
    XCTAssertEqual(reopened.folderID(for: savedA.item.id), reopened.folders.last?.id)
    XCTAssertEqual(try EagleLibraryImport.folderNames(for: plan.assets, plan: plan, existing: reopened.folders), both)
  }

  @MainActor func testRepeatedVideoImportReusesPreviousIdentityAndKeepsExistingEdits() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("original.mov")
    try Data("video original bytes".utf8).write(to: file)
    let first = try asset(file: file, name: "海面上的飞鸟", kind: .video)
    let plan = plan(asset: first, root: root)
    let (model, prompts, folders) = environment(root: root)
    let names = try EagleLibraryImport.folderNames(for: [first], plan: plan, existing: [])
    let initial = try await importAsset(first, plan: plan, into: model,
      prompts: prompts, folders: folders, folderNames: names)
    let previous = try EagleLibraryImport.previousImports(in: model)
    XCTAssertEqual(previous[first.id], [initial.item.id])
    let updated = try asset(file: file, name: "来自新文件包的名称", kind: .video,
      tags: ["新标签"], description: "新文件包的描述", folderIDs: [])

    let duplicate = try await importAsset(updated, plan: plan, into: model,
      prompts: prompts, folders: folders, folderNames: [:], previous: previous[first.id] ?? [])
    XCTAssertTrue(duplicate.wasDuplicate)
    XCTAssertEqual(model.items.count, 1)
    XCTAssertEqual(duplicate.item, initial.item)
    XCTAssertEqual(duplicate.item.title, "海面上的飞鸟.mov")
    XCTAssertEqual(duplicate.item.created, first.created)
    XCTAssertNotEqual(duplicate.item.autoDescribeVideo, true)
    XCTAssertEqual(duplicate.item.videoNamePending, false)
    XCTAssertEqual(prompts.imageTags[initial.item.id], first.tags)
    XCTAssertEqual(prompts.savedImageDescriptions[initial.item.id], first.description)
    XCTAssertEqual(folders.folders.map(\.name), ["收藏 / 摄影"])
    XCTAssertEqual(folders.folderID(for: initial.item.id), folders.folders.first?.id)
  }

  @MainActor func testChangedVideoBytesWithSameEagleIDProduceANewAsset() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("original.mov")
    var bytes = Data(repeating: 27, count: 2 * 1_048_576 + 1)
    let original = bytes
    try bytes.write(to: file)
    let first = try asset(file: file, kind: .video, folderIDs: [])
    let plan = plan(asset: first, root: root)
    let (model, prompts, folders) = environment(root: root)
    let initial = try await importAsset(first, plan: plan, into: model,
      prompts: prompts, folders: folders, folderNames: [:])
    let previous = try EagleLibraryImport.previousImports(in: model)
    // Same prefix and length. Only the final partial read can distinguish these files.
    bytes[bytes.count - 1] = 51
    try bytes.write(to: file)
    let changed = try asset(file: file, kind: .video, folderIDs: [])
    let next = try await importAsset(changed, plan: plan, into: model,
      prompts: prompts, folders: folders, folderNames: [:], previous: previous[first.id] ?? [])
    XCTAssertFalse(next.wasDuplicate)
    XCTAssertNotEqual(next.item.id, initial.item.id)
    XCTAssertEqual(model.items.count, 2)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(model.url(for: initial.item))), original)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(model.url(for: next.item))), bytes)
    let candidates = [initial.item.id, next.item.id]
    let repeatImport = try await importAsset(changed, plan: plan, into: model,
      prompts: prompts, folders: folders, folderNames: [:], previous: candidates)
    XCTAssertTrue(repeatImport.wasDuplicate)
    XCTAssertEqual(repeatImport.item, next.item)
    XCTAssertEqual(model.items.count, 2)
  }

  @MainActor func testExistingImageMetadataAndFolderAreKeptWhenBytesAlreadyExist() async throws {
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
    let result = try await importAsset(source, plan: plan, into: model,
      prompts: prompts, folders: folders, folderNames: names)
    XCTAssertTrue(result.wasDuplicate)
    XCTAssertEqual(result.item, existing)
    XCTAssertEqual(model.items.count, 1)
    XCTAssertEqual(prompts.imageTags[existing.id], ["原有标签"])
    XCTAssertEqual(prompts.savedImageDescriptions[existing.id], "原有描述")
    XCTAssertEqual(folders.folderID(for: existing.id), existingFolder.id)
    XCTAssertEqual(folders.folders, [existingFolder])
  }

  @MainActor func testRepeatImportPublishesOnlyNewInformationAndKeepsManualTags() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("reference.png")
    try TestRaster.writePNG(to: file)
    let source = try asset(file: file, folderIDs: [])
    let plan = plan(asset: source, root: root)
    let (model, prompts, folders) = environment(root: root)
    let store = try XCTUnwrap(model.store)
    let item = try store.importCopy(from: file, imageOrigin: .file, preservingMetadata: true).item
    model.items = store.items
    try prompts.importMetadata(tags: ["手动"], description: nil, for: item.id)
    var tags = 0, descriptions = 0, records = 0
    let observer = prompts.$imageTags.dropFirst().sink { _ in tags += 1 }
    let notes = prompts.$savedImageDescriptions.dropFirst().sink { _ in descriptions += 1 }
    let changes = model.$items.dropFirst().sink { _ in records += 1 }
    defer { observer.cancel(); notes.cancel(); changes.cancel() }
    for _ in 0..<2 {
      let result = try await importAsset(source, plan: plan, into: model,
        prompts: prompts, folders: folders, folderNames: [:])
      XCTAssertTrue(result.wasDuplicate)
      XCTAssertEqual(result.item, item)
    }
    XCTAssertEqual(tags, 0)
    XCTAssertEqual(descriptions, 1)
    XCTAssertEqual(records, 0)
    XCTAssertEqual(prompts.imageTags[item.id], ["手动"])
    XCTAssertEqual(prompts.savedImageDescriptions[item.id], source.description)
    let disk = PinnedImageDescriptionStore(root: model.root, writeAccess: { false })
    XCTAssertEqual(disk.tagsByImage, prompts.imageTags)
    XCTAssertEqual(disk.descriptionsByImage, prompts.savedImageDescriptions)
  }

  func testLongAnnotationStopsBeforeAnEntireMultiScalarCharacterAndKeepsTheOriginal() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("note.png")
    try Data([1]).write(to: file)
    let prefix = String(repeating: "绿", count: 899)
    let original = prefix + "👩🏽‍🎨" + String(repeating: "风景", count: 1_000)
    let source = try asset(file: file, description: original)
    let metadata = EagleEditableMetadata(asset: source)
    XCTAssertTrue(metadata.adjusted)
    XCTAssertEqual(metadata.description, prefix)
    XCTAssertEqual(source.description, original)
    let exact = try asset(file: file, description: prefix + "色")
    XCTAssertEqual(EagleEditableMetadata(asset: exact).description, exact.description)
    XCTAssertFalse(EagleEditableMetadata(asset: exact).adjusted)
  }

  @MainActor func testRawReceiptPreservesFieldsBeyondEditorLimitsAndAllFolderMemberships() async throws {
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
    let result = try await importAsset(source, plan: plan, into: model,
      prompts: prompts, folders: folders, folderNames: [:])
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

  @MainActor func testMetadataFailureReportsSavedVideoAndRetryReusesIt() async throws {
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
      _ = try await importAsset(source, plan: plan, into: model,
        prompts: refusing, folders: folders, folderNames: [:])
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

    let retried = try await importAsset(source, plan: plan, into: model,
      prompts: prompts, folders: folders, folderNames: [:], previous: pending[source.id] ?? [])
    XCTAssertTrue(retried.wasDuplicate)
    XCTAssertEqual(retried.item.id, saved.savedItem.id)
    XCTAssertEqual(model.items.count, 1)
    XCTAssertEqual(prompts.imageTags[retried.item.id], source.tags)
    XCTAssertEqual(prompts.savedImageDescriptions[retried.item.id], source.description)
    XCTAssertEqual(try EagleLibraryImport.previousImports(in: model)[source.id], [retried.item.id])
  }
}
