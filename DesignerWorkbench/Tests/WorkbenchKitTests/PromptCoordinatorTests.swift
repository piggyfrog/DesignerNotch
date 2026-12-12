import CryptoKit
import Foundation
import PromptInferenceProtocol
import XCTest

@testable import IslandCore
@testable import WorkbenchKit

@MainActor private final class TestPromptRunner: PromptInferenceRunning {
  enum Mode { case complete, missing, loadFailure, cancelDuringRound }
  let available = true
  let mode: Mode
  var started = false
  var requests: [PromptWorkerRequest] = []
  var beforeResult: (() throws -> Void)?
  init(_ mode: Mode) { self.mode = mode }
  func cancel() {}
  func run(
    _ request: PromptWorkerRequest,
    onEvent: @escaping @MainActor (PromptWorkerEvent) -> Void
  ) async throws {
    started = true
    requests.append(request)
    if mode == .loadFailure { throw PromptRunError.workerFailed }
    onEvent(
      .init(
        kind: .ready,
        machine: .init(
          os: "TEST", chip: "TEST", physicalMemory: 1024,
          processors: 1, loadAverage: [1])))
    onEvent(.init(kind: .loaded, loadMs: 5))
    let generated = """
      名称：暖黄底上的蓝色玻璃圆形
      中文：暖黄色背景上有几枚排列整齐的蓝色圆形，圆角玻璃表面有清晰反光。
      English prompt: Orderly blue circles on a warm yellow background, with glossy rounded glass.
      Tags: 插画、平面几何、圆角玻璃、反光、暖黄
      """
    if mode == .missing { return }
    for image in request.images {
      onEvent(.init(kind: .roundStarted, round: 1, imageID: image.id))
      if mode == .cancelDuringRound { try await Task.sleep(for: .seconds(30)) }
      try beforeResult?()
      onEvent(
        .init(
          kind: .result,
          result: .init(
            imageID: image.id, round: 1, text: generated,
            outputTokens: 50, promptTokens: 10, generationMs: 3, stopReason: "stop", processingMs: 4,
            firstOutputMs: 1, residentBytes: 100, processPeakResidentBytes: 200, mlxPeakBytes: 100,
            loadAverage: [1])))
    }
    onEvent(.init(kind: .finished))
  }
}

final class PromptCoordinatorTests: XCTestCase {
  @MainActor private func setup(
    _ mode: TestPromptRunner.Mode, installedModels: [PromptModelID] = [.qwen352b4bit]
  ) throws -> (
    URL, WorkbenchModel, ImagePromptCoordinator, TestPromptRunner
  ) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let source = root.appendingPathComponent("TEST.png")
    try TestRaster.writePNG(to: source)
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    XCTAssertTrue(model.attempt {
      try XCTUnwrap(model.store).importCopy(from: source)
    })
    let data = Data("TEST fixture, not weights".utf8)
    let file = PromptModelFile(
      name: "model.safetensors", size: Int64(data.count),
      digest: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), kind: .sha256)
    let manifest: (PromptModelID) -> PromptModelManifest = { .init(model: $0, files: [file]) }
    let models = root.appendingPathComponent("models")
    let store = PromptModelStore(root: models, mayWrite: { true }, manifest: manifest)
    for id in installedModels {
      let stage = try store.makeStage(id)
      try data.write(to: stage.appendingPathComponent(file.name))
      try store.install(stage, model: id)
    }
    let runner = TestPromptRunner(mode)
    let coordinator = ImagePromptCoordinator(
      model: model, root: models, writeAccess: { true },
      runner: runner, manifest: manifest)
    return (root, model, coordinator, runner)
  }
  @MainActor private func finish(_ coordinator: ImagePromptCoordinator) async throws {
    let until = ContinuousClock.now.advanced(by: .seconds(5))
    while coordinator.isBusy && ContinuousClock.now < until {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertFalse(coordinator.isBusy)
  }
  @MainActor func testFixedModelGeneratesOneDraftAndSavesOnlyOnRequest() async throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let image = try XCTUnwrap(model.items.first)
    coordinator.present(image)
    coordinator.generateDraft()
    try await finish(coordinator)

    XCTAssertEqual(runner.requests.count, 1)
    XCTAssertEqual(runner.requests.first?.purpose, .imageMetadata)
    XCTAssertEqual(runner.requests.first?.repeats, 1)
    XCTAssertTrue(coordinator.draft.contains("蓝色圆形"))
    XCTAssertTrue(coordinator.draft.contains("blue circles"))
    XCTAssertFalse(coordinator.draft.contains("Tags:"))
    XCTAssertNil(coordinator.savedImageDescriptions[image.id])
    coordinator.draft = "手工补充：暖黄色底上的蓝色圆形。"
    coordinator.saveDraft()

    let reopened = PinnedImageDescriptionStore(root: model.root, writeAccess: { true })
    XCTAssertEqual(reopened.descriptionsByImage[image.id], coordinator.draft)
    XCTAssertEqual(reopened.tagsByImage[image.id], ["插画", "平面几何", "圆角玻璃", "反光", "暖黄"])
  }

  @MainActor func testIncompleteOrFailedGenerationPreservesTheDraft() async throws {
    for mode in [TestPromptRunner.Mode.missing, .loadFailure] {
      let (root, model, coordinator, _) = try setup(mode)
      defer {
        coordinator.shutdown()
        try? FileManager.default.removeItem(at: root)
      }
      let image = try XCTUnwrap(model.items.first)
      coordinator.present(image)
      coordinator.draft = "未保存的手工描述"
      coordinator.generateDraft()
      try await finish(coordinator)
      XCTAssertEqual(coordinator.draft, "未保存的手工描述")
      XCTAssertTrue(coordinator.notice?.contains("未完成") == true)
      XCTAssertNil(coordinator.savedImageDescriptions[image.id])
    }
  }

  @MainActor func testCancellationDuringGenerationDoesNotSaveADescription() async throws {
    let (root, model, coordinator, runner) = try setup(.cancelDuringRound)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let image = try XCTUnwrap(model.items.first)
    coordinator.present(image)
    coordinator.generateDraft()
    let until = ContinuousClock.now.advanced(by: .seconds(5))
    while !runner.started && ContinuousClock.now < until {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertTrue(runner.started)
    coordinator.cancel()
    try await finish(coordinator)
    XCTAssertTrue(coordinator.notice?.contains("已取消") == true)
    XCTAssertNil(coordinator.savedImageDescriptions[image.id])
  }

  @MainActor func testImportQueuesImagesDuringInferenceAndPersistsSearchableDescriptions() async throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let original = try XCTUnwrap(model.items.first)
    let file = root.appendingPathComponent("TEST-first.png")
    let second = root.appendingPathComponent("TEST-second.png")
    try TestRaster.writePNG(to: file, variant: 1)
    try TestRaster.writePNG(to: second, variant: 2)
    runner.beforeResult = {
      runner.beforeResult = nil
      XCTAssertTrue(model.importFile(second, title: "第二张"))
    }
    XCTAssertTrue(model.importFile(file, title: "第一张"))
    let until = ContinuousClock.now.advanced(by: .seconds(5))
    while coordinator.savedImageDescriptions.count < 2 && ContinuousClock.now < until {
      try await Task.sleep(for: .milliseconds(5))
    }
    try await finish(coordinator)

    let imported = model.items.filter { $0.autoDescribeImage == true }
    XCTAssertEqual(imported.count, 2)
    XCTAssertEqual(imported.map(\.title), Array(repeating: "暖黄底上的蓝色玻璃圆形.png", count: 2))
    XCTAssertEqual(Set(runner.requests.flatMap(\.images).map(\.id)), Set(imported.map { $0.id.uuidString }))
    XCTAssertNil(coordinator.savedImageDescriptions[original.id])
    let reopened = PinnedImageDescriptionStore(root: model.root, writeAccess: { true })
    XCTAssertEqual(reopened.descriptionsByImage.count, 2)
    XCTAssertEqual(reopened.tagsByImage.count, 2)
    model.shelfQuery = "找一张暖黄色背景上有蓝色圆形的图片"
    XCTAssertEqual(model.filteredItems(in: .images, imageTags: reopened.tagsByImage,
      imageDescriptions: reopened.descriptionsByImage).map(\.id), imported.map(\.id))
  }

  @MainActor func testOpaqueImageTitleUpdatesPinAndExportWithoutReplacingTheAsset() async throws {
    let (root, model, coordinator, _) = try setup(.complete)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let source = root.appendingPathComponent("37c0c565a6864d679491aad7c69176f4.png")
    try TestRaster.writePNG(to: source, variant: 3)
    let saved = try XCTUnwrap(model.saveImportedFile(source)?.item)
    XCTAssertTrue(saved.title.hasPrefix("图片 "))
    XCTAssertEqual(saved.originalImageTitle, source.lastPathComponent)
    XCTAssertTrue(model.pin(saved))
    model.previewingImage = saved
    let originalURL = try XCTUnwrap(model.url(for: saved))
    let until = ContinuousClock.now.advanced(by: .seconds(5))
    while model.items.first?.imageNamePending == true && ContinuousClock.now < until {
      try await Task.sleep(for: .milliseconds(5))
    }
    try await finish(coordinator)

    let renamed = try XCTUnwrap(model.items.first)
    XCTAssertEqual(renamed.title, "暖黄底上的蓝色玻璃圆形.png")
    XCTAssertEqual(renamed.id, saved.id)
    XCTAssertEqual(renamed.filename, saved.filename)
    XCTAssertEqual(model.url(for: saved), originalURL)
    XCTAssertEqual(model.previewingImage, renamed)
    XCTAssertEqual(model.pinnedImages.first?.title, renamed.title)
    let reopened = try ShelfStore(root: try XCTUnwrap(model.store?.root), createIfMissing: false)
    XCTAssertEqual(reopened.items.first, renamed)
    let destination = root.appendingPathComponent(renamed.title)
    XCTAssertTrue(model.exportOwnedCopy(saved, to: destination, move: false))
    XCTAssertEqual(try Data(contentsOf: source), try Data(contentsOf: destination))
    model.shelfQuery = source.lastPathComponent
    XCTAssertEqual(model.filteredItems(in: .images).map(\.id), [renamed.id])
  }

  @MainActor func testImportRemainsQueuedAcrossReopeningUntilModelIsInstalled() async throws {
    let (root, model, coordinator, runner) = try setup(.complete, installedModels: [])
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let newImage = root.appendingPathComponent("TEST-offline.png")
    try TestRaster.writePNG(to: newImage, variant: 1)
    XCTAssertTrue(model.importFile(newImage, title: "离线导入"))
    let reopened = WorkbenchModel(root: model.root)
    XCTAssertEqual(reopened.items.filter { $0.autoDescribeImage == true }.map(\.title), ["离线导入"])
    try await finish(coordinator)
    XCTAssertTrue(runner.requests.isEmpty)
    XCTAssertTrue(coordinator.savedImageDescriptions.isEmpty)
  }

  @MainActor func testPinnedDescriptionsUseOnePassAndPersistWithoutRenamingImage() async throws {
    let (root, model, coordinator, runner) = try setup(
      .complete, installedModels: [.qwen352b4bit])
    defer {
      withExtendedLifetime(model) {}
      coordinator.dismiss()
      try? FileManager.default.removeItem(at: root)
    }
    let item = try XCTUnwrap(model.items.first)
    XCTAssertTrue(model.pin(item))
    let file = try XCTUnwrap(model.pinnedFile(item.id))
    let before = try Data(contentsOf: file)

    coordinator.describePinnedImages()
    XCTAssertTrue(coordinator.isDescribingPinnedImages)
    coordinator.present(item)
    coordinator.generateDraft() // a foreground draft cannot claim the runner during this job
    try await finish(coordinator)
    XCTAssertFalse(coordinator.isDescribingPinnedImages)
    XCTAssertEqual(runner.requests.count, 1)
    XCTAssertEqual(runner.requests.first?.model, .qwen352b4bit)
    XCTAssertEqual(runner.requests.first?.purpose, .imageMetadata)
    XCTAssertEqual(runner.requests.first?.repeats, 1)
    XCTAssertEqual(runner.requests.first?.images.map(\.id), [item.id.uuidString])
    XCTAssertEqual(coordinator.imageTags[item.id], ["插画", "平面几何", "圆角玻璃", "反光", "暖黄"])
    XCTAssertEqual(
      PinnedImageDescriptionStore(root: model.root, writeAccess: { true }).tagsByImage[item.id],
      ["插画", "平面几何", "圆角玻璃", "反光", "暖黄"])
    XCTAssertEqual(model.items.first?.title, item.title)
    XCTAssertEqual(try Data(contentsOf: file), before)

    coordinator.describePinnedImages()
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertEqual(runner.requests.count, 1, "Adding labels again should preserve existing ones")
  }

  @MainActor func testPinnedLabelsRequireLocalQwen() async throws {
    let (root, model, coordinator, runner) = try setup(.complete, installedModels: [])
    defer {
      withExtendedLifetime(model) {}
      coordinator.dismiss()
      try? FileManager.default.removeItem(at: root)
    }
    XCTAssertTrue(model.pin(try XCTUnwrap(model.items.first)))
    coordinator.describePinnedImages()
    try await finish(coordinator)
    XCTAssertTrue(runner.requests.isEmpty)
    XCTAssertTrue(coordinator.pinnedDescriptionStatus?.contains("安装本地 Qwen") == true)
  }

  @MainActor func testGalleryImageGainsSearchableTagsWithoutPinning() async throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer {
      coordinator.dismiss()
      try? FileManager.default.removeItem(at: root)
    }
    let item = try XCTUnwrap(model.items.first)
    XCTAssertTrue(model.pinnedImages.isEmpty)
    coordinator.describeGalleryImages([item.id, item.id])
    try await finish(coordinator)

    XCTAssertEqual(runner.requests.first?.images.map(\.id), [item.id.uuidString])
    XCTAssertEqual(coordinator.imageTags[item.id], ["插画", "平面几何", "圆角玻璃", "反光", "暖黄"])
    XCTAssertTrue(model.pinnedImages.isEmpty)
    model.shelfQuery = "暖黄 插画"
    XCTAssertEqual(model.filteredItems(in: .images, imageTags: coordinator.imageTags,
      requiredTag: "插画").map(\.id), [item.id])
  }

  @MainActor func testSourceReplacedDuringInferenceDoesNotGetOldTags() async throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer {
      coordinator.dismiss()
      try? FileManager.default.removeItem(at: root)
    }
    let item = try XCTUnwrap(model.items.first)
    let file = try XCTUnwrap(model.url(for: item))
    runner.beforeResult = { try Data("替换的测试内容".utf8).write(to: file, options: .atomic) }
    coordinator.describeGalleryImages([item.id])
    try await finish(coordinator)

    XCTAssertEqual(runner.requests.count, 1)
    XCTAssertNil(coordinator.imageTags[item.id])
    XCTAssertEqual(coordinator.pinnedDescriptionStatus?.contains("0/1"), true)
  }

  @MainActor func testMalformedDescriptionFileRemainsUntouched() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let invalid = Data("unreadable manifest".utf8)
    let file = root.appendingPathComponent("pinned-image-descriptions.json")
    try invalid.write(to: file)
    let store = PinnedImageDescriptionStore(root: root, writeAccess: { true })
    let id = UUID()
    XCTAssertFalse(store.readable)
    XCTAssertThrowsError(try store.merge([id: ["摄影"]], eligibleIDs: [id], existingFiles: [id]))
    XCTAssertEqual(try Data(contentsOf: file), invalid)
  }

}
