import Combine
import Foundation
import XCTest

@testable import WorkbenchKit

final class EaglePackageImportTests: XCTestCase {
  private func temporary() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    return root
  }

  private func writeJSON(_ value: Any, to file: URL) throws {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]).write(to: file)
  }

  private func writeAsset(_ value: [String: Any], root: URL, filename: String) throws -> URL {
    let id = try XCTUnwrap(value["id"] as? String)
    let directory = root.appendingPathComponent(id + ".info", isDirectory: true)
    try writeJSON(value, to: directory.appendingPathComponent("metadata.json"))
    let asset = directory.appendingPathComponent(filename)
    try Data("original fixture \(id)".utf8).write(to: asset)
    return asset
  }

  @MainActor func testPreviewDoesNotImportUntilConfirmationAndOnlyAddsSelectedVideo() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("contents")
    let photo = ["id": "PHOTO", "name": "城市夜景", "ext": "png"]
    let movie = ["id": "MOVIE", "name": "城市夜景", "ext": "mov"]
    let photoFile = try writeAsset(photo, root: source, filename: "城市夜景.png")
    try TestRaster.writePNG(to: photoFile)
    let video = source.appendingPathComponent("MOVIE.info/城市夜景.mov")
    try writeJSON(movie, to: video.deletingLastPathComponent().appendingPathComponent("metadata.json"))
    try await TestVideo.write(to: video)
    try writeJSON(["images": [photo, movie]], to: source.appendingPathComponent("pack.json"))
    let package = root.appendingPathComponent("sample.eaglepack")
    try SafePackageArchive.create(from: source, at: package)
    let original = try Data(contentsOf: package)

    let session = WorkbenchSession(root: root.appendingPathComponent("isolated"))
    defer { session.shutdown() }
    let manager = session.libraryManagement
    manager.previewEaglePackage(package)
    for _ in 0..<500 where manager.busy { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertFalse(manager.busy)
    XCTAssertNil(manager.error)
    let plan = try XCTUnwrap(manager.eaglePreview)
    XCTAssertEqual(plan.assets.map(\.previewDetail), ["PNG", "MOV"])
    XCTAssertEqual(plan.selectedBytes(for: manager.eagleSelection), plan.totalBytes)
    XCTAssertEqual(manager.eagleChoice.bytes, plan.totalBytes)
    XCTAssertTrue(session.model.items.isEmpty)
    manager.eagleSelection = []
    manager.confirmEagleImport()
    XCTAssertFalse(manager.busy)
    XCTAssertTrue(session.model.items.isEmpty)
    XCTAssertEqual(plan.selectedBytes(for: manager.eagleSelection), 0)
    XCTAssertEqual(manager.eagleChoice.bytes, 0)
    manager.eagleSelection = ["MOVIE"]
    XCTAssertEqual(plan.selectedBytes(for: manager.eagleSelection), Int64(try Data(contentsOf: video).count))
    XCTAssertEqual(manager.eagleChoice.bytes, plan.selectedBytes(for: manager.eagleSelection))
    manager.confirmEagleImport()
    for _ in 0..<500 where manager.busy { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertFalse(manager.busy)
    XCTAssertNil(manager.error)
    XCTAssertEqual(session.model.items.map(\.title), ["城市夜景.mov"])
    XCTAssertNil(manager.eaglePreview)
    XCTAssertTrue(manager.eagleSelection.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: plan.root.path))
    XCTAssertEqual(try Data(contentsOf: package), original)
  }

  @MainActor private func waitForImport(_ manager: LibraryManagement) async throws {
    for _ in 0..<500 where manager.busy { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertFalse(manager.busy)
    XCTAssertFalse(manager.cancelling)
  }

  @MainActor private func interruptionPackage(in root: URL) throws -> URL {
    let source = root.appendingPathComponent("contents")
    var images: [[String: Any]] = []
    for index in 0..<4 {
      let photo: [String: Any] = ["id": "S\(index)", "name": "素材\(index)", "ext": "png",
        "tags": ["海报"], "folders": ["F"]]
      let file = try writeAsset(photo, root: source, filename: "素材\(index).png")
      try TestRaster.writePNG(to: file, variant: index * 20)
      images.append(photo)
    }
    try writeJSON(["images": images, "folder": ["id": "F", "name": "色彩"]],
      to: source.appendingPathComponent("pack.json"))
    let package = root.appendingPathComponent("selection.eaglepack")
    try SafePackageArchive.create(from: source, at: package)
    return package
  }

  @MainActor func testStoppingImportKeepsCompletedRowsOutOfSelectAllAndResumesOnlyPendingAssets() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let session = WorkbenchSession(root: root.appendingPathComponent("isolated"))
    defer { session.shutdown() }
    let manager = session.libraryManagement
    manager.previewEaglePackage(try interruptionPackage(in: root))
    try await waitForImport(manager)
    let plan = try XCTUnwrap(manager.eaglePreview)
    manager.confirmEagleImport()
    manager.cancel()
    XCTAssertTrue(manager.cancelling)
    try await waitForImport(manager)
    XCTAssertTrue(session.model.items.isEmpty)
    XCTAssertTrue(session.inspirationFolders.folders.isEmpty)
    XCTAssertEqual(manager.eagleSelection.count, 4)

    let stopping = manager.$eagleChoice.sink { selection in
      if selection.ids.count == 2 { manager.cancel() }
    }
    manager.confirmEagleImport()
    try await waitForImport(manager)
    stopping.cancel()
    let initial = Set(session.model.items.map(\.id))
    XCTAssertEqual(initial.count, 2)
    XCTAssertEqual(manager.eagleOutcomes, ["S0": .added, "S1": .added])
    XCTAssertEqual(manager.eagleRemainingCount, 2)
    XCTAssertEqual(manager.eagleSelection, ["S2", "S3"])
    let remainingBytes = plan.selectedBytes(for: manager.eagleSelection)
    XCTAssertEqual(manager.eagleChoice.bytes, remainingBytes)
    manager.selectEagleAsset(plan.assets[0], selected: true)
    XCTAssertEqual(manager.eagleSelection, ["S2", "S3"])
    XCTAssertEqual(manager.eagleChoice.bytes, remainingBytes)
    XCTAssertTrue(manager.notice?.contains("剩余 2 项") == true)
    manager.eagleSelection = []
    manager.selectRemainingEagleAssets()
    XCTAssertEqual(manager.eagleSelection, ["S2", "S3"])
    XCTAssertEqual(manager.eagleChoice.bytes, remainingBytes)
    manager.confirmEagleImport()
    try await waitForImport(manager)
    XCTAssertNil(manager.error)
    XCTAssertTrue(manager.notice?.contains("已添加 4 项") == true)
    XCTAssertNil(manager.eaglePreview)
    XCTAssertTrue(manager.eagleOutcomes.isEmpty)
    XCTAssertEqual(manager.eagleChoice.bytes, 0)
    XCTAssertEqual(session.model.items.count, 4)
    XCTAssertTrue(initial.isSubset(of: Set(session.model.items.map(\.id))))
    XCTAssertFalse(FileManager.default.fileExists(atPath: plan.root.path))
  }

  @MainActor func testRetryOfIncompleteMetadataKeepsTheOriginalAssetAndSessionCount() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let session = WorkbenchSession(root: root.appendingPathComponent("isolated"))
    defer { session.shutdown() }
    var canWriteTags = false
    let prompts = ImagePromptCoordinator(model: session.model,
      root: session.model.root.appendingPathComponent("LocalModels"), writeAccess: { canWriteTags })
    let manager = LibraryManagement(model: session.model, prompts: prompts, folders: session.inspirationFolders,
      requestSwitch: { _ in XCTFail() })
    defer { manager.discardEaglePreview() }
    manager.previewEaglePackage(try interruptionPackage(in: root))
    try await waitForImport(manager)
    manager.eagleSelection = ["S0"]
    manager.confirmEagleImport()
    try await waitForImport(manager)
    let item = try XCTUnwrap(session.model.items.first)
    XCTAssertEqual(manager.eagleOutcomes["S0"]?.title, "待补全")
    XCTAssertEqual(manager.eagleSelection, ["S0"])
    XCTAssertTrue(manager.notice?.contains("1 项信息未补全") == true)
    canWriteTags = true
    manager.confirmEagleImport()
    try await waitForImport(manager)
    XCTAssertNil(manager.error)
    XCTAssertEqual(session.model.items.map(\.id), [item.id])
    XCTAssertEqual(prompts.imageTags[item.id], ["海报"])
    XCTAssertEqual(manager.notice, "已添加 1 项，复用 0 项。")
  }

  func testSelectedBytesTrackIndividualChangesWithoutDoubleCountingOrIntegerOverflow() {
    let root = URL(fileURLWithPath: "/mock")
    let assets: [EagleImportAsset] = (0..<128).map { index in
      EagleImportAsset(id: "item\(index)", fileURL: root, name: "素材", kind: index < 32 ? .video : .image,
        tags: [], description: "", sourceURL: nil, folderIDs: [], created: nil, modified: nil,
        byteCount: Int64(1_000_000_000 + index))
    }
    let plan = EagleImportPlan(root: root, assets: assets, folders: [], skipped: [])
    XCTAssertEqual(plan.imageCount, 96)
    XCTAssertEqual(plan.videoCount, 32)
    var selection = EagleImportSelection(plan) { _ in true }
    XCTAssertEqual(selection.bytes, plan.totalBytes)
    for asset in assets.reversed() {
      selection.set(asset, selected: false)
      selection.set(asset, selected: false)
      XCTAssertEqual(selection.bytes, plan.selectedBytes(for: selection.ids))
    }
    XCTAssertEqual(selection.bytes, 0)
    for asset in assets {
      selection.set(asset, selected: true)
      selection.set(asset, selected: true)
    }
    XCTAssertEqual(selection.bytes, plan.totalBytes)
  }

  func testPreviewBoundsTagTextWithoutChangingImportedMetadata() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let tags = ["静物", "高光\n与阴影", String(repeating: "长", count: 220)] + (0..<15).map { "标签\($0)" }
    let row: [String: Any] = ["id": "PHOTO", "name": "产品", "ext": "png", "tags": tags]
    _ = try writeAsset(row, root: root, filename: "产品.png")
    try writeJSON(["images": [row]], to: root.appendingPathComponent("pack.json"))
    let asset = try XCTUnwrap(EaglePackageImport.inspect(extractedAt: root).assets.first)
    XCTAssertTrue(asset.previewDetail.hasPrefix("PNG · 静物 · 高光 与阴影 · "))
    XCTAssertTrue(asset.previewDetail.hasSuffix("另有 6 个标签"))
    XCTAssertFalse(asset.previewDetail.contains(String(repeating: "长", count: 41)))
    XCTAssertEqual(asset.tags, tags)
  }

  func testEaglePackPreservesImagesVideosAndSourceMetadataWithoutChangingPackage() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let photo: [String: Any] = ["id": "PHOTO1", "name": "雨天街道", "ext": "jpg",
      "tags": ["摄影", "城市", "摄影"], "annotation": "雨后的街道\n暖黄色灯光",
      "url": "https://example.com/reference?id=42", "folders": ["FOLDER1"],
      "btime": 1_700_000_000_000, "mtime": 1_700_000_010_000,
      "modificationTime": 1_700_000_020_000]
    let video: [String: Any] = ["id": "VIDEO1", "name": "海浪", "ext": "mp4",
      "tags": ["海边"], "annotation": "海浪的运动", "folders": ["FOLDER1", "FOLDER2"]]
    let photoURL = try writeAsset(photo, root: root, filename: "雨天街道.jpg")
    _ = try writeAsset(video, root: root, filename: "海浪.mp4")
    let packURL = root.appendingPathComponent("pack.json")
    try writeJSON(["images": [photo, video]], to: packURL)
    let packBefore = try Data(contentsOf: packURL)
    let photoBefore = try Data(contentsOf: photoURL)

    let plan = try EaglePackageImport.inspect(extractedAt: root)
    XCTAssertEqual(plan.imageCount, 1)
    XCTAssertEqual(plan.videoCount, 1)
    XCTAssertEqual(plan.assets.map(\.name), ["雨天街道", "海浪"])
    let imported = try XCTUnwrap(plan.assets.first)
    XCTAssertEqual(imported.fileURL.standardizedFileURL.path, photoURL.standardizedFileURL.path)
    XCTAssertEqual(imported.tags, ["摄影", "城市"])
    XCTAssertEqual(imported.description, "雨后的街道\n暖黄色灯光")
    XCTAssertEqual(imported.sourceURL?.absoluteString, "https://example.com/reference?id=42")
    XCTAssertEqual(imported.created?.timeIntervalSince1970, 1_700_000_000)
    XCTAssertEqual(imported.modified?.timeIntervalSince1970, 1_700_000_010)
    XCTAssertEqual(plan.assets.last?.folderIDs, ["FOLDER1", "FOLDER2"])
    XCTAssertEqual(Set(plan.folders.map(\.id)), ["FOLDER1", "FOLDER2"])
    XCTAssertTrue(plan.skipped.isEmpty)
    XCTAssertEqual(plan.totalBytes, Int64(photoBefore.count + Data("original fixture VIDEO1".utf8).count))
    XCTAssertEqual(try Data(contentsOf: packURL), packBefore)
    XCTAssertEqual(try Data(contentsOf: photoURL), photoBefore)
  }

  func testLibraryArchiveRetainsNestedFolderPathsAndFindsOriginalBesideThumbnail() throws {
    let extracted = try temporary()
    defer { try? FileManager.default.removeItem(at: extracted) }
    let root = extracted.appendingPathComponent("My Eagle.library")
    try writeJSON(["folders": [["id": "PARENT", "name": "设计",
      "children": [["id": "CHILD", "name": "海报", "description": "文字与构图"]]]]],
      to: root.appendingPathComponent("metadata.json"))
    let images = root.appendingPathComponent("images", isDirectory: true)
    let metadata: [String: Any] = ["id": "IMAGE1", "name": "海报/构图", "ext": "png",
      "folders": ["CHILD"], "tags": []]
    let file = try writeAsset(metadata, root: images, filename: "sanitized-name.png")
    try Data("thumbnail".utf8).write(to: file.deletingLastPathComponent().appendingPathComponent("海报_thumbnail.png"))

    let plan = try EaglePackageImport.inspect(extractedAt: extracted)
    XCTAssertEqual(plan.root.standardizedFileURL.path, root.standardizedFileURL.path)
    XCTAssertEqual(plan.assets.first?.fileURL.standardizedFileURL.path, file.standardizedFileURL.path)
    XCTAssertEqual(plan.assets.first?.name, "海报/构图")
    XCTAssertEqual(plan.folders.map(\.path), [["设计"], ["设计", "海报"]])
    XCTAssertEqual(plan.folders.last?.description, "文字与构图")
  }

  func testNativeEaglePackUsesSingularFolderTree() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let entry: [String: Any] = ["id": "IMAGE1", "name": "Picture", "ext": "png", "folders": ["LEAF"]]
    try writeJSON(["images": [entry], "folder": ["id": "PACKROOT", "name": "Illustrations",
      "description": "Original collection", "children": [["id": "LEAF", "name": "png", "children": []]]]],
      to: root.appendingPathComponent("pack.json"))
    _ = try writeAsset(entry, root: root, filename: "Picture.png")
    let plan = try EaglePackageImport.inspect(extractedAt: root)
    XCTAssertEqual(plan.folders.map(\.path), [["Illustrations"], ["Illustrations", "png"]])
    XCTAssertEqual(plan.folders.first?.description, "Original collection")
    XCTAssertEqual(plan.assets.first?.folderIDs, ["LEAF"])
  }

  func testPreviewSeparatelyCountsUnsupportedMissingAndDeletedItems() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let unsupported: [String: Any] = ["id": "PDF", "name": "Document", "ext": "pdf"]
    let missing: [String: Any] = ["id": "MISSING", "name": "Missing", "ext": "jpg"]
    let deleted: [String: Any] = ["id": "DELETED", "name": "Deleted", "ext": "jpg", "isDeleted": true]
    try writeJSON(["images": [unsupported, missing, deleted]], to: root.appendingPathComponent("pack.json"))

    let plan = try EaglePackageImport.inspect(extractedAt: root)
    XCTAssertTrue(plan.assets.isEmpty)
    XCTAssertEqual(plan.unsupportedCount, 1)
    XCTAssertEqual(plan.missingCount, 1)
    XCTAssertEqual(plan.deletedCount, 1)
    XCTAssertEqual(plan.skipped.map(\.id), ["PDF", "MISSING", "DELETED"])
  }

  func testItemMetadataOverridesPackButRetainsFieldsAbsentFromItem() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let packEntry: [String: Any] = ["id": "IMAGE1", "name": "Old name", "ext": "jpg",
      "tags": ["From pack"], "annotation": "Keep this note", "url": "https://example.com/source"]
    try writeJSON(["images": [packEntry]], to: root.appendingPathComponent("pack.json"))
    _ = try writeAsset(["id": "IMAGE1", "name": "New name", "tags": []], root: root, filename: "New name.jpg")

    let asset = try XCTUnwrap(EaglePackageImport.inspect(extractedAt: root).assets.first)
    XCTAssertEqual(asset.name, "New name")
    XCTAssertEqual(asset.tags, [])
    XCTAssertEqual(asset.description, "Keep this note")
    XCTAssertEqual(asset.sourceURL?.absoluteString, "https://example.com/source")
  }

  func testThirdPartyPackAllowsNullListsAndRetainsUnknownOriginalMetadata() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let entry: [String: Any] = ["id": "IMAGE1", "name": "Image", "ext": "jpg",
      "tags": NSNull(), "folders": NSNull(), "url": "custom-scheme://original/source",
      "width": 2400, "height": 1800, "palettes": [["color": [12, 34, 56], "ratio": 0.75]]]
    try writeJSON(["images": [entry]], to: root.appendingPathComponent("pack.json"))
    _ = try writeAsset(entry, root: root, filename: "Image.jpg")
    let imported = try XCTUnwrap(EaglePackageImport.inspect(extractedAt: root).assets.first)
    XCTAssertEqual(imported.tags, [])
    XCTAssertEqual(imported.folderIDs, [])
    XCTAssertNil(imported.sourceURL)
    let original = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(imported.originalMetadata)) as? [String: Any])
    XCTAssertEqual(original["url"] as? String, "custom-scheme://original/source")
    XCTAssertEqual(original["width"] as? Int, 2400)
    XCTAssertEqual(original["height"] as? Int, 1800)
    XCTAssertEqual((original["palettes"] as? [[String: Any]])?.first?["color"] as? [Int], [12, 34, 56])
  }

  func testRejectsTraversalIDsDuplicateIDsAndMismatchedMetadata() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let packURL = root.appendingPathComponent("pack.json")
    try writeJSON(["images": [["id": "../outside", "ext": "png"]]], to: packURL)
    XCTAssertThrowsError(try EaglePackageImport.inspect(extractedAt: root))
    let entry: [String: Any] = ["id": "IMAGE1", "name": "Image", "ext": "png"]
    try writeJSON(["images": [entry, entry]], to: packURL)
    XCTAssertThrowsError(try EaglePackageImport.inspect(extractedAt: root))
    try writeJSON(["images": [entry]], to: packURL)
    try writeJSON(["id": "DIFFERENT", "ext": "png"],
      to: root.appendingPathComponent("IMAGE1.info/metadata.json"))
    XCTAssertThrowsError(try EaglePackageImport.inspect(extractedAt: root))
  }

  func testRejectsSymlinksAndAmbiguousPayloadWithoutReadingExternalFiles() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let entry: [String: Any] = ["id": "IMAGE1", "name": "Original name", "ext": "jpg"]
    try writeJSON(["images": [entry]], to: root.appendingPathComponent("pack.json"))
    let first = try writeAsset(entry, root: root, filename: "first.jpg")
    let second = first.deletingLastPathComponent().appendingPathComponent("second.jpg")
    try Data("second original".utf8).write(to: second)
    XCTAssertThrowsError(try EaglePackageImport.inspect(extractedAt: root))
    try FileManager.default.removeItem(at: second)
    try FileManager.default.createSymbolicLink(at: second, withDestinationURL: first)
    XCTAssertThrowsError(try EaglePackageImport.inspect(extractedAt: root))
    XCTAssertEqual(try Data(contentsOf: first), Data("original fixture IMAGE1".utf8))
  }

  func testOriginalCalledThumbnailIsNotExcludedAndUnsafeSourceIsIgnored() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let entry: [String: Any] = ["id": "IMAGE1", "name": "thumbnail", "ext": "jpg",
      "url": "file:///Users/private/image.jpg"]
    try writeJSON(["images": [entry]], to: root.appendingPathComponent("pack.json"))
    let original = try writeAsset(entry, root: root, filename: "thumbnail.jpg")
    let plan = try EaglePackageImport.inspect(extractedAt: root)
    XCTAssertEqual(plan.assets.first?.fileURL.standardizedFileURL.path, original.standardizedFileURL.path)
    XCTAssertNil(plan.assets.first?.sourceURL)
  }

  func testRejectsMalformedFolderStateRatherThanSilentlyDroppingMembership() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    try writeJSON(["images": [], "folders": [["id": "FOLDER", "name": "One"],
      ["id": "FOLDER", "name": "Two"]]], to: root.appendingPathComponent("pack.json"))
    XCTAssertThrowsError(try EaglePackageImport.inspect(extractedAt: root))
  }

  /// Optional compatibility check against Eagle Community's unmodified, freely published pack:
  /// https://community-en.eagle.cool/resource/japan-digital-agency-free-illustration
  /// Keep the third-party artwork outside the source tree and pass its path when verifying.
  func testNativeCommunityPackageWhenProvided() throws {
    guard let path = ProcessInfo.processInfo.environment["DESIGNER_EAGLE_COMMUNITY_FIXTURE"] else {
      throw XCTSkip("Set DESIGNER_EAGLE_COMMUNITY_FIXTURE to the native JP Digital Agency Eagle pack.")
    }
    let workspace = try temporary()
    defer { try? FileManager.default.removeItem(at: workspace) }
    let root = workspace.appendingPathComponent("extracted", isDirectory: true)
    try SafePackageArchive.extract(URL(fileURLWithPath: path), to: root)
    let plan = try EaglePackageImport.inspect(extractedAt: root)
    XCTAssertEqual(plan.imageCount, 74)
    XCTAssertEqual(plan.videoCount, 0)
    XCTAssertEqual(plan.unsupportedCount, 2)
    XCTAssertEqual(plan.missingCount, 0)
    XCTAssertEqual(plan.deletedCount, 0)
    XCTAssertEqual(plan.tooLargeCount, 0)
    XCTAssertEqual(Set(plan.skipped.map(\.id)), ["LKGOU8LVS0SCD", "LKG83ZS9DEDXN"])
    XCTAssertEqual(plan.folders.count, 3)
    XCTAssertEqual(plan.folders.last?.path,
      ["JP Digital Agency-Design System Illustrations", "illustration", "png"])
    XCTAssertTrue(plan.assets.allSatisfy { $0.folderIDs == ["LKGOU8LR3HWIG"] })
  }
}
