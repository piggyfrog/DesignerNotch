import Combine
import CryptoKit
import Foundation
import PromptInferenceProtocol
import XCTest

@testable import IslandCore
@testable import WorkbenchKit

@MainActor private final class TestPromptRunner: PromptInferenceRunning {
  enum Mode { case complete, missing, loadFailure, cancelDuringRound }
  let available = true
  var mode: Mode
  var started = false
  var requests: [PromptWorkerRequest] = []
  var beforeResult: (() throws -> Void)?
  var resultText: String?
  var tagPassText: String?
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
            imageID: image.id, round: 1,
            text: request.purpose == .pinnedDescription ? (tagPassText ?? "无") : (resultText ?? generated),
            outputTokens: 50, promptTokens: 10, generationMs: 3, stopReason: "stop", processingMs: 4,
            firstOutputMs: 1, residentBytes: 100, processPeakResidentBytes: 200, mlxPeakBytes: 100,
            loadAverage: [1])))
    }
    onEvent(.init(kind: .finished))
  }
}

final class PromptCoordinatorTests: XCTestCase {
  private static let modelFixtureBytes = Data("TEST fixture, not weights".utf8)

  private static func modelFixtureManifest(_ id: PromptModelID) -> PromptModelManifest {
    let bytes = modelFixtureBytes
    let file = PromptModelFile(
      name: "model.safetensors", size: Int64(bytes.count),
      digest: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(), kind: .sha256)
    return .init(model: id, files: [file])
  }

  @MainActor private func setup(
    _ mode: TestPromptRunner.Mode, installedModels: [PromptModelID] = [.qwen352b4bit],
    downloadArtifact: @escaping ImagePromptCoordinator.ModelArtifactDownload = { _, _, _, _ in
      throw URLError(.notConnectedToInternet)
    },
    pipeline: OnlineImagePipeline? = nil,
    prepareLibrary: ((WorkbenchModel) throws -> Void)? = nil
  ) throws -> (
    URL, WorkbenchModel, ImagePromptCoordinator, TestPromptRunner
  ) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let source = root.appendingPathComponent("TEST.png")
    try TestRaster.writePNG(to: source)
    let model = WorkbenchModel(root: root.appendingPathComponent("state"), onlinePipeline: pipeline)
    XCTAssertTrue(model.attempt {
      try XCTUnwrap(model.store).importCopy(from: source)
    })
    try prepareLibrary?(model)
    let models = root.appendingPathComponent("models")
    let store = PromptModelStore(root: models, mayWrite: { true }, manifest: Self.modelFixtureManifest)
    for id in installedModels {
      let stage = try store.makeStage(id)
      let file = try XCTUnwrap(Self.modelFixtureManifest(id).files.first)
      try Self.modelFixtureBytes.write(to: stage.appendingPathComponent(file.name))
      try store.install(stage, model: id)
    }
    let runner = TestPromptRunner(mode)
    let coordinator = ImagePromptCoordinator(
      model: model, root: models, writeAccess: { true },
      runner: runner, manifest: Self.modelFixtureManifest, downloadArtifact: downloadArtifact)
    return (root, model, coordinator, runner)
  }
  @MainActor private func finish(_ coordinator: ImagePromptCoordinator) async throws {
    let until = ContinuousClock.now.advanced(by: .seconds(5))
    while coordinator.isBusy && ContinuousClock.now < until {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertFalse(coordinator.isBusy)
  }
  @MainActor private func finishCheck(_ coordinator: ImagePromptCoordinator) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while coordinator.modelCheck == .checking && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertNotEqual(coordinator.modelCheck, .checking)
  }

  private func installedSample(in root: URL) throws -> (library: URL, files: URL) {
    let library = root.appendingPathComponent("已有资料库", isDirectory: true)
    let models = library.appendingPathComponent("LocalModels", isDirectory: true)
    let store = PromptModelStore(root: models, mayWrite: { true }, manifest: Self.modelFixtureManifest)
    let stage = try store.makeStage(.qwen352b4bit)
    try Self.modelFixtureBytes.write(to: stage.appendingPathComponent("model.safetensors"))
    try store.install(stage, model: .qwen352b4bit)
    return (library, store.directory(.qwen352b4bit))
  }

  @MainActor func testModelCanBeInstalledFromAUserChosenLibraryWithoutTouchingTheSource() async throws {
    let (root, model, coordinator, runner) = try setup(.complete, installedModels: [], downloadArtifact: { _, _, _, _ in
      XCTFail("Must not fall back to a download")
    })
    defer { withExtendedLifetime(model) {}; coordinator.shutdown(); try? FileManager.default.removeItem(at: root) }
    let sample = try installedSample(in: root)
    let unrelated = sample.files.appendingPathComponent("note.txt")
    let personal = Data("个人说明".utf8)
    try personal.write(to: unrelated)
    let original = sample.files.appendingPathComponent("model.safetensors")
    let weights = coordinator.modelDirectory.appendingPathComponent("model.safetensors")
    XCTAssertNil(coordinator.selectModelFolder {
      XCTAssertTrue(model.presentingDialog)
      XCTAssertNil(coordinator.selectModelFolder { XCTFail(); return nil })
      return nil
    })
    XCTAssertFalse(model.presentingDialog)
    let chosen = try XCTUnwrap(coordinator.selectModelFolder { sample.library })
    let preview = try await coordinator.inspectModelFolder(chosen)
    for folder in [sample.files, sample.files.deletingLastPathComponent(), sample.library.appendingPathComponent("LocalModels")] {
      let other = try await coordinator.inspectModelFolder(folder)
      XCTAssertEqual(other.directory.path, sample.files.path)
    }
    XCTAssertEqual(preview.directory.path, sample.files.path)
    XCTAssertFalse(FileManager.default.fileExists(atPath: weights.path))
    XCTAssertFalse(coordinator.isBusy)
    coordinator.installLocalModel(preview)
    XCTAssertTrue(coordinator.localInstallation)
    XCTAssertEqual(coordinator.modelInstallation, .copying)
    coordinator.download()
    try await finish(coordinator)
    XCTAssertEqual(coordinator.modelInstallation, .completed)
    XCTAssertTrue(coordinator.installed)
    XCTAssertEqual(coordinator.modelTransfer.percent, 100)
    XCTAssertTrue(runner.requests.isEmpty)
    XCTAssertEqual(try Data(contentsOf: weights), Self.modelFixtureBytes)
    XCTAssertEqual(try Data(contentsOf: original), Self.modelFixtureBytes)
    XCTAssertFalse(FileManager.default.fileExists(atPath: coordinator.modelDirectory.appendingPathComponent("note.txt").path))
    let installed = try FileManager.default.attributesOfItem(atPath: weights.path)
    let source = try FileManager.default.attributesOfItem(atPath: original.path)
    XCTAssertNotEqual(installed[.systemFileNumber] as? NSNumber, source[.systemFileNumber] as? NSNumber)
    XCTAssertTrue(coordinator.removeModel())
    XCTAssertEqual(try Data(contentsOf: original), Self.modelFixtureBytes)
    XCTAssertEqual(try Data(contentsOf: unrelated), personal)
  }

  @MainActor func testShowModelFolderOnlyReturnsTheCurrentInstalledRevision() throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer { withExtendedLifetime(model) {}; coordinator.shutdown(); try? FileManager.default.removeItem(at: root) }
    let directory = try XCTUnwrap(coordinator.installedModelDirectory())
    XCTAssertEqual(directory, coordinator.modelDirectory)
    XCTAssertEqual(directory.lastPathComponent, ImagePromptCoordinator.modelID.revision)
    try FileManager.default.removeItem(at: directory.appendingPathComponent("model.safetensors"))
    XCTAssertNil(coordinator.installedModelDirectory())
    XCTAssertEqual(coordinator.modelCheck, .incomplete)
    XCTAssertFalse(coordinator.installed)
    XCTAssertTrue(runner.requests.isEmpty)
  }

  @MainActor func testInvalidLocalModelNeverInstallsOrFallsBackToNetworking() async throws {
    let (root, model, coordinator, runner) = try setup(.complete, installedModels: [], downloadArtifact: { _, _, _, _ in
      XCTFail("A local import must never download")
    })
    defer { withExtendedLifetime(model) {}; coordinator.shutdown(); try? FileManager.default.removeItem(at: root) }
    let sample = try installedSample(in: root)
    let original = sample.files.appendingPathComponent("model.safetensors")
    let originalParent = coordinator.modelDirectory.deletingLastPathComponent().deletingLastPathComponent()
    let source = try await coordinator.inspectModelFolder(sample.files)
    coordinator.installLocalModel(source)
    coordinator.cancel()
    try await finish(coordinator)
    XCTAssertFalse(coordinator.installed)
    XCTAssertEqual(coordinator.modelInstallation, .cancelled)
    XCTAssertEqual(try Data(contentsOf: original), Self.modelFixtureBytes)
    var damaged = Self.modelFixtureBytes
    damaged[5] = 1
    try damaged.write(to: original, options: .atomic)
    coordinator.installLocalModel(source)
    try await finish(coordinator)
    XCTAssertEqual(coordinator.modelInstallation, .failed(LocalModelSource.Failure.changed.localizedDescription))
    let wrong = try await coordinator.inspectModelFolder(sample.library)
    coordinator.installLocalModel(wrong)
    try await finish(coordinator)
    guard case .failed(let error) = coordinator.modelInstallation else { return XCTFail("Invalid model accepted") }
    XCTAssertTrue(error.contains("未通过校验"))
    XCTAssertFalse(coordinator.installed)
    XCTAssertTrue(coordinator.canInstallModel)
    XCTAssertEqual(try Data(contentsOf: original), damaged)
    XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: originalParent.path)
      .contains(where: { $0.hasPrefix("download-") }))
    try Self.modelFixtureBytes.write(to: original)
    let correct = try await coordinator.inspectModelFolder(sample.library)
    coordinator.installLocalModel(correct)
    try await finish(coordinator)
    XCTAssertTrue(coordinator.installed)
    XCTAssertTrue(runner.requests.isEmpty)
  }

  @MainActor func testCheckingAndRemovingAModelPreservesLibraryFilesAndSavedMetadata() async throws {
    let (root, model, coordinator, runner) = try setup(.complete, downloadArtifact: { _, _, _, _ in
      XCTFail("A local model check must never download anything")
    })
    defer { coordinator.shutdown(); try? FileManager.default.removeItem(at: root) }
    let item = try XCTUnwrap(model.items.first)
    let image = try XCTUnwrap(model.url(for: item))
    let original = try Data(contentsOf: image)
    try coordinator.saveEditedTags(["设计稿", "创意"], for: item.id, expected: nil)
    coordinator.present(item)
    coordinator.draft = "清晨的暖色光影"
    coordinator.saveDraft()
    let metadata = PinnedImageDescriptionStore(root: model.root, writeAccess: { false })
    let tags = metadata.tagsByImage
    let descriptions = metadata.descriptionsByImage
    XCTAssertEqual(descriptions[item.id], "清晨的暖色光影")
    XCTAssertEqual(tags[item.id], ["设计稿", "创意"])
    let index = model.root.appendingPathComponent("Shelf/shelf.json")
    let before = try Data(contentsOf: index)
    let directory = coordinator.modelDirectory
    let weights = directory.appendingPathComponent("model.safetensors")
    coordinator.checkModel()
    coordinator.checkModel()
    XCTAssertFalse(coordinator.canCheckModel)
    XCTAssertFalse(coordinator.canRemoveModel)
    XCTAssertFalse(coordinator.removeModel())
    coordinator.cancelModelCheck()
    try await finishCheck(coordinator)
    XCTAssertEqual(coordinator.modelCheck, .cancelled)
    XCTAssertEqual(try Data(contentsOf: weights), Self.modelFixtureBytes)
    coordinator.checkModel()
    try await finishCheck(coordinator)
    XCTAssertEqual(coordinator.modelCheck, .verified)
    XCTAssertTrue(coordinator.canRemoveModel)
    XCTAssertTrue(coordinator.removeModel())
    XCTAssertFalse(coordinator.installed)
    XCTAssertTrue(coordinator.canInstallModel)
    XCTAssertFalse(FileManager.default.fileExists(atPath: weights.path))
    XCTAssertTrue(runner.requests.isEmpty)
    XCTAssertEqual(try Data(contentsOf: image), original)
    XCTAssertEqual(try Data(contentsOf: index), before)
    XCTAssertEqual(model.items, [item])
    let reopened = PinnedImageDescriptionStore(root: model.root, writeAccess: { false })
    XCTAssertEqual(reopened.descriptionsByImage, descriptions)
    XCTAssertEqual(reopened.tagsByImage, tags)
  }

  @MainActor func testCheckAndInferenceDetectSameLengthDamageAndRejectUnrelatedContents() async throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer { coordinator.shutdown(); try? FileManager.default.removeItem(at: root) }
    let item = try XCTUnwrap(model.items.first)
    let directory = coordinator.modelDirectory
    let file = directory.appendingPathComponent("model.safetensors")
    let personal = directory.appendingPathComponent("手写说明.txt")
    let note = Data("保留".utf8)
    try note.write(to: personal)
    var damaged = Self.modelFixtureBytes
    damaged[4] = 0
    try damaged.write(to: file)
    coordinator.refreshLocalModel()
    XCTAssertTrue(coordinator.installed)
    coordinator.checkModel()
    try await finishCheck(coordinator)
    XCTAssertEqual(coordinator.modelCheck, .corrupt)
    XCTAssertTrue(coordinator.canRemoveModel)
    coordinator.present(item)
    coordinator.draft = "手写说明"
    coordinator.generateDraft()
    try await finish(coordinator)
    XCTAssertTrue(try XCTUnwrap(coordinator.notice).contains("本地模型"))
    XCTAssertEqual(coordinator.draft, "手写说明")
    XCTAssertTrue(runner.requests.isEmpty)
    XCTAssertFalse(coordinator.removeModel())
    XCTAssertEqual(try Data(contentsOf: personal), note)
    XCTAssertEqual(try Data(contentsOf: file), damaged)
    try Self.modelFixtureBytes.write(to: file)
    coordinator.checkModel()
    try await finishCheck(coordinator)
    XCTAssertEqual(coordinator.modelCheck, .verified)
    coordinator.refreshLocalModel()
    XCTAssertEqual(coordinator.modelCheck, .idle)
  }

  @MainActor func testIncompleteModelOnlyDownloadsAfterExplicitReinstall() async throws {
    var downloads = 0
    let (root, model, coordinator, runner) = try setup(.complete, downloadArtifact: { _, url, size, progress in
      downloads += 1
      try Self.modelFixtureBytes.write(to: url)
      progress(.bytes(size))
    })
    defer { withExtendedLifetime(model) {}; coordinator.shutdown(); try? FileManager.default.removeItem(at: root) }
    let weights = coordinator.modelDirectory.appendingPathComponent("model.safetensors")
    try Data([1]).write(to: weights)
    coordinator.checkModel()
    try await finishCheck(coordinator)
    XCTAssertEqual(coordinator.modelCheck, .incomplete)
    XCTAssertFalse(coordinator.installed)
    XCTAssertFalse(coordinator.canRemoveModel)
    XCTAssertTrue(coordinator.canInstallModel)
    XCTAssertEqual(downloads, 0)
    XCTAssertEqual(try Data(contentsOf: weights), Data([1]))
    coordinator.download()
    XCTAssertFalse(coordinator.canCheckModel)
    try await finish(coordinator)
    XCTAssertEqual(downloads, 1)
    XCTAssertEqual(coordinator.modelInstallation, .completed)
    XCTAssertTrue(coordinator.installed)
    XCTAssertTrue(runner.requests.isEmpty)
    XCTAssertEqual(try Data(contentsOf: weights), Self.modelFixtureBytes)
    try Data([2]).write(to: weights)
    coordinator.refreshLocalModel()
    XCTAssertEqual(coordinator.modelInstallation, .idle)
    XCTAssertEqual(coordinator.modelCheck, .incomplete)
    XCTAssertTrue(coordinator.canInstallModel)
    XCTAssertEqual(downloads, 1)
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

  @MainActor func testOnlineStorageOnlyFollowsSuccessfulMetadataAndTitleCommit() async throws {
    let dir = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("test.png")
    try TestRaster.writePNG(to: file, width: 1600, height: 1000)
    let bytes = try Data(contentsOf: file)
    let pipeline = OnlineImagePipeline(root: dir) { _, _ in bytes }
    for mode in [TestPromptRunner.Mode.complete, .missing, .loadFailure] {
      let (root, model, coordinator, runner) = try setup(mode, pipeline: pipeline)
      defer {
        coordinator.shutdown()
        model.stopOnlineJobs()
        try? FileManager.default.removeItem(at: root)
      }
      try model.setStorageMode(.online)
      let result = try XCTUnwrap(model.saveImportedFile(file, origin: .web,
        originalImageURL: URL(string: "https://cdn.example.org/test.png")))
      let id = result.item.id
      let until = ContinuousClock.now.advanced(by: .seconds(5))
      while !runner.started && ContinuousClock.now < until { try await Task.sleep(for: .milliseconds(10)) }
      XCTAssertTrue(runner.started)
      try await finish(coordinator)
      await model.onlineQueue?.value
      let item = try XCTUnwrap(model.store?.item(withID: id))
      if mode == .complete {
        XCTAssertNotNil(item.onlineImage)
        XCTAssertNil(coordinator.labellingReceipt)
        XCTAssertEqual(item.title, "暖黄底上的蓝色玻璃圆形.png")
        let reopened = WorkbenchModel(root: model.root)
        let metadata = PinnedImageDescriptionStore(root: model.root, writeAccess: { false })
        reopened.shelfQuery = "找一张暖黄色背景上有蓝色圆形的图片"
        XCTAssertEqual(reopened.filteredItems(in: .images, imageTags: metadata.tagsByImage,
          imageDescriptions: metadata.descriptionsByImage).map(\.id), [id])
      } else {
        XCTAssertNil(item.onlineImage)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(model.url(for: item))), bytes)
        XCTAssertTrue(coordinator.canRetryImports)
        runner.mode = .complete
        coordinator.retryImports()
        try await finish(coordinator)
        await model.onlineQueue?.value
        let recovered = try XCTUnwrap(model.store?.item(withID: id))
        XCTAssertNotNil(recovered.onlineImage)
        XCTAssertEqual(coordinator.labellingReceipt?.count, 1)
        XCTAssertEqual(recovered.title, "暖黄底上的蓝色玻璃圆形.png")
        XCTAssertNotNil(coordinator.savedImageDescriptions[id])
        XCTAssertEqual(runner.requests.count, 2)
        XCTAssertFalse(coordinator.hasUnfinishedImports)
      }
    }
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

  @MainActor func testVideoImportPersistsContentNameAndSearchableMetadataWithoutReplacingManualTags() async throws {
    let editedTags = ["手工标签", "片段", "参考", "创意", "存档", "收藏", "草稿"]
    for manualTags in [nil, editedTags] as [[String]?] {
      let (root, model, coordinator, runner) = try setup(.complete)
      defer {
        coordinator.shutdown()
        try? FileManager.default.removeItem(at: root)
      }
      let video = root.appendingPathComponent("视频原名.mov")
      try await TestVideo.write(to: video)
      runner.resultText = """
        名称：灰阶明暗过渡.mp4
        中文：一段前半灰暗、后半逐渐明亮的测试视频。
        English prompt: A test video with a dark first half and a bright second half.
        Tags: 灰阶、由暗到亮
        """
      let imported = try XCTUnwrap(model.saveImportedFile(video)?.item)
      let id = imported.id
      XCTAssertEqual(imported.title, video.lastPathComponent)
      XCTAssertEqual(imported.videoNamePending, true)
      if let manualTags {
        runner.beforeResult = { [weak coordinator] in
          try XCTUnwrap(coordinator).saveEditedTags(manualTags, for: id, expected: nil)
        }
      }

      let until = ContinuousClock.now.advanced(by: .seconds(5))
      while coordinator.savedImageDescriptions[id] == nil && ContinuousClock.now < until {
        try await Task.sleep(for: .milliseconds(5))
      }
      try await finish(coordinator)

      let request = try XCTUnwrap(runner.requests.first)
      let input = try XCTUnwrap(request.images.first)
      XCTAssertEqual(runner.requests.count, 1)
      XCTAssertEqual(request.purpose, .imageMetadata)
      XCTAssertEqual(request.images.map(\.id), [id.uuidString])
      XCTAssertEqual(input.additionalVideoFramePaths?.count, 3)
      XCTAssertTrue(request.instruction(for: input).contains("视频"))
      XCTAssertTrue(request.instruction(for: input).contains("名称："))
      let renamed = try XCTUnwrap(model.items.first { $0.id == id })
      XCTAssertEqual(renamed.title, "灰阶明暗过渡.mov")
      XCTAssertEqual(renamed.originalVideoTitle, video.lastPathComponent)
      XCTAssertEqual(renamed.videoNamePending, false)
      XCTAssertEqual(renamed.filename, imported.filename)
      let beforeDrop = model.items
      let renamedFile = root.appendingPathComponent("重新拖入.mov")
      try FileManager.default.copyItem(at: video, to: renamedFile)
      let folders = InspirationFolders(model: model)
      let folder = try folders.save(name: "镜头", description: "")
      try folders.move([id], into: folder)
      model.selectedFiles.enqueue([renamedFile, video], model: model, revealShelf: false, source: .drop(pinImages: true))
      let deadline = ContinuousClock.now.advanced(by: .seconds(5))
      while model.selectedFiles.importing && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
      }
      try await finish(coordinator)
      let receipt = try XCTUnwrap(model.selectedFiles.receipt)
      XCTAssertEqual(receipt.added, 0)
      XCTAssertEqual(receipt.duplicates, 2)
      XCTAssertEqual(receipt.existing.map(\.id), [id])
      XCTAssertEqual(receipt.existing.first?.names, ["重新拖入.mov", "视频原名.mov"])
      XCTAssertEqual(model.items, beforeDrop)
      XCTAssertEqual(folders.folderID(for: id), folder.id)
      XCTAssertEqual(runner.requests.count, 1)
      XCTAssertTrue(model.pinnedImages.isEmpty)
      let reopenedShelf = try ShelfStore(root: try XCTUnwrap(model.store?.root), createIfMissing: false)
      XCTAssertEqual(reopenedShelf.items.first { $0.id == id }, renamed)

      let reopened = PinnedImageDescriptionStore(root: model.root, writeAccess: { true })
      XCTAssertEqual(reopened.tagsByImage[id], manualTags ?? ["灰阶", "由暗到亮"])
      XCTAssertTrue(reopened.descriptionsByImage[id]?.contains("后半逐渐明亮") == true)
      XCTAssertEqual(reopened.titlesByImage[id], "灰阶明暗过渡")
      for query in [renamed.title, video.lastPathComponent, "后半逐渐明亮"] {
        model.shelfQuery = query
        XCTAssertEqual(model.filteredItems(in: .videos, imageTags: reopened.tagsByImage,
          imageDescriptions: reopened.descriptionsByImage).map(\.id), [id])
      }
    }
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
    let newVideo = root.appendingPathComponent("离线视频.mov")
    try await TestVideo.write(to: newVideo)
    let video = try XCTUnwrap(model.saveImportedFile(newVideo)?.item)
    let reopened = WorkbenchModel(root: model.root)
    XCTAssertEqual(reopened.items.filter { $0.autoDescribeImage == true }.map(\.title), ["离线导入"])
    let reopenedVideo = try XCTUnwrap(reopened.items.first { $0.id == video.id })
    XCTAssertEqual(reopenedVideo.title, newVideo.lastPathComponent)
    XCTAssertEqual(reopenedVideo.videoNamePending, true)
    try await finish(coordinator)
    XCTAssertTrue(runner.requests.isEmpty)
    XCTAssertTrue(coordinator.savedImageDescriptions.isEmpty)
  }

  func testTitleIndexFollowsLegacyNamesTypeChangesAndExplicitPendingFlags() throws {
    var index = ImagePromptCoordinator.TitleIndex()
    let a = ShelfItem(title: "IMG_0012.png", filename: "first.png")
    let b = ShelfItem(title: a.title, filename: "other.png")
    let renamed = ShelfItem(id: a.id, title: "花瓣", filename: a.filename)
    let sameNameMovie = ShelfItem(id: b.id, title: b.title, filename: "other.mov")
    let note = ShelfItem(title: a.title, text: "笔记")
    index.update([a, b, note])
    XCTAssertEqual(index.items, [a, b])
    index.update([note, renamed, b])
    XCTAssertEqual(index.ids, [b.id])
    index.update([renamed, sameNameMovie])
    XCTAssertTrue(index.items.isEmpty)
    func flags(_ item: ShelfItem, _ flag: String, _ value: Bool) throws -> ShelfItem {
      var record = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
      record[flag] = value
      return try JSONDecoder().decode(ShelfItem.self, from: JSONSerialization.data(withJSONObject: record))
    }
    let movie = try flags(sameNameMovie, "videoNamePending", true)
    let pending = try flags(renamed, "imageNamePending", true)
    index.update([pending, movie])
    XCTAssertEqual(index.items, [pending, movie])
    index.update([try flags(a, "imageNamePending", false), movie])
    XCTAssertEqual(index.ids, [movie.id])
    index.update([])
    XCTAssertTrue(index.items.isEmpty)
    XCTAssertTrue(index.ids.isEmpty)
  }

  @MainActor private func pendingImage(_ index: Int, in model: WorkbenchModel, root: URL) throws -> UUID {
    let file = root.appendingPathComponent("图稿 \(index).png")
    try TestRaster.writePNG(to: file, width: 105 + index, height: 86)
    return try XCTUnwrap(model.saveImportedFile(file)?.item.id)
  }

  @MainActor func testTypingANameDuringAutomaticImageLabellingKeepsItInSearchPinsAndPreview() async throws {
    let (root, model, c, runner) = try setup(.complete)
    defer { runner.beforeResult = nil; c.shutdown(); try? FileManager.default.removeItem(at: root) }
    let id = try pendingImage(8, in: model, root: root)
    let item = try XCTUnwrap(model.store?.item(withID: id))
    if !model.isPinned(id) { XCTAssertTrue(model.pin(item)) }
    model.previewPinnedImage(id)
    XCTAssertEqual(model.previewingImage, item)
    runner.beforeResult = { try model.renameMedia(item, to: "夏日手册.第 2 稿") }
    c.dismiss()
    try await finish(c)
    let saved = try XCTUnwrap(model.store?.item(withID: id))
    XCTAssertEqual(saved.title, "夏日手册.第 2 稿.png")
    XCTAssertEqual(model.previewingImage, saved)
    XCTAssertEqual(model.pinnedImages.first(where: { $0.id == id })?.title, saved.title)
    XCTAssertEqual(c.imageTags[id]?.first, "插画")
    XCTAssertNotNil(c.savedImageDescriptions[id])
    XCTAssertTrue(ShelfGalleryCategory.images.matches(saved, query: "图稿 8"))
    XCTAssertTrue(ShelfGalleryCategory.images.matches(saved, query: "夏日手册"))
    XCTAssertEqual(ShelfGalleryQuery("图稿 8").matchingOriginalName(saved, tags: [], description: nil), item.title)
    XCTAssertEqual(runner.requests.count, 1)
    XCTAssertNil(model.error)
  }

  @MainActor func testAutomaticVideoLabellingSavesMetadataButRespectsAnEditedTitle() async throws {
    let (root, model, c, runner) = try setup(.complete)
    defer { runner.beforeResult = nil; c.shutdown(); try? FileManager.default.removeItem(at: root) }
    let clip = root.appendingPathComponent("后台花絮.mov")
    try await TestVideo.write(to: clip)
    let item = try XCTUnwrap(model.saveImportedFile(clip)?.item)
    runner.beforeResult = { try model.renameMedia(item, to: "彩排 06") }
    c.dismiss()
    try await finish(c)
    let saved = try XCTUnwrap(model.store?.item(withID: item.id))
    XCTAssertEqual(saved.title, "彩排 06.mov")
    XCTAssertEqual(saved.originalVideoTitle, "后台花絮.mov")
    XCTAssertTrue(ShelfGalleryCategory.videos.matches(saved, query: "后台花絮"))
    XCTAssertNotNil(c.imageTags[item.id])
    XCTAssertNotNil(c.savedImageDescriptions[item.id])
    XCTAssertEqual(runner.requests.count, 1)
    XCTAssertNil(model.error)
  }

  @MainActor func testManualNameAndTagsSurviveUndoingExplicitRegeneration() async throws {
    let (root, model, c, runner) = try setup(.complete)
    defer { c.shutdown(); try? FileManager.default.removeItem(at: root) }
    XCTAssertEqual(try c.setAutomaticLabelling(false), .saved)
    let id = try pendingImage(9, in: model, root: root)
    try c.saveEditedTags(["客户自选"], for: id, expected: nil)
    let manual = try model.renameMedia(XCTUnwrap(model.store?.item(withID: id)), to: "保留 9")
    c.dismiss()
    XCTAssertTrue(runner.requests.isEmpty)
    XCTAssertEqual(c.imageTags[id], ["客户自选"])
    c.regenerateGalleryAsset(id)
    try await finish(c)
    let change = try XCTUnwrap(c.lastRegeneration)
    XCTAssertNotEqual(change.item.title, manual.title)
    XCTAssertTrue(c.undoRegeneration(change))
    XCTAssertEqual(model.store?.item(withID: id), manual)
    XCTAssertEqual(c.imageTags[id], ["客户自选"])
    XCTAssertNil(c.savedImageDescriptions[id])
    XCTAssertEqual(runner.requests.count, 1)
  }

  @MainActor func testManualModeBelongsToOneLibraryAndDoesNotNagAgainOnReopen() throws {
    let (root, model, coordinator, runner) = try setup(.complete, installedModels: [])
    defer { coordinator.shutdown(); try? FileManager.default.removeItem(at: root) }
    let file = model.root.appendingPathComponent(AutomaticLabelling.filename)
    let id = try pendingImage(1, in: model, root: root)
    coordinator.dismiss()
    XCTAssertTrue(coordinator.automaticallyLabels)
    XCTAssertTrue(coordinator.showsModelInstallation)
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    XCTAssertEqual(try coordinator.setAutomaticLabelling(false), .saved)
    XCTAssertFalse(coordinator.showsModelInstallation)
    XCTAssertEqual(AutomaticLabelling.read(at: model.root), .manual)
    XCTAssertEqual(AutomaticLabelling.read(at: root.appendingPathComponent("另一个库")), .enabled)
    coordinator.shutdown()

    let reopened = WorkbenchModel(root: model.root)
    let next = ImagePromptCoordinator(model: reopened, root: root.appendingPathComponent("models"),
      writeAccess: { true }, runner: runner, manifest: Self.modelFixtureManifest)
    defer { next.shutdown() }
    let second = try pendingImage(2, in: reopened, root: root)
    next.dismiss()
    XCTAssertFalse(next.automaticallyLabels)
    XCTAssertFalse(next.showsModelInstallation)
    next.showModelInstallation()
    XCTAssertTrue(next.showsModelInstallation)
    next.dismissModelInstallationNotice()
    XCTAssertEqual(try next.setAutomaticLabelling(true), .confirm([id, second]))
    XCTAssertFalse(next.showsModelInstallation)
    XCTAssertEqual(AutomaticLabelling.read(at: model.root), .manual)
    XCTAssertEqual(try next.setAutomaticLabelling(true, confirming: [id, second]), .saved)
    XCTAssertTrue(next.showsModelInstallation)
    XCTAssertEqual(AutomaticLabelling.read(at: model.root), .enabled)
    XCTAssertFalse(next.isBusy)
    XCTAssertTrue(runner.requests.isEmpty)
  }

  @MainActor func testManualModeSkipsAutomaticWorkAfterInstallButAllowsAnExplicitRegeneration() async throws {
    let (root, model, c, runner) = try setup(.complete, installedModels: [])
    defer { c.shutdown(); try? FileManager.default.removeItem(at: root) }
    XCTAssertEqual(try c.setAutomaticLabelling(false), .saved)
    let id = try pendingImage(1, in: model, root: root)
    let clip = root.appendingPathComponent("样片.mov")
    try await TestVideo.write(to: clip)
    let video = try XCTUnwrap(model.saveImportedFile(clip)?.item)
    let original = model.items
    let sample = try installedSample(in: root)
    c.installLocalModel(try await c.inspectModelFolder(sample.library))
    try await finish(c)
    c.dismiss()
    XCTAssertTrue(c.installed)
    XCTAssertTrue(runner.requests.isEmpty)
    XCTAssertEqual(model.items, original)
    c.regenerateGalleryAsset(id)
    try await finish(c)
    XCTAssertEqual(runner.requests.map { $0.images.map(\.id) }, [[id.uuidString]])
    XCTAssertFalse(c.automaticallyLabels)
    XCTAssertNotNil(c.savedImageDescriptions[id])
    XCTAssertNil(c.savedImageDescriptions[video.id])
    XCTAssertEqual(model.store?.item(withID: video.id), video)
    XCTAssertEqual(try c.setAutomaticLabelling(true), .confirm([video.id]))
    XCTAssertEqual(try c.setAutomaticLabelling(true, confirming: [video.id]), .saved)
    try await finish(c)
    XCTAssertEqual(runner.requests.last?.images.map(\.id), [video.id.uuidString])
    XCTAssertNotNil(c.savedImageDescriptions[video.id])
  }

  @MainActor func testEnablingLabellingRechecksPendingIDsEvenWhenTheCountIsUnchanged() async throws {
    let (root, model, c, runner) = try setup(.complete)
    defer { c.shutdown(); try? FileManager.default.removeItem(at: root) }
    XCTAssertEqual(try c.setAutomaticLabelling(false), .saved)
    let removed = try pendingImage(1, in: model, root: root)
    let keep = try pendingImage(2, in: model, root: root)
    XCTAssertEqual(try c.setAutomaticLabelling(true), .confirm([removed, keep]))
    model.remove(try XCTUnwrap(model.store?.item(withID: removed)))
    let inserted = try pendingImage(3, in: model, root: root)
    try c.saveEditedTags(["手工标签"], for: keep, expected: nil)
    XCTAssertEqual(try c.setAutomaticLabelling(true, confirming: [removed, keep]), .confirm([keep, inserted]))
    XCTAssertFalse(c.isBusy)
    XCTAssertFalse(c.automaticallyLabels)
    XCTAssertEqual(try c.setAutomaticLabelling(true, confirming: [keep, inserted]), .saved)
    try await finish(c)
    XCTAssertEqual(runner.requests.map { $0.images.map(\.id) }, [[keep.uuidString, inserted.uuidString]])
    XCTAssertEqual(c.imageTags[keep], ["手工标签"])
    XCTAssertNil(c.imageTags[removed])
    let latest = try pendingImage(4, in: model, root: root)
    c.dismiss()
    try await finish(c)
    XCTAssertEqual(runner.requests.last?.images.map(\.id), [latest.uuidString])
  }

  @MainActor func testSwitchToManualStopsAnActiveBatchAndDoesNotResumeEarlierPauses() async throws {
    let (root, model, c, runner) = try setup(.complete)
    defer { runner.beforeResult = nil; c.shutdown(); try? FileManager.default.removeItem(at: root) }
    let paused = try pendingImage(1, in: model, root: root)
    c.dismiss()
    c.cancelMetadataGeneration()
    try await finish(c)
    XCTAssertEqual(c.pausedImportCount, 1)
    let ids = try (2...11).map { try pendingImage($0, in: model, root: root) }
    runner.beforeResult = {
      if c.metadataActivity == "正在标注 4/10", c.automaticallyLabels {
        XCTAssertEqual(try c.setAutomaticLabelling(false), .saved)
        XCTAssertFalse(c.canChangeLabelling)
      }
    }
    c.dismiss()
    try await finish(c)
    XCTAssertEqual(c.labellingMode, .manual)
    XCTAssertTrue(c.canChangeLabelling)
    XCTAssertEqual(Set(c.savedImageDescriptions.keys), Set(ids.prefix(3)))
    XCTAssertEqual(c.pausedImportCount, 1)
    XCTAssertEqual(c.interruptedImportCount, 0)
    let extra = try pendingImage(12, in: model, root: root)
    c.dismiss()
    XCTAssertFalse(c.isBusy)
    runner.beforeResult = nil
    let rest = Array(ids.dropFirst(3)) + [extra]
    XCTAssertEqual(try c.setAutomaticLabelling(true), .confirm(Set(rest)))
    XCTAssertEqual(try c.setAutomaticLabelling(true, confirming: Set(rest)), .saved)
    try await finish(c)
    XCTAssertEqual(runner.requests.last?.images.map(\.id), rest.map(\.uuidString))
    XCTAssertEqual(c.pausedImportCount, 1)
    XCTAssertNil(c.savedImageDescriptions[paused])
    XCTAssertEqual(try c.setAutomaticLabelling(false), .saved)
    c.resumeImports()
    try await finish(c)
    XCTAssertEqual(runner.requests.last?.images.map(\.id), [paused.uuidString])
    XCTAssertFalse(c.hasUnfinishedImports)
    XCTAssertFalse(c.automaticallyLabels)
  }

  @MainActor func testManualLabellingKeepsOnlineCandidatesLocalUntilExplicitlyGenerated() async throws {
    let dir = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("大图.png")
    try TestRaster.writePNG(to: file, width: 1600, height: 1000)
    let bytes = try Data(contentsOf: file)
    let pipeline = OnlineImagePipeline(root: dir) { _, _ in bytes }
    let (root, model, c, runner) = try setup(.complete, pipeline: pipeline)
    defer { c.shutdown(); model.stopOnlineJobs(); try? FileManager.default.removeItem(at: root) }
    try model.setStorageMode(.online)
    XCTAssertEqual(try c.setAutomaticLabelling(false), .saved)
    let item = try XCTUnwrap(model.saveImportedFile(file, origin: .web,
      originalImageURL: URL(string: "https://cdn.example.org/photo.png"))?.item)
    c.dismiss()
    XCTAssertFalse(c.isBusy)
    XCTAssertTrue(runner.requests.isEmpty)
    XCTAssertNil(model.onlineQueue)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(model.url(for: item))), bytes)
    XCTAssertNil(model.store?.item(withID: item.id)?.onlineImage)
    c.regenerateGalleryAsset(item.id)
    try await finish(c)
    await model.onlineQueue?.value
    XCTAssertNotNil(c.savedImageDescriptions[item.id])
    XCTAssertNotNil(model.store?.item(withID: item.id)?.onlineImage)
    XCTAssertEqual(c.labellingMode, .manual)
  }

  @MainActor func testManualModeDoesNotReplayAnUnrelatedPendingNameUntilConfirmed() async throws {
    let (root, model, first, runner) = try setup(.complete)
    defer { first.shutdown(); try? FileManager.default.removeItem(at: root) }
    XCTAssertEqual(try first.setAutomaticLabelling(false), .saved)
    let waiting = try pendingImage(1, in: model, root: root)
    let chosen = try pendingImage(2, in: model, root: root)
    first.shutdown()
    let metadata = PinnedImageDescriptionStore(root: model.root, writeAccess: { true })
    try metadata.merge([waiting: ["几何"]], descriptions: [waiting: "橙色的几何图形。"],
      titles: [waiting: "橙色几何图形"], eligibleIDs: [waiting], existingFiles: nil)
    let current = try XCTUnwrap(model.store?.item(withID: waiting))
    let c = ImagePromptCoordinator(model: model, root: root.appendingPathComponent("models"),
      writeAccess: { true }, runner: runner, manifest: Self.modelFixtureManifest)
    defer { c.shutdown() }
    c.dismiss()
    XCTAssertEqual(model.store?.item(withID: waiting), current)
    c.describeGalleryImages([chosen])
    try await finish(c)
    XCTAssertEqual(model.store?.item(withID: waiting), current)
    XCTAssertNotNil(c.imageTags[chosen])
    XCTAssertEqual(try c.setAutomaticLabelling(true), .confirm([waiting]))
    XCTAssertEqual(try c.setAutomaticLabelling(true, confirming: [waiting]), .saved)
    try await finish(c)
    XCTAssertEqual(model.store?.item(withID: waiting)?.title, "橙色几何图形.png")
    XCTAssertEqual(runner.requests.map { $0.images.map(\.id) }, [[chosen.uuidString]])
  }

  @MainActor func testManualModeProtectsAnUnreadablePreferenceAndAReadOnlyLibrary() throws {
    let (root, model, c, runner) = try setup(.complete)
    defer { c.shutdown(); try? FileManager.default.removeItem(at: root) }
    let file = model.root.appendingPathComponent(AutomaticLabelling.filename)
    let before = Data("invalid".utf8)
    try before.write(to: file)
    XCTAssertThrowsError(try c.setAutomaticLabelling(false))
    XCTAssertTrue(c.automaticallyLabels)
    c.shutdown()
    let invalid = ImagePromptCoordinator(model: model, root: root.appendingPathComponent("models"),
      writeAccess: { true }, runner: runner, manifest: Self.modelFixtureManifest)
    defer { invalid.shutdown() }
    _ = try pendingImage(1, in: model, root: root)
    invalid.dismiss()
    XCTAssertEqual(invalid.labellingMode, .unavailable)
    XCTAssertFalse(invalid.canChangeLabelling)
    XCTAssertThrowsError(try invalid.setAutomaticLabelling(true))
    XCTAssertEqual(try Data(contentsOf: file), before)
    XCTAssertFalse(invalid.isBusy)
    XCTAssertTrue(runner.requests.isEmpty)
    try FileManager.default.removeItem(at: file)
    let readOnly = ImagePromptCoordinator(model: model, root: root.appendingPathComponent("models"),
      writeAccess: { false }, runner: runner, manifest: Self.modelFixtureManifest)
    defer { readOnly.shutdown() }
    XCTAssertFalse(readOnly.canChangeLabelling)
    XCTAssertThrowsError(try readOnly.setAutomaticLabelling(false))
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: root.appendingPathComponent("TEST.png"))
    XCTAssertEqual(AutomaticLabelling.read(at: model.root), .unavailable)
    XCTAssertThrowsError(try AutomaticLabelling.manual.save(at: model.root, replacing: .enabled))
  }

  @MainActor func testDismissedModelOfferStaysQuietUntilRequestedDuringThisSession() throws {
    let (root, model, coordinator, runner) = try setup(.complete, installedModels: [])
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    for i in 1...2 {
      let image = root.appendingPathComponent("pending-\(i).png")
      try TestRaster.writePNG(to: image, variant: i)
      XCTAssertTrue(model.importFile(image, title: "待生成 \(i)"))
      coordinator.dismiss() // Flush pending imports even without waiting for the run loop.
      XCTAssertEqual(coordinator.showsModelInstallation, i == 1)
      if i == 1 { coordinator.dismissModelInstallationNotice() }
      XCTAssertFalse(coordinator.showsModelInstallation)
    }
    coordinator.showModelInstallation()
    XCTAssertTrue(coordinator.showsModelInstallation)
    coordinator.dismissModelInstallationNotice()
    XCTAssertTrue(model.pin(try XCTUnwrap(model.items.first)))
    coordinator.describePinnedImages()
    XCTAssertTrue(coordinator.showsModelInstallation)
    XCTAssertTrue(coordinator.canInstallModel)
    XCTAssertTrue(runner.requests.isEmpty)
    coordinator.shutdown()
    let nextSession = ImagePromptCoordinator(model: model, root: root.appendingPathComponent("models"),
      writeAccess: { true }, runner: runner)
    defer { nextSession.shutdown() }
    nextSession.dismiss()
    XCTAssertTrue(nextSession.showsModelInstallation)
    XCTAssertFalse(nextSession.isBusy)
  }

  @MainActor func testInstallFromPendingImportSurvivesDescriptionDismissal() async throws {
    var downloadCount = 0
    let bytes = Self.modelFixtureBytes
    let (root, model, coordinator, runner) = try setup(
      .complete, installedModels: [], downloadArtifact: { source, destination, size, progress in
        downloadCount += 1
        XCTAssertTrue(PromptDownloadPolicy.trusted(source))
        XCTAssertEqual(size, Int64(bytes.count))
        try bytes.write(to: destination)
        progress(.bytes(size))
      })
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    XCTAssertFalse(coordinator.showsModelInstallation)
    let newImage = root.appendingPathComponent("TEST-install.png")
    try TestRaster.writePNG(to: newImage, variant: 1)
    XCTAssertTrue(model.importFile(newImage, title: "等待本地模型"))
    let image = try XCTUnwrap(model.items.first { $0.autoDescribeImage == true })
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while !coordinator.showsModelInstallation && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertTrue(coordinator.showsModelInstallation)
    XCTAssertTrue(coordinator.canInstallModel)
    XCTAssertFalse(coordinator.installed)
    XCTAssertEqual(downloadCount, 0, "Import only offers installation")
    XCTAssertTrue(runner.requests.isEmpty)

    coordinator.present(image)
    XCTAssertTrue(coordinator.showing)
    coordinator.download()
    coordinator.dismissModelInstallationNotice()
    XCTAssertTrue(coordinator.showsModelInstallation, "An active download must stay visible")
    coordinator.download()
    coordinator.dismiss()
    try await finish(coordinator)

    XCTAssertEqual(downloadCount, 1)
    XCTAssertEqual(coordinator.modelInstallation, .completed)
    coordinator.dismissModelInstallationNotice()
    XCTAssertFalse(coordinator.showsModelInstallation)
    let reopened = PromptModelStore(root: root.appendingPathComponent("models"), mayWrite: { true },
      manifest: Self.modelFixtureManifest)
    try reopened.verify(.qwen352b4bit)
    XCTAssertEqual(runner.requests.flatMap(\.images).map(\.id), [image.id.uuidString])
    XCTAssertNotNil(coordinator.savedImageDescriptions[image.id])
    XCTAssertFalse(coordinator.canInstallModel)
  }

  @MainActor func testCorruptModelDownloadCleansTheStageAndCanBeRetried() async throws {
    var downloadCount = 0
    let bytes = Self.modelFixtureBytes
    let (root, model, coordinator, _) = try setup(
      .complete, installedModels: [], downloadArtifact: { _, destination, size, progress in
        downloadCount += 1
        let response = downloadCount == 1 ? Data(repeating: 0, count: bytes.count) : bytes
        try response.write(to: destination)
        progress(.bytes(size))
      })
    defer {
      withExtendedLifetime(model) {}
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let models = root.appendingPathComponent("models")
    coordinator.download()
    try await finish(coordinator)

    guard case .failed = coordinator.modelInstallation else {
      return XCTFail("A wrong hash must prevent installation even when the download size matches")
    }
    coordinator.dismissModelInstallationNotice()
    XCTAssertFalse(coordinator.showsModelInstallation)
    coordinator.showModelInstallation()
    XCTAssertTrue(coordinator.showsModelInstallation)
    XCTAssertFalse(coordinator.installed)
    XCTAssertTrue(coordinator.canInstallModel)
    XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: models.path)
      .contains { $0.hasPrefix("download-") })

    coordinator.download()
    try await finish(coordinator)

    XCTAssertEqual(downloadCount, 2)
    XCTAssertEqual(coordinator.modelInstallation, .completed)
    XCTAssertTrue(coordinator.installed)
    XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: models.path)
      .contains { $0.hasPrefix("download-") })
  }

  @MainActor func testDependenciesCheckedBeforeWeightsAndAgainBeforeInstalling() async throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root.appendingPathComponent("library"))
    let models = root.appendingPathComponent("models")
    let config = Data("{}".utf8)
    let dependency = PromptModelFile(name: "config.json", size: Int64(config.count),
      digest: SHA256.hash(data: config).map { String(format: "%02x", $0) }.joined(), kind: .sha256)
    let weights = try XCTUnwrap(Self.modelFixtureManifest(.qwen352b4bit).files.first)
    let manifest: (PromptModelID) -> PromptModelManifest = { .init(model: $0, files: [weights, dependency]) }
    var calls = [String]()
    var attempt = 0
    let coordinator = ImagePromptCoordinator(
      model: model, root: models, writeAccess: { true }, runner: TestPromptRunner(.complete), manifest: manifest,
      downloadArtifact: { _, destination, size, progress in
        calls.append(destination.lastPathComponent)
        if destination.lastPathComponent == dependency.name {
          attempt += 1
          try (attempt == 1 ? Data("xx".utf8) : config).write(to: destination)
        } else {
          if attempt == 2 {
            let early = destination.deletingLastPathComponent().appendingPathComponent(dependency.name)
            try Data("xx".utf8).write(to: early)
          }
          try Self.modelFixtureBytes.write(to: destination)
        }
        progress(.bytes(size))
      })
    defer { coordinator.shutdown() }

    for pass in 1...3 {
      calls.removeAll()
      coordinator.download()
      try await finish(coordinator)
      XCTAssertEqual(calls, pass == 1 ? [dependency.name] : [dependency.name, weights.name])
      XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: models.path).contains { $0.hasPrefix("download-") })
      XCTAssertEqual(coordinator.installed, pass == 3)
      if pass < 3 {
        guard case .failed(let reason) = coordinator.modelInstallation else { return XCTFail("Invalid config") }
        XCTAssertTrue(reason.contains("校验"))
      }
    }
    XCTAssertEqual(coordinator.modelInstallation, .completed)
    try PromptModelStore(root: models, mayWrite: { true }, manifest: manifest).verify(.qwen352b4bit)
  }

  @MainActor func testDownloadProgressDoesNotRefreshTheGalleryOrLeakBetweenRetries() async throws {
    var callbacks = [@Sendable (Int64) -> Void]()
    let (root, model, coordinator, _) = try setup(
      .complete, installedModels: [], downloadArtifact: { _, _, _, progress in
        callbacks.append { progress(.bytes($0)) }
        try await Task.sleep(for: .seconds(30))
      })
    defer {
      withExtendedLifetime(model) {}
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let bar = coordinator.modelTransfer
    for pass in 1...2 {
      coordinator.download()
      let until = ContinuousClock.now.advanced(by: .seconds(4))
      while callbacks.count < pass && ContinuousClock.now < until { try await Task.sleep(for: .milliseconds(5)) }
      XCTAssertEqual(callbacks.count, pass)
      XCTAssertEqual(bar.received, 0)
      let update = try XCTUnwrap(callbacks.last)
      var refreshes = 0
      let observation = coordinator.objectWillChange.sink { refreshes += 1 }
      if pass == 2 { callbacks.first?(.max) }
      update(12)
      update(4)
      update(-1)
      try await Task.sleep(for: .milliseconds(30))
      XCTAssertEqual(bar.received, 12)
      update(.max)
      try await Task.sleep(for: .milliseconds(30))
      XCTAssertEqual(bar.received, bar.total)
      XCTAssertEqual(bar.fraction, 1)
      XCTAssertEqual(refreshes, 0)
      observation.cancel()
      coordinator.cancel()
      try await finish(coordinator)
      XCTAssertEqual(coordinator.modelInstallation, .cancelled)
    }
  }

  @MainActor func testModelSpaceAndNetworkFailuresOfferSpecificRecovery() throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root.appendingPathComponent("library"))
    let coordinator = ImagePromptCoordinator(
      model: model, root: root.appendingPathComponent("models"), writeAccess: { true },
      runner: TestPromptRunner(.complete))
    defer { coordinator.shutdown() }
    let bar = coordinator.modelTransfer
    XCTAssertGreaterThanOrEqual(bar.requiredSpace, bar.total + 512_000_000)
    XCTAssertLessThan(bar.requiredSpace, bar.total + 522_000_000)
    XCTAssertNil(coordinator.modelSpaceIssue(available: bar.requiredSpace))
    XCTAssertTrue(coordinator.modelSpaceIssue(available: bar.requiredSpace - 1)?.contains("还差") == true)
    let issue = try XCTUnwrap(coordinator.modelSpaceIssue(available: 1_000_000_000))
    XCTAssertTrue(issue.contains(bar.installationSize))
    XCTAssertTrue(issue.contains(ImagePromptCoordinator.ModelTransfer.format(1_000_000_000)))
    XCTAssertTrue(coordinator.modelInstallationMessage(URLError(.notConnectedToInternet)).contains("未联网"))
    XCTAssertTrue(coordinator.modelInstallationMessage(URLError(.networkConnectionLost)).contains("中断"))
    XCTAssertTrue(coordinator.modelInstallationMessage(URLError(.timedOut)).contains("超时"))
    XCTAssertTrue(coordinator.modelInstallationMessage(PromptArtifactDownloadError.httpStatus(429)).contains("稍后"))
    XCTAssertTrue(coordinator.modelInstallationMessage(CocoaError(.fileWriteOutOfSpace)).contains(bar.installationSize))
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("models").path))
  }

  @MainActor func testInstallationStopsBeforeDownloadWhenSpaceIsLowAndRemovesIncompleteFilesIfDiskFills() async throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = WorkbenchModel(root: root.appendingPathComponent("library"))
    let models = root.appendingPathComponent("models")
    let manifest = PromptModelCatalog.manifest(.qwen352b4bit)
    let reserve = ImagePromptCoordinator.ModelTransfer(total: manifest.bytes).requiredSpace
    for free in [reserve - 1, reserve] {
      var attempts = 0
      let coordinator = ImagePromptCoordinator(
        model: model, root: models, writeAccess: { true }, runner: TestPromptRunner(.complete),
        availableSpace: { _ in free }, downloadArtifact: { _, file, _, _ in
          attempts += 1
          try Data("partial".utf8).write(to: file)
          throw CocoaError(.fileWriteOutOfSpace)
        })
      defer { coordinator.shutdown() }
      coordinator.download()
      try await finish(coordinator)
      guard case .failed(let issue) = coordinator.modelInstallation else { return XCTFail("Disk is full") }
      XCTAssertTrue(issue.contains("空间"))
      XCTAssertTrue(coordinator.canInstallModel)
      XCTAssertFalse(coordinator.installed)
      if free < reserve {
        XCTAssertEqual(attempts, 0)
        XCTAssertFalse(try LocalStateIO.itemExists(models))
      } else {
        XCTAssertEqual(attempts, 1)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: models.path).isEmpty)
      }
    }
  }

  @MainActor func testResumeAndFallbackKeepEarlierFilesAndReportTheCurrentProgress() {
    let transfer = ImagePromptCoordinator.ModelTransfer(total: 1_000_001)
    func send(_ event: ImagePromptCoordinator.DownloadUpdate) {
      transfer.receive(event, base: 250_000, size: 750_001)
    }
    transfer.advance(to: 250_000)
    send(.bytes(150_000))
    send(.connection(.waiting(attempt: 1, limit: 2)))
    XCTAssertEqual(transfer.recovery, .waiting(attempt: 1, limit: 2))
    XCTAssertEqual(transfer.percent, 40)
    send(.connection(.resumed))
    send(.bytes(350_000))
    send(.bytes(20))
    XCTAssertEqual(transfer.received, 600_000)
    send(.connection(.waiting(attempt: 2, limit: 2)))
    send(.connection(.restarted))
    XCTAssertEqual(transfer.received, 250_000)
    XCTAssertEqual(transfer.recovery, .restarted)
    send(.bytes(10))
    XCTAssertEqual(transfer.received, 250_010)
    send(.bytes(750_000))
    XCTAssertEqual(transfer.percent, 99)
    send(.bytes(750_001))
    XCTAssertEqual(transfer.percent, 100)
    transfer.beginFile()
    XCTAssertNil(transfer.recovery)
    transfer.reset()
    XCTAssertEqual(transfer.percent, 0)
    XCTAssertEqual(transfer.received, 0)
  }

  @MainActor func testCancelModelDownloadCleansTheStage() async throws {
    var downloadStarted = false
    let bytes = Self.modelFixtureBytes
    let (root, model, coordinator, _) = try setup(
      .complete, installedModels: [], downloadArtifact: { _, destination, _, progress in
        try bytes.write(to: destination)
        progress(.bytes(1))
        progress(.connection(.waiting(attempt: 1, limit: 2)))
        downloadStarted = true
        try await Task.sleep(for: .seconds(30))
      })
    defer {
      withExtendedLifetime(model) {}
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    coordinator.download()
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while coordinator.modelTransfer.recovery == nil && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertTrue(downloadStarted)
    XCTAssertEqual(coordinator.modelTransfer.recovery, .waiting(attempt: 1, limit: 2))
    XCTAssertEqual(coordinator.modelTransfer.received, 1)

    coordinator.cancel()
    try await finish(coordinator)

    XCTAssertEqual(coordinator.modelInstallation, .cancelled)
    XCTAssertFalse(coordinator.installed)
    XCTAssertTrue(coordinator.canInstallModel)
    let models = root.appendingPathComponent("models")
    XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: models.path)
      .contains { $0.hasPrefix("download-") })
  }

  @MainActor func testSavedImageAndVideoNamesPublishOnceForAFinishedBatch() async throws {
    let fixtures = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: fixtures) }
    let movie = fixtures.appendingPathComponent("光线.mov")
    try await TestVideo.write(to: movie)
    let image = fixtures.appendingPathComponent("样片.png")
    try TestRaster.writePNG(to: image, variant: 4)
    var proposed: [UUID: String] = [:]
    let (root, model, coordinator, runner) = try setup(.complete, installedModels: [], prepareLibrary: { model in
      let metadata = PinnedImageDescriptionStore(root: model.root, writeAccess: { true })
      for i in 0...4 {
        let item = try XCTUnwrap(model.saveImportedFile(i == 0 ? image : movie)?.item)
        let name = i == 0 ? "蓝色静帧" : "灰色渐变 \(i)"
        proposed[item.id] = name + (i == 0 ? ".png" : ".mov")
        try metadata.merge([item.id: ["静物"]], descriptions: [item.id: "一束光洒在桌面上。"],
          titles: [item.id: name], eligibleIDs: [item.id], existingFiles: nil)
      }
    })
    defer { coordinator.shutdown(); try? FileManager.default.removeItem(at: root) }
    var updates = 0
    let observer = model.$items.dropFirst().sink { _ in updates += 1 }
    defer { observer.cancel() }
    coordinator.dismiss()
    coordinator.dismiss()
    XCTAssertEqual(updates, 1)
    XCTAssertEqual(proposed.count, 5)
    let reopened = try ShelfStore(root: XCTUnwrap(model.store?.root), createIfMissing: false)
    for (id, title) in proposed { XCTAssertEqual(reopened.item(withID: id)?.title, title) }
    XCTAssertEqual(reopened.items, model.items)
    XCTAssertTrue(runner.requests.isEmpty)
  }

  @MainActor func testPendingVideoTitleReplaysFromSavedMetadataOnStartup() async throws {
    let fixtures = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: fixtures, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: fixtures) }
    let movie = fixtures.appendingPathComponent("视频原名.mov")
    try await TestVideo.write(to: movie)
    var importedID: UUID?

    let (root, model, coordinator, runner) = try setup(.complete, installedModels: [], prepareLibrary: { model in
      let video = try XCTUnwrap(model.saveImportedFile(movie)?.item)
      XCTAssertEqual(video.videoNamePending, true)
      importedID = video.id
      let metadata = PinnedImageDescriptionStore(root: model.root, writeAccess: { true })
      try metadata.merge([video.id: ["灰阶"]], descriptions: [video.id: "暗部逐渐亮起。"],
        titles: [video.id: "灰阶明暗过渡"], eligibleIDs: [video.id], existingFiles: nil)
    })
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }

    let id = try XCTUnwrap(importedID)
    let until = ContinuousClock.now.advanced(by: .seconds(5))
    while model.items.first(where: { $0.id == id })?.videoNamePending == true && ContinuousClock.now < until {
      try await Task.sleep(for: .milliseconds(5))
    }
    let reopened = try ShelfStore(root: try XCTUnwrap(model.store?.root), createIfMissing: false)
    let renamed = try XCTUnwrap(reopened.items.first { $0.id == id })
    XCTAssertEqual(renamed.title, "灰阶明暗过渡.mov")
    XCTAssertEqual(renamed.originalVideoTitle, movie.lastPathComponent)
    XCTAssertEqual(renamed.videoNamePending, false)
    XCTAssertTrue(runner.requests.isEmpty)
  }

  @MainActor func testPinButtonCannotCancelAGalleryDescriptionRequest() async throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let item = try XCTUnwrap(model.items.first)
    XCTAssertTrue(model.pin(item))
    XCTAssertEqual(coordinator.pinDescriptionAction, .generate)
    coordinator.describeGalleryImages([item.id])
    XCTAssertTrue(coordinator.isGeneratingMetadata)
    XCTAssertFalse(coordinator.isDescribingPinnedImages)
    guard case .disabled = coordinator.pinDescriptionAction else {
      return XCTFail("A busy gallery must not offer cancellation in the pin strip")
    }
    coordinator.cancelPinnedImageDescriptions()
    try await finish(coordinator)
    XCTAssertEqual(runner.requests.count, 1)
    XCTAssertNotNil(coordinator.savedImageDescriptions[item.id])
    XCTAssertFalse(coordinator.isGeneratingMetadata)
  }

  @MainActor func testLibraryManagementBecomesAvailableAfterMetadataGeneration() async throws {
    let (root, model, coordinator, _) = try setup(.complete)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let manager = LibraryManagement(model: model, prompts: coordinator,
      folders: InspirationFolders(model: model), requestSwitch: { _ in XCTFail("No switch expected") })
    manager.showing = true
    let item = try XCTUnwrap(model.items.first)
    XCTAssertNil(manager.unavailableReason)
    coordinator.describeGalleryImages([item.id])
    XCTAssertEqual(manager.unavailableReason, "正在生成素材信息")
    try await finish(coordinator)
    XCTAssertNil(manager.unavailableReason)
  }

  @MainActor func testPendingPinsAreNotOfferedForTagGeneration() throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let png = try Data(contentsOf: root.appendingPathComponent("TEST.png"))
    try model.saveClipboardContents(.image(png))
    XCTAssertFalse(model.pinnedImages.isEmpty)
    guard case .disabled = coordinator.pinDescriptionAction else {
      return XCTFail("Only pending clipboard images are pinned")
    }
    XCTAssertTrue(runner.requests.isEmpty)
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
    XCTAssertEqual(coordinator.pinDescriptionAction, .cancel)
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

    guard case .disabled = coordinator.pinDescriptionAction else {
      return XCTFail("Completed pins have nothing left to generate")
    }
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
    XCTAssertEqual(coordinator.pinDescriptionAction, .showInstallation)
    coordinator.describePinnedImages()
    try await finish(coordinator)
    XCTAssertTrue(runner.requests.isEmpty)
    XCTAssertTrue(coordinator.showsModelInstallation)
    XCTAssertTrue(coordinator.canInstallModel)
  }

  @MainActor func testPickedFilesWaitForOneSettledSelectionBeforeAutomaticLabelling() async throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer {
      runner.beforeResult = nil
      model.cancelPendingImports()
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let files = try (0..<19).map { i in
      let file = root.appendingPathComponent("摄影 \(i).png")
      try TestRaster.writePNG(to: file, width: 40 + i, height: 36)
      return file
    }
    runner.beforeResult = {
      XCTAssertFalse(model.selectedFiles.importing)
      XCTAssertEqual(model.pendingImports, 0)
    }
    model.selectedFiles.enqueue(files + [files[0]], model: model, revealShelf: false)
    let deadline = ContinuousClock.now.advanced(by: .seconds(7))
    while (model.selectedFiles.importing || !runner.started) && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    try await finish(coordinator)
    XCTAssertEqual(model.selectedFiles.receipt?.added, files.count)
    XCTAssertEqual(model.selectedFiles.receipt?.duplicates, 1)
    XCTAssertEqual(runner.requests.map(\.images.count), [8, 8, 3])
    let expected = Set(model.items.filter { $0.autoDescribeImage == true }.map(\.id))
    XCTAssertEqual(expected.count, files.count)
    XCTAssertEqual(Set(coordinator.savedImageDescriptions.keys), expected)
    XCTAssertEqual(Set(coordinator.imageTags.keys), expected)
  }

  @MainActor func testWebPRecoversOnlyMissingTagsUsingTheSameSnapshotAndKeepsOriginal() async throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let file = root.appendingPathComponent("fixture.webp")
    let webp = try XCTUnwrap(Data(base64Encoded: "UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA"))
    try webp.write(to: file)
    let id = try XCTUnwrap(model.saveImportedFile(file)?.item.id)
    runner.resultText = "名称：暖色几何海报\n中文：暖色背景和圆形。\n标签：暖色几何海报 design art poster"
    runner.tagPassText = "暖色、海报、圆形"
    coordinator.dismiss()
    try await finish(coordinator)
    XCTAssertEqual(runner.requests.map(\.purpose), [.imageMetadata, .pinnedDescription])
    let snapshots = runner.requests.compactMap { $0.images.first?.path }
    XCTAssertEqual(Set(snapshots).count, 1)
    XCTAssertTrue(snapshots.allSatisfy { $0.hasSuffix(".png") && !FileManager.default.fileExists(atPath: $0) })
    let saved = try XCTUnwrap(model.store?.item(withID: id))
    XCTAssertEqual(saved.title, "暖色几何海报.webp")
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(model.url(for: saved))), webp)
    let reopened = PinnedImageDescriptionStore(root: model.root, writeAccess: { false })
    XCTAssertEqual(reopened.tagsByImage[id], ["暖色", "海报", "圆形"])
    XCTAssertEqual(reopened.descriptionsByImage[id], "暖色背景和圆形。")
    XCTAssertFalse(coordinator.hasUnfinishedImports)
  }

  @MainActor func testIncompleteFieldsShowTheCurrentItemAndDismissWithoutForgettingRetry() async throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let source = root.appendingPathComponent("样例.png")
    try TestRaster.writePNG(to: source, variant: 51)
    let id = try XCTUnwrap(model.saveImportedFile(source)?.item.id)
    runner.resultText = "名称：橙色圆环\n中文：橙色背景上的圆环。"
    runner.tagPassText = "不确定"
    coordinator.dismiss()
    try await finish(coordinator)
    XCTAssertEqual(runner.requests.count, 2)
    XCTAssertEqual(coordinator.interruptedItems.map(\.id), [id])
    let item = try XCTUnwrap(coordinator.interruptedItems.first)
    XCTAssertEqual(item.title, "橙色圆环.png")
    XCTAssertEqual(coordinator.missingFields(item), "缺少标签")
    XCTAssertEqual(coordinator.interruptedFile(item), model.url(for: item))
    XCTAssertTrue(coordinator.showsLabellingNotice)
    XCTAssertTrue(coordinator.pinnedDescriptionStatus?.contains("0/1") == true)
    coordinator.dismissInterruption()
    coordinator.dismiss()
    XCTAssertFalse(coordinator.showsLabellingNotice)
    XCTAssertNil(coordinator.pinnedDescriptionStatus)
    XCTAssertTrue(coordinator.canRetryImports)
    XCTAssertEqual(runner.requests.count, 2)
    coordinator.retryImports()
    try await finish(coordinator)
    XCTAssertTrue(coordinator.showsLabellingNotice)
    coordinator.dismissInterruption()
    runner.tagPassText = "圆环、橙色"
    coordinator.retryImports()
    try await finish(coordinator)
    XCTAssertFalse(coordinator.hasUnfinishedImports)
    XCTAssertEqual(coordinator.imageTags[id], ["圆环", "橙色"])
    XCTAssertEqual(coordinator.savedImageDescriptions[id], "橙色背景上的圆环。")
    XCTAssertEqual(coordinator.labellingReceipt?.count, 1)
  }

  @MainActor func testTagPassSkipsManualTagsAndCompletingOneFailureClearsItsNotice() async throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let ids = try [11, 32].map { variant -> UUID in
      let file = root.appendingPathComponent("样例\(variant).png")
      try TestRaster.writePNG(to: file, variant: variant)
      return try XCTUnwrap(model.saveImportedFile(file)?.item.id)
    }
    try coordinator.saveEditedTags(["已有标签"], for: ids[0], expected: nil)
    runner.resultText = "名称：紫色图案\n中文：带有紫色图案的背景。"
    coordinator.dismiss()
    try await finish(coordinator)
    XCTAssertEqual(runner.requests.map(\.purpose), [.imageMetadata, .pinnedDescription])
    XCTAssertEqual(runner.requests.last?.images.map(\.id), [ids[1].uuidString])
    XCTAssertEqual(coordinator.imageTags[ids[0]], ["已有标签"])
    XCTAssertEqual(coordinator.interruptedItems.map(\.id), [ids[1]])
    XCTAssertTrue(coordinator.pinnedDescriptionStatus?.contains("1/2") == true)
    try coordinator.saveEditedTags(["手动补全"], for: ids[1], expected: nil)
    XCTAssertFalse(coordinator.showsLabellingNotice)
    XCTAssertFalse(coordinator.hasUnfinishedImports)
    XCTAssertNil(coordinator.pinnedDescriptionStatus)
    XCTAssertEqual(runner.requests.count, 2)
  }

  @MainActor func testInterruptedAutomaticLabellingOffersOneManualRetryAndKeepsPausedWorkSeparate() async throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer {
      runner.beforeResult = nil
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    func add(_ index: Int) throws -> UUID {
      let file = root.appendingPathComponent("摄影 \(index).png")
      try TestRaster.writePNG(to: file, width: 99 + index, height: 81)
      return try XCTUnwrap(model.saveImportedFile(file)?.item.id)
    }
    let ids = try (0..<10).map(add)
    runner.beforeResult = {
      if coordinator.metadataActivity == "正在标注 4/10" { throw PromptRunError.workerFailed }
    }
    coordinator.dismiss()
    try await finish(coordinator)
    XCTAssertEqual(Set(coordinator.savedImageDescriptions.keys), Set(ids.prefix(3)))
    XCTAssertEqual(coordinator.interruptedImportCount, 7)
    XCTAssertEqual(Set(coordinator.interruptedItems.map(\.id)), Set(ids.dropFirst(3)))
    coordinator.dismissInterruption()
    XCTAssertFalse(coordinator.showsLabellingNotice)
    XCTAssertEqual(coordinator.pausedImportCount, 0)
    XCTAssertTrue(coordinator.canRetryImports)
    XCTAssertTrue(coordinator.interruptionReason?.contains("推理进程") == true)
    coordinator.dismiss()
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertEqual(runner.requests.count, 1, "A failed batch must not trigger a retry loop")
    model.remove(try XCTUnwrap(model.store?.item(withID: ids[4])))
    try coordinator.saveEditedTags(["手工标签"], for: ids[3], expected: nil)
    runner.beforeResult = { coordinator.cancelMetadataGeneration() }
    let paused = try add(11)
    coordinator.dismiss()
    try await finish(coordinator)
    XCTAssertEqual(coordinator.pausedImportCount, 1)
    XCTAssertEqual(coordinator.interruptedImportCount, 6)
    XCTAssertTrue(coordinator.showsLabellingNotice, "The separate paused batch can still be resumed")
    XCTAssertFalse(coordinator.interruptedItems.contains { $0.id == ids[4] })
    XCTAssertEqual(runner.requests.last?.images.map(\.id), [paused.uuidString])

    runner.beforeResult = nil
    coordinator.retryImports()
    coordinator.retryImports()
    try await finish(coordinator)
    let expected = ids.dropFirst(3).filter { $0 != ids[4] }.map(\.uuidString)
    XCTAssertEqual(runner.requests.count, 3)
    XCTAssertEqual(runner.requests.last?.images.map(\.id), expected)
    XCTAssertEqual(coordinator.imageTags[ids[3]], ["手工标签"])
    XCTAssertEqual(coordinator.interruptedImportCount, 0)
    XCTAssertNil(coordinator.interruptionReason)
    XCTAssertFalse(coordinator.canRetryImports)
    XCTAssertTrue(coordinator.canResumeImports)
    XCTAssertNil(coordinator.savedImageDescriptions[paused])
    XCTAssertEqual(coordinator.savedImageDescriptions.count, 9)
    XCTAssertEqual(coordinator.labellingReceipt?.count, 6)
    coordinator.resumeImports()
    XCTAssertNil(coordinator.labellingReceipt)
    try await finish(coordinator)
    XCTAssertEqual(runner.requests.last?.images.map(\.id), [paused.uuidString])
    XCTAssertEqual(coordinator.savedImageDescriptions.count, 10)
    XCTAssertEqual(coordinator.labellingReceipt?.count, 1)
    XCTAssertFalse(coordinator.hasUnfinishedImports)
  }

  @MainActor func testFailedVideoRetryPreservesFileAndManualTagsAndCommitsMissingName() async throws {
    let (root, model, coordinator, runner) = try setup(.loadFailure)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let file = root.appendingPathComponent("视频原名.mov")
    try await TestVideo.write(to: file)
    let item = try XCTUnwrap(model.saveImportedFile(file)?.item)
    coordinator.dismiss()
    try await finish(coordinator)
    XCTAssertEqual(coordinator.interruptedImportCount, 1)
    XCTAssertNil(coordinator.savedImageDescriptions[item.id])
    XCTAssertEqual(model.store?.item(withID: item.id)?.title, file.lastPathComponent)
    try coordinator.saveEditedTags(["手工标签"], for: item.id, expected: nil)
    runner.resultText = """
      名称：灰阶明暗过渡.mp4
      中文：一段前半灰暗、后半逐渐明亮的测试视频。
      English prompt: A test video with a dark first half and a bright second half.
      Tags: 灰阶、由暗到亮
      """
    runner.mode = .complete
    coordinator.retryImports()
    try await finish(coordinator)
    let recovered = try XCTUnwrap(model.store?.item(withID: item.id))
    XCTAssertEqual(recovered.title, "灰阶明暗过渡.mov")
    XCTAssertEqual(recovered.originalVideoTitle, file.lastPathComponent)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(model.url(for: recovered))), try Data(contentsOf: file))
    XCTAssertEqual(coordinator.imageTags[item.id], ["手工标签"])
    XCTAssertNotNil(coordinator.savedImageDescriptions[item.id])
    XCTAssertEqual(runner.requests.count, 2)
    XCTAssertFalse(coordinator.hasUnfinishedImports)
  }

  @MainActor func testMissingWorkerResponseRemainsRetryableUntilRemoved() async throws {
    let (root, model, coordinator, runner) = try setup(.missing)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let source = root.appendingPathComponent("样例.png")
    try TestRaster.writePNG(to: source, variant: 51)
    let item = try XCTUnwrap(model.saveImportedFile(source)?.item)
    coordinator.dismiss()
    try await finish(coordinator)
    XCTAssertEqual(coordinator.interruptedImportCount, 1)
    XCTAssertTrue(coordinator.canRetryImports)
    coordinator.retryImports()
    try await finish(coordinator)
    XCTAssertEqual(runner.requests.count, 2)
    XCTAssertEqual(coordinator.interruptedImportCount, 1)
    XCTAssertTrue(coordinator.canRetryImports)
    XCTAssertNil(coordinator.labellingReceipt)
    model.remove(item)
    coordinator.dismiss()
    XCTAssertFalse(coordinator.hasUnfinishedImports)
    XCTAssertNil(coordinator.interruptionReason)
    XCTAssertFalse(coordinator.canRetryImports)
    XCTAssertTrue(coordinator.imageTags.isEmpty)
  }

  @MainActor func testResumeAutomaticLabellingSkipsCompletedAndRemovedItemsAndPreservesManualEdits() async throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer {
      runner.beforeResult = nil
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    func add(_ index: Int) throws -> UUID {
      let file = root.appendingPathComponent("海报 \(index).png")
      try TestRaster.writePNG(to: file, width: 80 + index, height: 61)
      return try XCTUnwrap(model.saveImportedFile(file)?.item.id)
    }
    let ids = try (0..<6).map(add)
    runner.beforeResult = {
      if coordinator.metadataActivity == "正在标注 3/6" { coordinator.cancelMetadataGeneration() }
    }
    coordinator.dismiss()
    try await finish(coordinator)
    XCTAssertEqual(Set(coordinator.savedImageDescriptions.keys), Set(ids.prefix(2)))
    XCTAssertEqual(coordinator.pausedImportCount, 4)
    XCTAssertTrue(coordinator.canResumeImports)
    runner.beforeResult = nil
    model.remove(try XCTUnwrap(model.store?.item(withID: ids[2])))
    try coordinator.saveEditedTags(["手动标记"], for: ids[3], expected: nil)
    let fresh = try add(7)
    coordinator.dismiss()
    try await finish(coordinator)
    XCTAssertEqual(runner.requests.last?.images.map(\.id), [fresh.uuidString])
    XCTAssertEqual(coordinator.pausedImportCount, 3)
    XCTAssertEqual(runner.requests.count, 2)
    coordinator.resumeImports()
    XCTAssertFalse(coordinator.canResumeImports)
    coordinator.resumeImports()
    try await finish(coordinator)
    XCTAssertEqual(runner.requests.count, 3)
    XCTAssertEqual(runner.requests.last?.images.map(\.id), ids.suffix(3).map(\.uuidString))
    XCTAssertEqual(coordinator.imageTags[ids[3]], ["手动标记"])
    XCTAssertEqual(coordinator.savedImageDescriptions.count, 6)
    XCTAssertNil(coordinator.savedImageDescriptions[ids[2]])
    XCTAssertEqual(coordinator.pausedImportCount, 0)
    XCTAssertFalse(coordinator.canResumeImports)
  }

  @MainActor func testLargeRunReleasesEachBatchOfSnapshotsBeforePreparingAnother() async throws {
    let (root, model, coordinator, runner) = try setup(.complete, prepareLibrary: { model in
      let store = try XCTUnwrap(model.store)
      let original = try XCTUnwrap(store.items.first.flatMap { store.fileURL(for: $0) })
      XCTAssertTrue(model.attempt {
        for index in 1...16 { try store.importCopy(from: original, title: "示例图 \(index)") }
      })
    })
    defer {
      runner.beforeResult = nil
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    var checked = Set<Int>()
    var progress: [String] = []
    runner.beforeResult = {
      progress.append(try XCTUnwrap(coordinator.metadataActivity))
      guard checked.insert(runner.requests.count).inserted else { return }
      let current = try XCTUnwrap(runner.requests.last)
      XCTAssertTrue(current.images.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
      let earlier = runner.requests.dropLast().flatMap(\.images)
      XCTAssertFalse(earlier.contains { FileManager.default.fileExists(atPath: $0.path) })
    }
    let ids = model.items.map(\.id)
    coordinator.describeGalleryImages(ids)
    try await finish(coordinator)
    XCTAssertEqual(runner.requests.map { $0.images.count }, [8, 8, 1])
    XCTAssertEqual(progress, (1...17).map { "正在标注 \($0)/17" })
    XCTAssertNil(coordinator.metadataActivity)
    XCTAssertEqual(Set(coordinator.savedImageDescriptions.keys), Set(ids))
    XCTAssertFalse(runner.requests.flatMap(\.images).contains { FileManager.default.fileExists(atPath: $0.path) })
    XCTAssertTrue(model.items.allSatisfy { model.url(for: $0) != nil })
  }

  @MainActor func testStopMetadataKeepsFinishedResultsAndCanResumeOnlyMissingItems() async throws {
    let (root, model, coordinator, runner) = try setup(.complete, prepareLibrary: { model in
      let store = try XCTUnwrap(model.store)
      let original = try XCTUnwrap(store.items.first.flatMap { store.fileURL(for: $0) })
      XCTAssertTrue(model.attempt {
        for index in 1...9 { try store.importCopy(from: original, title: "样图 \(index)") }
      })
    })
    defer {
      runner.beforeResult = nil
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let ids = model.items.map(\.id)
    coordinator.describeGalleryImages(ids)
    coordinator.cancelMetadataGeneration()
    try await finish(coordinator)
    XCTAssertTrue(runner.requests.isEmpty)
    XCTAssertNil(coordinator.metadataActivity)
    XCTAssertTrue(coordinator.savedImageDescriptions.isEmpty)
    XCTAssertTrue(coordinator.pinnedDescriptionStatus?.contains("已取消") == true)

    runner.beforeResult = {
      if coordinator.metadataActivity == "正在标注 4/10" { coordinator.cancelMetadataGeneration() }
    }
    coordinator.describeGalleryImages(ids)
    try await finish(coordinator)
    XCTAssertEqual(runner.requests.count, 1)
    XCTAssertEqual(Set(coordinator.savedImageDescriptions.keys), Set(ids.prefix(3)))
    XCTAssertNil(coordinator.metadataActivity)
    XCTAssertTrue(coordinator.pinnedDescriptionStatus?.contains("3/10") == true)
    XCTAssertFalse(runner.requests.flatMap(\.images).contains { FileManager.default.fileExists(atPath: $0.path) })
    XCTAssertTrue(model.items.allSatisfy { model.url(for: $0) != nil })

    runner.beforeResult = nil
    coordinator.describeGalleryImages(ids)
    try await finish(coordinator)
    XCTAssertEqual(runner.requests.last?.images.map(\.id), ids.dropFirst(3).map(\.uuidString))
    XCTAssertEqual(Set(coordinator.savedImageDescriptions.keys), Set(ids))
    XCTAssertNil(coordinator.metadataActivity)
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

  @MainActor func testInspectorRegenerationFollowsTheSelectedItemAndWriteAccess() async throws {
    let (root, model, coordinator, _) = try setup(.complete)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let item = try XCTUnwrap(model.items.first)
    func state(_ id: UUID, issue: LibraryMediaIssue? = nil) -> LibraryRegenerationState {
      LibraryRegenerationState(prompts: coordinator, id: id, issue: issue)
    }
    XCTAssertEqual(state(item.id, issue: .unreadable), .fileIssue(.unreadable))
    XCTAssertEqual(state(item.id, issue: .tooLarge(.images)).help, LibraryMediaIssue.tooLarge(.images).help)
    model.libraryOperationActive = true
    XCTAssertEqual(state(item.id), .cannotSave)
    model.libraryOperationActive = false
    XCTAssertEqual(state(item.id), .ready)
    coordinator.regenerateGalleryAsset(item.id)
    XCTAssertEqual(state(item.id), .generating)
    XCTAssertEqual(state(UUID()), .busy)
    try await finish(coordinator)
    XCTAssertEqual(state(item.id), .ready)
  }

  @MainActor func testStoppingRegenerationBeforePreparationSkipsInferenceAndKeepsTheFile() async throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let image = try XCTUnwrap(model.items.first)
    let url = try XCTUnwrap(model.url(for: image))
    let bytes = try Data(contentsOf: url)
    coordinator.regenerateGalleryAsset(image.id)
    XCTAssertTrue(coordinator.regenerationActivity?.contains(image.title) == true)
    coordinator.stopRegeneration(UUID())
    XCTAssertEqual(coordinator.job, .regenerate(image.id))
    coordinator.stopRegeneration(image.id)
    XCTAssertEqual(coordinator.job, .stoppingRegeneration(image.id))
    XCTAssertTrue(coordinator.isRegeneratingAsset(image.id))
    coordinator.stopRegeneration(image.id)
    try await finish(coordinator)
    XCTAssertTrue(runner.requests.isEmpty)
    XCTAssertNil(coordinator.regeneratingID)
    XCTAssertNil(coordinator.regenerationActivity)
    XCTAssertNil(coordinator.lastRegeneration)
    XCTAssertNil(model.error)
    XCTAssertEqual(model.store?.item(withID: image.id), image)
    XCTAssertEqual(try Data(contentsOf: url), bytes)
    coordinator.regenerateGalleryAsset(image.id)
    try await finish(coordinator)
    XCTAssertEqual(runner.requests.count, 1)
    XCTAssertNotNil(coordinator.lastRegeneration)
  }

  @MainActor func testStoppingVideoRegenerationIgnoresLateOutputAndKeepsPreviousUndo() async throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer {
      runner.beforeResult = nil
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let source = root.appendingPathComponent("保留此视频.mov")
    try await TestVideo.write(to: source)
    XCTAssertTrue(model.attempt { try XCTUnwrap(model.store).importCopy(from: source) })
    let original = try XCTUnwrap(model.items.first { $0.title == source.lastPathComponent })
    runner.resultText = "名称：落日时分\n中文：海边的落日。\n标签：落日、海浪"
    coordinator.regenerateGalleryAsset(original.id)
    try await finish(coordinator)
    let change = try XCTUnwrap(coordinator.lastRegeneration)
    let tags = coordinator.imageTags
    let notes = coordinator.savedImageDescriptions
    runner.resultText = "名称：不该写入\n中文：另一段描述。\n标签：其他"
    // Deliver a result after stop, like a late response from the model process.
    runner.beforeResult = { coordinator.stopRegeneration(original.id) }
    coordinator.regenerateGalleryAsset(original.id)
    try await finish(coordinator)
    XCTAssertNil(model.error)
    XCTAssertNil(coordinator.regeneratingID)
    XCTAssertEqual(coordinator.imageTags, tags)
    XCTAssertEqual(coordinator.savedImageDescriptions, notes)
    XCTAssertEqual(model.store?.item(withID: original.id), change.item)
    XCTAssertEqual(coordinator.lastRegeneration?.id, change.id)
    XCTAssertTrue(coordinator.undoRegeneration(change))
    XCTAssertEqual(model.store?.item(withID: original.id), original)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(model.url(for: original))), try Data(contentsOf: source))
  }

  @MainActor func testInspectorAllowsEditingTagsOnAnImageBeyondTheDecoderLimit() throws {
    let (root, model, coordinator, _) = try setup(.complete)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let item = try XCTUnwrap(model.items.first)
    let file = try XCTUnwrap(model.url(for: item))
    XCTAssertNil(LibraryMediaIssue.check(file, kind: .images))
    let handle = try FileHandle(forWritingTo: file)
    try handle.truncate(atOffset: UInt64(ShelfLimits().maxFileBytes + 1))
    try handle.close()
    XCTAssertEqual(LibraryMediaIssue.check(file, kind: .images), .tooLarge(.images))
    try coordinator.saveEditedTags(["本地原图"], for: item.id, expected: nil)
    XCTAssertEqual(coordinator.imageTags[item.id], ["本地原图"])
  }

  @MainActor func testUndoManualLabelsRestoresMissingAndClearedTagsSeparatelyWithoutRunningTheModel() throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer { coordinator.shutdown(); try? FileManager.default.removeItem(at: root) }
    let item = try XCTUnwrap(model.items.first)
    func reopened() -> PinnedImageDescriptionStore {
      PinnedImageDescriptionStore(root: model.root, writeAccess: { false })
    }
    let first = try coordinator.saveEditedTags(["风景"], for: item.id, expected: nil)
    XCTAssertTrue(coordinator.matchesMetadataEdit(first))
    try coordinator.undoMetadataEdit(first)
    XCTAssertNil(coordinator.imageTags[item.id])
    XCTAssertNil(reopened().tagsByImage[item.id])
    XCTAssertFalse(coordinator.matchesMetadataEdit(first))
    XCTAssertThrowsError(try coordinator.undoMetadataEdit(first))
    try coordinator.saveEditedTags(["相机"], for: item.id, expected: nil)
    try coordinator.saveEditedTags([], for: item.id, expected: ["相机"])
    let edit = try coordinator.saveEditedTags(["摄影"], for: item.id, expected: [])
    try coordinator.undoMetadataEdit(edit)
    XCTAssertEqual(coordinator.imageTags[item.id], [])
    XCTAssertEqual(reopened().tagsByImage[item.id], [])
    XCTAssertEqual(model.items, [item])
    XCTAssertTrue(runner.requests.isEmpty)
  }

  @MainActor func testManualVideoDescriptionSurvivesReopenAndUndoWithoutAModel() async throws {
    let (root, model, c, runner) = try setup(.complete, installedModels: [])
    defer { c.shutdown(); try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("绿色海浪.mov")
    try await TestVideo.write(to: file)
    let clip = try XCTUnwrap(model.saveImportedFile(file)?.item)
    let original = try Data(contentsOf: file)
    try c.saveEditedTags(["海浪", "泡沫"], for: clip.id, expected: nil)
    let first = try XCTUnwrap(model.items.first(where: { $0.id != clip.id }))
    c.present(clip, inLibraryWindow: true)
    XCTAssertTrue(c.editingVideo)
    XCTAssertTrue(c.editingInLibraryWindow)
    XCTAssertEqual(c.descriptionTitle, "视频描述")
    XCTAssertFalse(c.hasDraftEdits)
    c.draft = "  浪花拍到礁石。\r\n固定机位。 "
    c.present(first)
    XCTAssertEqual(c.selectedItem?.id, clip.id)
    XCTAssertTrue(c.canSaveDescription)
    let edit = try XCTUnwrap(c.saveDraft())
    XCTAssertEqual(edit.field, .description)
    XCTAssertFalse(c.canSaveDescription)
    XCTAssertFalse(c.hasDraftEdits)
    XCTAssertEqual(c.draft, "浪花拍到礁石。\n固定机位。")
    c.dismiss()
    let reopened = PinnedImageDescriptionStore(root: model.root, writeAccess: { false })
    XCTAssertEqual(reopened.descriptionsByImage[clip.id], "浪花拍到礁石。\n固定机位。")
    XCTAssertEqual(reopened.tagsByImage[clip.id], ["海浪", "泡沫"])
    XCTAssertNil(reopened.descriptionsByImage[first.id])
    model.shelfQuery = "固定机位"
    XCTAssertEqual(model.filteredItems(in: .videos, imageTags: c.imageTags,
      imageDescriptions: c.savedImageDescriptions).map(\.id), [clip.id])
    c.present(clip)
    XCTAssertEqual(c.savedDescription, reopened.descriptionsByImage[clip.id])
    XCTAssertEqual(c.displayedTags, ["海浪", "泡沫"])
    XCTAssertTrue(c.undoDraftSave(edit))
    XCTAssertFalse(c.undoDraftSave(edit))
    XCTAssertEqual(c.draft, "")
    XCTAssertNil(c.savedImageDescriptions[clip.id])
    XCTAssertEqual(c.imageTags[clip.id], ["海浪", "泡沫"])
    XCTAssertNil(PinnedImageDescriptionStore(root: model.root, writeAccess: { false }).descriptionsByImage[clip.id])
    XCTAssertEqual(model.store?.item(withID: clip.id), clip)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(model.url(for: clip))), original)
    XCTAssertTrue(runner.requests.isEmpty)
  }

  @MainActor func testManualDescriptionKeepsOnlinePreviewAndNeverDownloadsAnOriginal() async throws {
    let dir = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("大图.png")
    try TestRaster.writePNG(to: file, width: 1600, height: 1000)
    let bytes = try Data(contentsOf: file)
    let pipeline = OnlineImagePipeline(root: dir) { _, _ in bytes }
    let (root, model, c, runner) = try setup(.complete, pipeline: pipeline)
    defer { c.shutdown(); model.stopOnlineJobs(); try? FileManager.default.removeItem(at: root) }
    try model.setStorageMode(.online)
    XCTAssertEqual(try c.setAutomaticLabelling(false), .saved)
    let saved = try XCTUnwrap(model.saveImportedFile(file, origin: .web,
      originalImageURL: URL(string: "https://example.invalid/full.png"))?.item)
    c.regenerateGalleryAsset(saved.id)
    try await finish(c)
    await model.onlineQueue?.value
    let item = try XCTUnwrap(model.store?.item(withID: saved.id))
    XCTAssertNotNil(item.onlineImage)
    XCTAssertNil(model.url(for: item))
    let preview = try XCTUnwrap(model.displayURL(for: item))
    let previous = try Data(contentsOf: preview)
    let description = try XCTUnwrap(c.savedImageDescriptions[item.id])
    let tags = c.imageTags
    let count = runner.requests.count
    c.present(item, inLibraryWindow: true)
    XCTAssertEqual(c.selectedFile, preview)
    c.generateDraft()
    XCTAssertFalse(c.isBusy)
    c.draft = "浅色的宣纸"
    let edit = try XCTUnwrap(c.saveDraft())
    c.dismiss()
    XCTAssertTrue(model.downloadingOriginals.isEmpty)
    XCTAssertEqual(c.savedImageDescriptions[item.id], "浅色的宣纸")
    XCTAssertEqual(c.imageTags, tags)
    try c.undoMetadataEdit(edit)
    XCTAssertEqual(c.savedImageDescriptions[item.id], description)
    XCTAssertEqual(c.imageTags, tags)
    XCTAssertEqual(model.store?.item(withID: item.id), item)
    XCTAssertEqual(try Data(contentsOf: preview), previous)
    XCTAssertNil(model.url(for: item))
    XCTAssertEqual(runner.requests.count, count)
  }

  @MainActor func testVideoDescriptionDraftUsesFrameInferenceAndOnlySavesOnRequest() async throws {
    let (root, model, c, runner) = try setup(.complete)
    defer { c.shutdown(); try? FileManager.default.removeItem(at: root) }
    XCTAssertEqual(try c.setAutomaticLabelling(false), .saved)
    let file = root.appendingPathComponent("练习.mov")
    try await TestVideo.write(to: file)
    let clip = try XCTUnwrap(model.saveImportedFile(file)?.item)
    c.present(clip)
    c.generateDraft()
    try await finish(c)
    XCTAssertEqual(runner.requests.count, 1)
    XCTAssertEqual(runner.requests.first?.purpose, .videoMetadata)
    XCTAssertTrue(c.draft.contains("蓝色圆形"))
    XCTAssertTrue(c.hasDraftEdits)
    XCTAssertNil(c.savedImageDescriptions[clip.id])
    XCTAssertNil(c.imageTags[clip.id])
    let saved = try XCTUnwrap(c.saveDraft())
    XCTAssertEqual(c.savedImageDescriptions[clip.id], c.draft)
    XCTAssertTrue(c.imageTags[clip.id]?.contains("圆角玻璃") == true)
    XCTAssertEqual(model.store?.item(withID: clip.id), clip)
    XCTAssertTrue(c.undoDraftSave(saved))
    XCTAssertNil(c.imageTags[clip.id])
    XCTAssertNil(c.savedImageDescriptions[clip.id])
    XCTAssertTrue(c.displayedTags.isEmpty)
    XCTAssertEqual(c.draft, "")
  }

  @MainActor func testManualDescriptionValidationAndSaveUndoDoNotReplaceANewerDraft() throws {
    let (root, model, c, _) = try setup(.complete)
    defer { c.shutdown(); try? FileManager.default.removeItem(at: root) }
    let item = try XCTUnwrap(model.items.first)
    c.present(item)
    for invalid in ["   ", "\n", "a\u{7}b", String(repeating: "蓝", count: 901)] {
      c.draft = invalid
      XCTAssertNotNil(c.draftProblem)
      XCTAssertNil(c.saveDraft())
      XCTAssertNil(c.savedImageDescriptions[item.id])
    }
    c.draft = String(repeating: "蓝", count: 900)
    XCTAssertNil(c.draftProblem)
    let edit = try XCTUnwrap(c.saveDraft())
    c.draft += "\r\n"
    XCTAssertFalse(c.hasDraftEdits)
    XCTAssertNil(c.saveDraft())
    c.draft = "第二版"
    XCTAssertNil(c.notice)
    XCTAssertFalse(c.undoDraftSave(edit))
    XCTAssertEqual(c.draft, "第二版")
    let newer = try XCTUnwrap(c.saveDraft())
    XCTAssertFalse(c.undoDraftSave(edit))
    c.draft += " \r\n"
    XCTAssertFalse(c.hasDraftEdits)
    XCTAssertTrue(c.undoDraftSave(newer))
    XCTAssertEqual(c.savedDescription, String(repeating: "蓝", count: 900))
    XCTAssertEqual(c.draft, c.savedDescription)
  }

  @MainActor func testStaleDescriptionCannotWriteAfterReplacementOrClobberConcurrentMetadata() throws {
    let (root, model, c, _) = try setup(.complete)
    defer { c.shutdown(); try? FileManager.default.removeItem(at: root) }
    let item = try XCTUnwrap(model.items.first)
    c.present(item)
    c.draft = "待保存的草稿"
    try c.importMetadata(tags: ["纸张"], description: "已导入的说明", for: item.id)
    XCTAssertNil(c.saveDraft())
    XCTAssertEqual(c.draft, "待保存的草稿")
    XCTAssertEqual(c.savedImageDescriptions[item.id], "已导入的说明")
    c.dismiss()
    c.present(item)
    c.draft = "新说明"
    let edit = try XCTUnwrap(c.saveDraft())
    let file = try XCTUnwrap(model.url(for: item))
    let data = try Data(contentsOf: file)
    try data.write(to: file, options: .atomic)
    XCTAssertFalse(c.undoDraftSave(edit))
    c.generateDraft()
    XCTAssertFalse(c.isBusy)
    XCTAssertTrue(c.notice?.contains("变化") == true)
    c.draft = "不应写入"
    XCTAssertNil(c.saveDraft())
    XCTAssertEqual(c.savedImageDescriptions[item.id], "新说明")
    XCTAssertEqual(c.imageTags[item.id], ["纸张"])
  }

  @MainActor func testTagUndoOnlyAppliesToTheLatestEditEvenIfTheSameTextReturns() throws {
    let (root, model, coordinator, _) = try setup(.complete)
    defer { coordinator.shutdown(); try? FileManager.default.removeItem(at: root) }
    let item = try XCTUnwrap(model.items.first)
    try coordinator.importMetadata(tags: ["风景", "海岸"], description: "晴天的海岸线", for: item.id)
    let old = try coordinator.saveEditedTags(["海岸", "风景"], for: item.id, expected: ["风景", "海岸"])
    try coordinator.saveEditedTags(["礁石"], for: item.id, expected: ["海岸", "风景"])
    let new = try coordinator.saveEditedTags(["海岸", "风景"], for: item.id, expected: ["礁石"])
    XCTAssertFalse(coordinator.matchesMetadataEdit(old))
    XCTAssertThrowsError(try coordinator.undoMetadataEdit(old))
    XCTAssertTrue(coordinator.matchesMetadataEdit(new))
    try coordinator.undoMetadataEdit(new)
    XCTAssertEqual(coordinator.imageTags[item.id], ["礁石"])
    XCTAssertEqual(coordinator.savedImageDescriptions[item.id], "晴天的海岸线")
    XCTAssertEqual(PinnedImageDescriptionStore(root: model.root, writeAccess: { false }).tagsByImage[item.id], ["礁石"])
  }

  @MainActor func testTagUndoCannotReplaceLaterDescriptionOrAnExternalMetadataChange() throws {
    let (root, model, coordinator, _) = try setup(.complete)
    defer { coordinator.shutdown(); try? FileManager.default.removeItem(at: root) }
    let item = try XCTUnwrap(model.items.first)
    let old = try coordinator.saveEditedTags(["海岸"], for: item.id, expected: nil)
    coordinator.present(item)
    coordinator.draft = "来自另一个编辑器的说明"
    coordinator.saveDraft()
    coordinator.dismiss()
    XCTAssertFalse(coordinator.matchesMetadataEdit(old))
    XCTAssertThrowsError(try coordinator.undoMetadataEdit(old))
    let edit = try coordinator.saveEditedTags(["沙滩"], for: item.id, expected: ["海岸"])
    let external = PinnedImageDescriptionStore(root: model.root, writeAccess: { true })
    try external.replaceTags(["夏天"], for: item.id, expected: ["沙滩"])
    XCTAssertThrowsError(try coordinator.undoMetadataEdit(edit))
    let verified = PinnedImageDescriptionStore(root: model.root, writeAccess: { false })
    XCTAssertEqual(verified.tagsByImage[item.id], ["夏天"])
    XCTAssertEqual(verified.descriptionsByImage[item.id], "来自另一个编辑器的说明")
  }

  @MainActor func testTagUndoChecksTheLocalFileEvenForAReplacementOfTheSameSize() throws {
    let (root, model, coordinator, _) = try setup(.complete)
    defer { coordinator.shutdown(); try? FileManager.default.removeItem(at: root) }
    let item = try XCTUnwrap(model.items.first)
    let file = try XCTUnwrap(model.displayURL(for: item))
    let edit = try coordinator.saveEditedTags(["保留"], for: item.id, expected: nil)
    let data = try Data(contentsOf: file)
    try data.write(to: file, options: .atomic)
    XCTAssertThrowsError(try coordinator.undoMetadataEdit(edit))
    XCTAssertEqual(try Data(contentsOf: file), data)
    XCTAssertEqual(coordinator.imageTags[item.id], ["保留"])
  }

  @MainActor func testGalleryRegenerationReplacesSavedInformationForOnlyTheSelectedImage() async throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let item = try XCTUnwrap(model.items.first)
    let source = try XCTUnwrap(model.url(for: item))
    let siblingSource = root.appendingPathComponent("TEST-sibling.png")
    try TestRaster.writePNG(to: siblingSource, variant: 1)
    XCTAssertTrue(model.attempt {
      try XCTUnwrap(model.store).importCopy(from: siblingSource, title: "其他图片")
    })
    let sibling = try XCTUnwrap(model.items.first { $0.id != item.id })
    coordinator.describeGalleryImages([item.id, sibling.id])
    try await finish(coordinator)
    coordinator.present(item)
    coordinator.draft = "原来的手工描述"
    coordinator.saveDraft()
    try coordinator.saveEditedTags(["旧标签"], for: item.id, expected: coordinator.imageTags[item.id])
    coordinator.dismiss()
    XCTAssertTrue(model.pin(item))
    let previous = PinnedImageDescriptionStore(root: model.root, writeAccess: { true })
    runner.requests.removeAll()

    coordinator.regenerateGalleryAsset(item.id)
    XCTAssertTrue(coordinator.isRegeneratingAsset(item.id))
    coordinator.regenerateGalleryAsset(sibling.id)
    try await finish(coordinator)

    XCTAssertEqual(runner.requests.count, 1)
    XCTAssertEqual(runner.requests.first?.images.map(\.id), [item.id.uuidString])
    XCTAssertFalse(coordinator.isRegeneratingAsset(item.id))
    let stored = try XCTUnwrap(model.items.first { $0.id == item.id })
    XCTAssertEqual(stored.title, "暖黄底上的蓝色玻璃圆形.png")
    XCTAssertEqual(stored.id, item.id)
    XCTAssertEqual(model.url(for: stored), source)
    XCTAssertEqual(model.pinnedImages.first?.title, stored.title)
    XCTAssertEqual(model.items.first { $0.id == sibling.id }, sibling)
    let reopened = PinnedImageDescriptionStore(root: model.root, writeAccess: { true })
    XCTAssertEqual(reopened.tagsByImage[item.id], ["插画", "平面几何", "圆角玻璃", "反光", "暖黄"])
    XCTAssertTrue(reopened.descriptionsByImage[item.id]?.contains("蓝色圆形") == true)
    XCTAssertEqual(reopened.tagsByImage[sibling.id], previous.tagsByImage[sibling.id])
    XCTAssertEqual(reopened.descriptionsByImage[sibling.id], previous.descriptionsByImage[sibling.id])
    let reopenedShelf = try ShelfStore(root: try XCTUnwrap(model.store?.root), createIfMissing: false)
    XCTAssertEqual(reopenedShelf.items.first { $0.id == item.id }, stored)
  }

  @MainActor func testLargeLocalVideoRegenerationUsesFramesInsteadOfLoadingWholeFile() async throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let video = root.appendingPathComponent("large.mov")
    try await TestVideo.write(to: video)
    try TestVideo.appendFreeSpace(to: video)
    XCTAssertTrue(model.attempt { try XCTUnwrap(model.store).importCopy(from: video) })
    let item = try XCTUnwrap(model.items.first { $0.title == video.lastPathComponent })
    XCTAssertNil(LibraryMediaIssue.check(model.url(for: item), kind: .videos))
    runner.resultText = "名称：灰阶短片\n中文：画面从灰暗逐渐变亮。\n标签：灰阶、光线变化"
    coordinator.regenerateGalleryAsset(item.id)
    try await finish(coordinator)
    XCTAssertNil(model.error)
    let input = try XCTUnwrap(runner.requests.first?.images.first)
    XCTAssertEqual(input.additionalVideoFramePaths?.count, 3)
    XCTAssertEqual(coordinator.imageTags[item.id], ["灰阶", "光线变化"])
    XCTAssertEqual(model.items.first { $0.id == item.id }?.title, "灰阶短片.mov")
  }

  @MainActor func testGalleryRegenerationRenamesAnExistingVideoAndReplacesItsMetadata() async throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let sibling = try XCTUnwrap(model.items.first)
    try coordinator.saveEditedTags(["其他标签"], for: sibling.id, expected: nil)
    let video = root.appendingPathComponent("视频原名.mov")
    try await TestVideo.write(to: video)
    XCTAssertTrue(model.attempt {
      try XCTUnwrap(model.store).importCopy(from: video)
    })
    let item = try XCTUnwrap(model.items.first { $0.title == video.lastPathComponent })
    let storedFile = try XCTUnwrap(model.url(for: item))
    XCTAssertNil(item.autoDescribeVideo)

    runner.resultText = "名称：原来的视频名称\n中文：原来的视频描述。\n标签：原标签"
    coordinator.regenerateGalleryAsset(item.id)
    try await finish(coordinator)
    XCTAssertEqual(coordinator.savedImageDescriptions[item.id], "原来的视频描述。")
    runner.requests.removeAll()
    runner.resultText = "名称：暗灰过渡短片.mp4\n中文：画面从灰暗逐渐变亮。\n标签：灰阶、光线变化"
    runner.beforeResult = { [weak runner] in
      let request = try XCTUnwrap(runner?.requests.last)
      let input = try XCTUnwrap(request.images.first)
      XCTAssertTrue(request.instruction(for: input).contains("名称："))
      let extraPaths = try XCTUnwrap(input.additionalVideoFramePaths)
      XCTAssertEqual(extraPaths.count, 3)
      for path in [input.path] + extraPaths {
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
      }
    }
    coordinator.regenerateGalleryAsset(item.id)
    XCTAssertTrue(coordinator.isRegeneratingAsset(item.id))
    try await finish(coordinator)

    XCTAssertEqual(runner.requests.map { $0.images.map(\.id) }, [[item.id.uuidString]])
    XCTAssertEqual(runner.requests.first?.purpose, .videoMetadata)
    XCTAssertFalse(coordinator.isRegeneratingAsset(item.id))
    XCTAssertNil(model.error)
    let renamed = try XCTUnwrap(model.items.first { $0.id == item.id })
    XCTAssertEqual(renamed.title, "暗灰过渡短片.mov")
    XCTAssertEqual(renamed.originalVideoTitle, video.lastPathComponent)
    XCTAssertEqual(renamed.filename, item.filename)
    XCTAssertEqual(model.url(for: renamed), storedFile)
    XCTAssertEqual(try Data(contentsOf: storedFile), try Data(contentsOf: video))
    XCTAssertEqual(model.items.first { $0.id == sibling.id }, sibling)
    let reopenedShelf = try ShelfStore(root: try XCTUnwrap(model.store?.root), createIfMissing: false)
    XCTAssertEqual(reopenedShelf.items.first { $0.id == item.id }, renamed)
    for query in ["暗灰过渡短片", video.lastPathComponent] {
      model.shelfQuery = query
      XCTAssertEqual(model.filteredItems(in: .videos).map(\.id), [item.id])
    }
    let reopened = PinnedImageDescriptionStore(root: model.root, writeAccess: { true })
    XCTAssertEqual(reopened.tagsByImage[item.id], ["灰阶", "光线变化"])
    XCTAssertEqual(reopened.descriptionsByImage[item.id], "画面从灰暗逐渐变亮。")
    XCTAssertEqual(reopened.titlesByImage[item.id], "暗灰过渡短片")
    XCTAssertEqual(reopened.tagsByImage[sibling.id], ["其他标签"])
    XCTAssertNil(reopened.descriptionsByImage[sibling.id])
  }

  func testGenerationComparisonOnlyListsWhatChangedIncludingTagOrder() {
    typealias Changes = LibraryGenerationChanges
    let before = Changes.Version(name: "海报.png", tags: ["夜景", "海报"], description: nil)
    let order = Changes.Version(name: before.name, tags: before.tags.reversed(), description: nil)
    let renamed = Changes.Version(name: "新海报.png", tags: before.tags, description: nil)
    let note = Changes.Version(name: before.name, tags: before.tags, description: "暮色中的霓虹。")
    let tags = Changes.Version(name: before.name, tags: ["夜景", "玻璃"], description: nil)
    XCTAssertEqual(Changes(before: before, current: before).fields, [])
    XCTAssertEqual(Changes(before: before, current: order).fields, ["标签顺序"])
    XCTAssertEqual(Changes(before: before, current: renamed).fields, ["名称"])
    XCTAssertEqual(Changes(before: before, current: note).fields, ["描述"])
    XCTAssertEqual(Changes(before: before, current: tags).fields, ["标签"])
    XCTAssertEqual(Changes(before: before, current: tags).help, "对比生成前后的标签")
  }

  @MainActor func testUndoGenerationRestoresImageNameManualEditsPinsAndDiskWithoutTouchingOtherItems() async throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let image = try XCTUnwrap(model.items.first)
    let file = try XCTUnwrap(model.url(for: image))
    let bytes = try Data(contentsOf: file)
    let other = root.appendingPathComponent("sibling.png")
    try TestRaster.writePNG(to: other, variant: 1)
    XCTAssertTrue(model.attempt { try XCTUnwrap(model.store).importCopy(from: other) })
    let sibling = try XCTUnwrap(model.items.first { $0.id != image.id })
    XCTAssertTrue(model.pin(image))
    let tags = ["原稿", "手绘", "展览", "右侧", "日本", "摄影", "海报"]
    try coordinator.saveEditedTags(tags, for: image.id, expected: nil)
    coordinator.present(image)
    coordinator.draft = "我在做展览时保存的原始说明。"
    coordinator.saveDraft()
    coordinator.dismiss()
    let previous = coordinator.savedImageDescriptions[image.id]
    coordinator.regenerateGalleryAsset(image.id)
    try await finish(coordinator)
    let change = try XCTUnwrap(coordinator.lastRegeneration)
    XCTAssertEqual(change.item.id, image.id)
    XCTAssertNotEqual(change.item.title, image.title)
    let review = change.comparison
    XCTAssertEqual(review.fields, ["名称", "标签", "描述"])
    XCTAssertEqual(review.before, .init(name: image.title, tags: tags, description: previous))
    XCTAssertEqual(review.current, .init(name: change.item.title, tags: try XCTUnwrap(coordinator.imageTags[image.id]),
      description: coordinator.savedImageDescriptions[image.id]))
    XCTAssertEqual(runner.requests.count, 1)
    XCTAssertEqual(model.pinnedImages.first?.title, change.item.title)
    try coordinator.saveEditedTags(["另一张"], for: sibling.id, expected: nil)
    model.libraryOperationActive = true
    XCTAssertFalse(coordinator.undoRegeneration(change))
    model.libraryOperationActive = false
    XCTAssertTrue(coordinator.canUndoRegeneration(change))
    XCTAssertTrue(coordinator.undoRegeneration(change))
    XCTAssertFalse(coordinator.undoRegeneration(change))
    XCTAssertNil(coordinator.lastRegeneration)
    XCTAssertEqual(model.store?.item(withID: image.id), image)
    XCTAssertEqual(model.pinnedImages.first?.title, image.title)
    XCTAssertEqual(coordinator.imageTags[image.id], tags)
    XCTAssertEqual(coordinator.savedImageDescriptions[image.id], previous)
    XCTAssertEqual(coordinator.imageTags[sibling.id], ["另一张"])
    XCTAssertEqual(try Data(contentsOf: file), bytes)
    let saved = PinnedImageDescriptionStore(root: model.root, writeAccess: { true })
    XCTAssertTrue(saved.readable)
    XCTAssertNil(saved.titlesByImage[image.id])
    XCTAssertEqual(saved.tagsByImage, coordinator.imageTags)
    XCTAssertEqual(saved.descriptionsByImage, coordinator.savedImageDescriptions)
    let shelf = try ShelfStore(root: XCTUnwrap(model.store?.root), createIfMissing: false)
    XCTAssertEqual(shelf.item(withID: image.id), image)
    XCTAssertEqual(runner.requests.count, 1)
  }

  @MainActor func testOnlyTheLatestVideoGenerationCanBeUndone() async throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let source = root.appendingPathComponent("广场 · 第一版.mov")
    try await TestVideo.write(to: source)
    XCTAssertTrue(model.attempt { try XCTUnwrap(model.store).importCopy(from: source) })
    let video = try XCTUnwrap(model.items.first { $0.title == source.lastPathComponent })
    let file = try XCTUnwrap(model.url(for: video))
    let bytes = try Data(contentsOf: file)
    runner.resultText = "名称：广场上的长影\n中文：夕阳投下长长的影子。\n标签：夕阳、广场"
    coordinator.regenerateGalleryAsset(video.id)
    try await finish(coordinator)
    let first = try XCTUnwrap(coordinator.lastRegeneration)
    let tags = coordinator.imageTags[video.id]
    let description = coordinator.savedImageDescriptions[video.id]
    runner.resultText = "名称：傍晚街景\n中文：街道上是金色的光影。\n标签：街景、暖色"
    coordinator.regenerateGalleryAsset(video.id)
    try await finish(coordinator)
    let second = try XCTUnwrap(coordinator.lastRegeneration)
    XCTAssertEqual(first.comparison.before, .init(name: video.title, tags: [], description: nil))
    XCTAssertEqual(second.comparison.before, first.comparison.current)
    XCTAssertEqual(second.comparison.current.name, second.item.title)
    XCTAssertEqual(second.comparison.current.description, coordinator.savedImageDescriptions[video.id])
    XCTAssertEqual(second.comparison.current.tags, coordinator.imageTags[video.id])
    XCTAssertFalse(coordinator.undoRegeneration(first))
    XCTAssertEqual(model.store?.item(withID: video.id), second.item)
    XCTAssertTrue(coordinator.undoRegeneration(second))
    XCTAssertEqual(model.store?.item(withID: video.id), first.item)
    XCTAssertEqual(coordinator.imageTags[video.id], tags)
    XCTAssertEqual(coordinator.savedImageDescriptions[video.id], description)
    XCTAssertEqual(try Data(contentsOf: file), bytes)
    let saved = PinnedImageDescriptionStore(root: model.root, writeAccess: { true })
    XCTAssertEqual(saved.savedVideoTitle(for: video.id), "广场上的长影")
    XCTAssertEqual(runner.requests.count, 2)
  }

  @MainActor func testUndoGenerationRejectsANewerEditOrReplacedFile() async throws {
    let (root, model, coordinator, _) = try setup(.complete)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let image = try XCTUnwrap(model.items.first)
    coordinator.regenerateGalleryAsset(image.id)
    try await finish(coordinator)
    let first = try XCTUnwrap(coordinator.lastRegeneration)
    try coordinator.saveEditedTags(["新项目"], for: image.id, expected: coordinator.imageTags[image.id])
    XCTAssertNil(coordinator.lastRegeneration)
    XCTAssertFalse(coordinator.undoRegeneration(first))
    XCTAssertEqual(coordinator.imageTags[image.id], ["新项目"])

    coordinator.regenerateGalleryAsset(image.id)
    try await finish(coordinator)
    let second = try XCTUnwrap(coordinator.lastRegeneration)
    let file = try XCTUnwrap(model.url(for: second.item))
    try Data("replacement".utf8).write(to: file, options: .atomic)
    XCTAssertFalse(coordinator.undoRegeneration(second))
    XCTAssertNil(coordinator.lastRegeneration)
    XCTAssertEqual(model.store?.item(withID: image.id), second.item)
    XCTAssertEqual(try Data(contentsOf: file), Data("replacement".utf8))
  }

  @MainActor func testUndoGenerationRestoresAbsentEntryAndGuardsChangesFromAnotherWriter() throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = PinnedImageDescriptionStore(root: root, writeAccess: { true })
    let id = UUID()
    let saved = try store.replaceGeneratedMetadata(
      tags: ["插画"], description: "三角形", title: "蓝色背景", for: id,
      expectedTags: nil, expectedDescription: nil, applyTitle: {})
    XCTAssertThrowsError(try store.undo(saved) { throw ShelfError.staleItem })
    XCTAssertTrue(store.matches(saved))
    let reloaded = PinnedImageDescriptionStore(root: root, writeAccess: { true })
    XCTAssertEqual(reloaded.tagsByImage[id], ["插画"])
    try store.undo(saved) {}
    XCTAssertNil(store.tagsByImage[id])
    XCTAssertNil(store.titlesByImage[id])
    XCTAssertNil(store.descriptionsByImage[id])
    XCTAssertThrowsError(try store.undo(saved) { XCTFail("Repeated undo") })

    let next = try store.replaceGeneratedMetadata(
      tags: ["插画"], description: "三角形", title: "蓝色背景", for: id,
      expectedTags: nil, expectedDescription: nil, applyTitle: {})
    let writer = PinnedImageDescriptionStore(root: root, writeAccess: { true })
    try writer.replaceTags(["新标签"], for: id, expected: ["插画"])
    XCTAssertThrowsError(try store.undo(next) { XCTFail("Outdated metadata must not change the title") })
    let after = PinnedImageDescriptionStore(root: root, writeAccess: { true })
    XCTAssertEqual(after.tagsByImage[id], ["新标签"])
  }

  @MainActor func testGalleryRegenerationWithIncompleteOutputKeepsSavedInformation() async throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let item = try XCTUnwrap(model.items.first)
    coordinator.describeGalleryImages([item.id])
    try await finish(coordinator)
    let before = PinnedImageDescriptionStore(root: model.root, writeAccess: { true })
    runner.resultText = "名称：新生成的名称\n中文：新生成的图片描述。"

    coordinator.regenerateGalleryAsset(item.id)
    try await finish(coordinator)

    XCTAssertNotNil(model.error)
    XCTAssertEqual(model.items.first, item)
    let after = PinnedImageDescriptionStore(root: model.root, writeAccess: { true })
    XCTAssertEqual(after.tagsByImage, before.tagsByImage)
    XCTAssertEqual(after.descriptionsByImage, before.descriptionsByImage)
    XCTAssertEqual(after.titlesByImage, before.titlesByImage)
  }

  @MainActor func testRegenerationRollsBackImageMetadataWhenWritingTitleFails() throws {
    let (root, model, coordinator, _) = try setup(.complete)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let id = try XCTUnwrap(model.items.first?.id)
    let store = PinnedImageDescriptionStore(root: model.root, writeAccess: { true })
    try store.merge([id: ["原标签"]], descriptions: [id: "原描述"],
      titles: [id: "原始名称"], eligibleIDs: [id], existingFiles: [id])

    XCTAssertThrowsError(try store.replaceGeneratedMetadata(
      tags: ["新标签"], description: "新描述", title: "新名称", for: id,
      expectedTags: ["原标签"], expectedDescription: "原描述"
    ) { throw CocoaError(.fileWriteNoPermission) })

    let reopened = PinnedImageDescriptionStore(root: model.root, writeAccess: { true })
    XCTAssertEqual(store.tagsByImage[id], ["原标签"])
    XCTAssertEqual(reopened.tagsByImage[id], ["原标签"])
    XCTAssertEqual(reopened.descriptionsByImage[id], "原描述")
    XCTAssertEqual(reopened.titlesByImage[id], "原始名称")
  }

  @MainActor func testGalleryRegenerationPreservesTagsEditedWhileInferenceRuns() async throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let item = try XCTUnwrap(model.items.first)
    runner.beforeResult = { [weak coordinator] in
      try coordinator?.saveEditedTags(["手工标签"], for: item.id, expected: nil)
    }

    coordinator.regenerateGalleryAsset(item.id)
    try await finish(coordinator)

    XCTAssertNotNil(model.error)
    XCTAssertEqual(model.items.first, item)
    XCTAssertEqual(coordinator.imageTags[item.id], ["手工标签"])
    XCTAssertNil(coordinator.savedImageDescriptions[item.id])
  }

  @MainActor func testVideoRegenerationKeepsSavedNameAndDescriptionWhenTagsChangeDuringInference() async throws {
    let (root, model, coordinator, runner) = try setup(.complete)
    defer {
      coordinator.shutdown()
      try? FileManager.default.removeItem(at: root)
    }
    let video = root.appendingPathComponent("视频原名.mov")
    try await TestVideo.write(to: video)
    let item = try XCTUnwrap(model.saveImportedFile(video, editedCopy: true)?.item)
    runner.resultText = "名称：原来的视频名称\n中文：原来的视频描述。\n标签：原标签"
    coordinator.regenerateGalleryAsset(item.id)
    try await finish(coordinator)
    let original = try XCTUnwrap(model.items.first { $0.id == item.id })
    XCTAssertEqual(original.title, "原来的视频名称.mov")

    runner.resultText = "名称：暗灰过渡短片\n中文：画面从灰暗逐渐变亮。\n标签：灰阶、光线变化"
    runner.beforeResult = { [weak coordinator] in
      try XCTUnwrap(coordinator).saveEditedTags(["手工标签"], for: item.id, expected: ["原标签"])
    }
    coordinator.regenerateGalleryAsset(item.id)
    try await finish(coordinator)

    XCTAssertNotNil(model.error)
    XCTAssertEqual(model.items.first { $0.id == item.id }, original)
    let reopened = PinnedImageDescriptionStore(root: model.root, writeAccess: { true })
    XCTAssertEqual(reopened.tagsByImage[item.id], ["手工标签"])
    XCTAssertEqual(reopened.descriptionsByImage[item.id], "原来的视频描述。")
    XCTAssertEqual(reopened.titlesByImage[item.id], "原来的视频名称")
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
