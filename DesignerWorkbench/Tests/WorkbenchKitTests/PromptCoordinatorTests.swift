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
  var resultText: String?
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
            imageID: image.id, round: 1, text: resultText ?? generated,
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
        XCTAssertEqual(item.title, "暖黄底上的蓝色玻璃圆形.png")
        let reopened = WorkbenchModel(root: model.root)
        let metadata = PinnedImageDescriptionStore(root: model.root, writeAccess: { false })
        reopened.shelfQuery = "找一张暖黄色背景上有蓝色圆形的图片"
        XCTAssertEqual(reopened.filteredItems(in: .images, imageTags: metadata.tagsByImage,
          imageDescriptions: metadata.descriptionsByImage).map(\.id), [id])
      } else {
        XCTAssertNil(item.onlineImage)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(model.url(for: item))), bytes)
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

  @MainActor func testInstallFromPendingImportSurvivesDescriptionDismissal() async throws {
    var downloadCount = 0
    let bytes = Self.modelFixtureBytes
    let (root, model, coordinator, runner) = try setup(
      .complete, installedModels: [], downloadArtifact: { source, destination, size, progress in
        downloadCount += 1
        XCTAssertTrue(PromptDownloadPolicy.trusted(source))
        XCTAssertEqual(size, Int64(bytes.count))
        try bytes.write(to: destination)
        progress(size)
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
    coordinator.download()
    coordinator.dismiss()
    try await finish(coordinator)

    XCTAssertEqual(downloadCount, 1)
    XCTAssertEqual(coordinator.modelInstallation, .completed)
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
        progress(size)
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

  @MainActor func testCancelModelDownloadCleansTheStage() async throws {
    var downloadStarted = false
    let bytes = Self.modelFixtureBytes
    let (root, model, coordinator, _) = try setup(
      .complete, installedModels: [], downloadArtifact: { _, destination, _, _ in
        try bytes.write(to: destination)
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
    while !downloadStarted && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertTrue(downloadStarted)

    coordinator.cancel()
    try await finish(coordinator)

    XCTAssertEqual(coordinator.modelInstallation, .cancelled)
    XCTAssertFalse(coordinator.installed)
    XCTAssertTrue(coordinator.canInstallModel)
    let models = root.appendingPathComponent("models")
    XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: models.path)
      .contains { $0.hasPrefix("download-") })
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
