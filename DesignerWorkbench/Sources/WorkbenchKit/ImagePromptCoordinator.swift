import Combine
import Foundation
import IslandCore
import PromptInferenceProtocol
import SwiftUI

@MainActor public final class ImagePromptCoordinator: ObservableObject {
  enum Job: Equatable { case automatic, pinned, gallery, draft, download, regenerate(UUID) }

  public enum PinDescriptionAction: Equatable {
    case generate, showInstallation, cancel, disabled(String)
  }

  enum ModelInstallation: Equatable {
    case idle, downloading(Double), verifying, installing, failed(String), cancelled, completed
  }

  typealias ModelArtifactDownload = (
    URL, URL, Int64, @escaping @Sendable (Int64) -> Void
  ) async throws -> Void

  static let modelID = PromptModelID.qwen352b4bit
  @Published public var showing = false
  private(set) var editingInLibraryWindow = false
  @Published private(set) var selectedItem: ShelfItem?
  @Published var editingTagsFor: ShelfItem?
  @Published private(set) var imageTags: [UUID: [String]]
  @Published private(set) var savedImageDescriptions: [UUID: String]
  @Published public private(set) var pinnedDescriptionStatus: String?
  @Published private(set) var job: Job?
  @Published private(set) var installed: Bool
  @Published private(set) var notice: String?
  @Published private(set) var modelInstallation: ModelInstallation = .idle
  @Published private var modelInstallationOffered = false
  @Published var draft = ""
  @Published private(set) var savedDescription: String?

  private weak var model: WorkbenchModel?
  private let store: PromptModelStore
  private let manifest: (PromptModelID) -> PromptModelManifest
  private let writeAccess: () -> Bool
  private let downloadArtifact: ModelArtifactDownload
  private var installationAttempt: UUID?
  private let runner: any PromptInferenceRunning
  private let descriptionStore: PinnedImageDescriptionStore
  private var importObservation: AnyCancellable?
  private var attemptedImports = Set<UUID>()
  private var task: Task<Void, Never>?
  private var watchdog: Task<Void, Never>?
  private var deadline: ContinuousClock.Instant?
  private var timedOut = false
  private var draftTags: [String]?
  private var draftSource: Source?
  private let clock = ContinuousClock()

  var available: Bool { runner.available }
  var isBusy: Bool { job != nil }
  var canWriteModel: Bool { writeAccess() }
  var canInstallModel: Bool { !isBusy && available && canWriteModel && !installed }
  var showsModelInstallation: Bool { (!installed && modelInstallationOffered) || modelInstallation != .idle }
  var modelDownloadSize: String {
    ByteCountFormatter.string(fromByteCount: manifest(Self.modelID).bytes, countStyle: .file)
  }
  var modelSourceURL: URL {
    let model = Self.modelID
    return URL(string: "https://huggingface.co/\(model.repository)/tree/\(model.revision)")!
  }
  public var isDescribingPinnedImages: Bool { job == .pinned }
  var isProcessingImports: Bool { job == .automatic }
  var isGeneratingMetadata: Bool { isDescribingPinnedImages || isProcessingImports || job == .gallery }
  public var pinDescriptionAction: PinDescriptionAction {
    if isDescribingPinnedImages { return .cancel }
    guard let model, !model.pinnedImages.isEmpty else { return .disabled("暂无固定图片") }
    guard !isBusy else { return .disabled("本地模型正在处理其他任务") }
    let pins = savedPins(in: model)
    guard !pins.isEmpty else {
      let waiting = model.pinnedImages.contains { model.isPendingClipboardPin($0.id) }
      return .disabled(waiting ? "图片入库后可生成标签和描述" : "找不到固定图片")
    }
    guard pins.contains(where: { needsMetadata($0) || needsContentTitle($0) }) else {
      return .disabled("固定图片的信息已齐全")
    }
    guard available else { return .disabled("本地推理组件不可用") }
    guard mayEditTags else { return .disabled("当前无法保存标签和描述") }
    return installed ? .generate : .showInstallation
  }
  func isRegeneratingAsset(_ id: UUID) -> Bool { job == .regenerate(id) }
  var mayEditTags: Bool { model?.mayWrite == true && descriptionStore.readable && writeAccess() }
  var canSaveDescription: Bool {
    guard mayEditTags, let selectedItem, PinnedImageDescriptionStore.cleanDescription(draft) != nil
    else { return false }
    return draft != (savedDescription ?? "") || (imageTags[selectedItem.id] == nil && draftTags != nil)
  }
  func copySelectedImage() {
    if let selectedItem { model?.copyImage(selectedItem) }
  }
  var selectedFile: URL? { selectedItem.flatMap { model?.url(for: $0) } }
  var displayedTags: [String] { selectedItem.flatMap { imageTags[$0.id] } ?? draftTags ?? [] }

  init(
    model: WorkbenchModel, root: URL, writeAccess: @escaping () -> Bool,
    runner: any PromptInferenceRunning = BundledPromptInferenceRunner(),
    manifest: @escaping (PromptModelID) -> PromptModelManifest = PromptModelCatalog.manifest,
    downloadArtifact: @escaping ModelArtifactDownload = { url, destination, size, progress in
      try await PromptArtifactDownloader().download(from: url, to: destination, size: size, progress: progress)
    }
  ) {
    self.model = model
    self.manifest = manifest
    let store = PromptModelStore(root: root, mayWrite: writeAccess, manifest: manifest)
    self.store = store
    self.writeAccess = writeAccess
    self.downloadArtifact = downloadArtifact
    self.runner = runner
    let descriptions = PinnedImageDescriptionStore(root: model.root, writeAccess: writeAccess)
    descriptionStore = descriptions
    imageTags = descriptions.tagsByImage
    savedImageDescriptions = descriptions.descriptionsByImage
    installed = store.isInstalled(Self.modelID)
    importObservation = model.$items.receive(on: RunLoop.main).sink { [weak self] _ in
      self?.processImportedMedia()
    }
  }

  func present(_ item: ShelfItem, inLibraryWindow: Bool = false) {
    guard let model, model.items.contains(item), model.canPin(item) else { return }
    selectedItem = item
    savedDescription = savedImageDescriptions[item.id]
    draft = savedDescription ?? ""
    draftTags = nil
    draftSource = source(for: item)
    notice = nil
    installed = store.isInstalled(Self.modelID)
    editingInLibraryWindow = inLibraryWindow
    showing = true
  }

  func descriptionPresentation(inLibraryWindow: Bool) -> Binding<Bool> {
    Binding(
      get: { self.showing && self.editingInLibraryWindow == inLibraryWindow },
      set: { if !$0 && self.showing && self.editingInLibraryWindow == inLibraryWindow { self.dismiss() } })
  }

  func dismiss() {
    showing = false
    if job == .draft { cancel() }
    selectedItem = nil
    draftSource = nil
    processImportedMedia()
  }

  func shutdown() {
    importObservation = nil
    cancel()
  }

  func cancel() {
    task?.cancel()
    runner.cancel()
  }

  private func start(_ job: Job, run: @escaping @MainActor (ImagePromptCoordinator) async -> Void) {
    self.job = job
    timedOut = false
    task = Task { @MainActor [weak self] in
      guard let self else { return }
      await run(self)
      self.watchdog?.cancel()
      self.watchdog = nil
      self.deadline = nil
      self.installed = self.store.isInstalled(Self.modelID)
      self.job = nil
      self.task = nil
      self.processImportedMedia(allowWhileEditing: job == .download && self.installed)
    }
  }

  func download() {
    guard canInstallModel else { return }
    let attempt = UUID()
    installationAttempt = attempt
    modelInstallation = .downloading(0)
    start(.download) { coordinator in
      let id = Self.modelID
      var stage: URL?
      defer {
        if let stage { coordinator.store.cleanupStage(stage, model: id) }
        coordinator.installationAttempt = nil
      }
      do {
        let manifest = coordinator.manifest(id)
        try coordinator.store.checkInstallDestination(id)
        let parent = coordinator.store.root.deletingLastPathComponent()
        let capacity = try parent.resourceValues(forKeys: [
          .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
        ])
        let free = capacity.volumeAvailableCapacityForImportantUsage
          ?? capacity.volumeAvailableCapacity.map(Int64.init)
        guard let free else { throw CocoaError(.fileReadUnknown) }
        guard free >= manifest.bytes * 2 + 512_000_000 else { throw CocoaError(.fileWriteOutOfSpace) }
        let directory = try coordinator.store.makeStage(id)
        stage = directory
        var completed: Int64 = 0
        for file in manifest.files {
          try Task.checkCancellation()
          guard let url = manifest.downloadURL(file) else { throw CocoaError(.fileReadCorruptFile) }
          let before = completed
          let destination = directory.appendingPathComponent(file.name)
          try await coordinator.downloadArtifact(url, destination, file.size) { [weak coordinator] bytes in
            Task { @MainActor [weak coordinator] in
              guard let coordinator, coordinator.installationAttempt == attempt,
                case let .downloading(current) = coordinator.modelInstallation
              else { return }
              let received = before + max(0, min(bytes, file.size))
              let fraction = Double(received) / Double(manifest.bytes)
              if fraction > current { coordinator.modelInstallation = .downloading(fraction) }
            }
          }
          completed += file.size
        }
        try Task.checkCancellation()
        coordinator.modelInstallation = .verifying
        try await coordinator.offMain {
          for file in manifest.files {
            try file.verify(directory.appendingPathComponent(file.name))
          }
        }
        try Task.checkCancellation()
        coordinator.modelInstallation = .installing
        try coordinator.store.install(directory, model: id)
        stage = nil
        coordinator.attemptedImports.removeAll()
        coordinator.modelInstallation = .completed
      } catch is CancellationError {
        coordinator.modelInstallation = .cancelled
      } catch {
        coordinator.modelInstallation = .failed(coordinator.modelInstallationMessage(error))
      }
    }
  }

  func dismissModelInstallationNotice() {
    switch modelInstallation {
    case .failed, .cancelled, .completed: modelInstallation = .idle
    default: break
    }
  }

  private func modelInstallationMessage(_ error: Error) -> String {
    if let download = error as? PromptArtifactDownloadError {
      switch download {
      case .httpStatus(let code): return "模型服务器暂时无法下载（HTTP \(code)），请重试。"
      case .untrustedSource: return "下载来源验证失败，请重试。"
      case .invalidFile: return "下载文件不完整，请重新下载。"
      }
    }
    if error is URLError {
      return "无法连接模型服务器，请检查网络后重试。"
    }
    switch (error as? CocoaError)?.code {
    case .fileWriteOutOfSpace:
      let bytes = manifest(Self.modelID).bytes * 2 + 512_000_000
      let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
      return "磁盘空间不足，安装时需要约 \(size) 可用空间。"
    case .fileReadCorruptFile: return "模型文件校验失败，请重新下载。"
    case .fileWriteNoPermission: return "模型目录无法写入，请检查灵感库是否有写入权限。"
    default: return "无法安装模型：\(error.localizedDescription)"
    }
  }

  func removeModel() {
    guard !isBusy, writeAccess() else { return }
    do {
      try store.remove(Self.modelID)
      installed = false
      modelInstallation = .idle
      notice = "本地模型已移除。"
    } catch {
      notice = "无法移除模型：\(error.localizedDescription)"
    }
  }

  func saveEditedTags(_ tags: [String], for id: UUID, expected: [String]?) throws {
    guard mayEditTags, let model, let item = model.items.first(where: { $0.id == id }),
      ShelfGalleryCategory.kind(of: item).supportsTags, model.displayURL(for: item) != nil
    else { throw CocoaError(.fileWriteNoPermission) }
    try descriptionStore.replaceTags(tags, for: id, expected: expected)
    publishMetadata()
  }

  func importMetadata(tags: [String], description: String?, for id: UUID) throws {
    guard mayEditTags, let model, model.items.contains(where: { $0.id == id })
    else { throw CocoaError(.fileWriteNoPermission) }
    try descriptionStore.mergeImported(tags: tags, description: description, for: id)
    publishMetadata()
  }

  func generateDraft() {
    guard !isBusy, mayEditTags, available, installed, let item = selectedItem,
      let source = source(for: item) else { return }
    notice = "正在生成描述和标签…"
    start(.draft) { coordinator in
      do {
        var result: ImageMetadataRecipe.Result?
        try await coordinator.infer([source]) { results in result = results[item.id] }
        try Task.checkCancellation()
        guard coordinator.selectedItem?.id == item.id, let result,
          let description = result.description.flatMap(PinnedImageDescriptionStore.cleanDescription)
        else { throw PromptRunError.protocolFailure }
        coordinator.draftTags = result.tags
        coordinator.draft = description
        coordinator.draftSource = source
        coordinator.notice = nil
      } catch {
        coordinator.notice = coordinator.failureMessage(error)
      }
    }
  }

  func saveDraft() {
    guard canSaveDescription, let source = draftSource, source.id == selectedItem?.id,
      isCurrent(source) else {
      notice = "图片已变化，请重新打开后保存。"
      return
    }
    do {
      try descriptionStore.replaceDescription(draft, for: source.id, expected: savedDescription,
        suggestedTags: draftTags)
      draftTags = nil
      publishMetadata()
      savedDescription = savedImageDescriptions[source.id]
      draft = savedDescription ?? ""
      notice = "已保存图片描述。"
    } catch {
      notice = "无法保存描述：\(error.localizedDescription)"
    }
  }

  private struct Source: Sendable {
    let id: UUID
    let title: String
    let file: URL
    let version: ThumbnailFileVersion
    let isVideo: Bool
  }

  private func source(for item: ShelfItem, includeVideos: Bool = false) -> Source? {
    let kind = ShelfGalleryCategory.kind(of: item)
    guard kind == .images || (includeVideos && kind == .videos),
      let file = model?.url(for: item), let version = ThumbnailFileVersion.read(file, for: kind)
    else { return nil }
    return Source(id: item.id, title: item.title, file: file, version: version, isVideo: kind == .videos)
  }

  private func isCurrent(_ source: Source) -> Bool {
    guard let model, let item = (model.items + model.clipboardItems).first(where: { $0.id == source.id })
    else { return false }
    return model.url(for: item) == source.file && source.version.matches(source.file)
  }

  func needsMetadata(_ item: ShelfItem) -> Bool {
    imageTags[item.id] == nil || savedImageDescriptions[item.id] == nil
  }

  private func processImportedMedia(allowWhileEditing: Bool = false) {
    guard importObservation != nil, !isBusy, mayEditTags, let model else { return }
    do { try applySavedTitles(to: model) } catch {
      pinnedDescriptionStatus = failureMessage(error)
      return
    }
    let pending = model.items.reversed().filter { item in
      guard !attemptedImports.contains(item.id) else { return false }
      let automaticallyDescribe = item.autoDescribeImage == true || item.autoDescribeVideo == true
      return (automaticallyDescribe && needsMetadata(item)) || needsContentTitle(item)
    }
    modelInstallationOffered = !installed && !pending.isEmpty
    guard !pending.isEmpty, installed, available, !showing || allowWhileEditing else { return }
    attemptedImports.formUnion(pending.map(\.id))
    generateMetadata(for: pending, job: .automatic)
  }

  private func needsContentTitle(_ item: ShelfItem) -> Bool {
    switch ShelfGalleryCategory.kind(of: item) {
    case .images: item.needsImageContentTitle
    case .videos: item.videoNamePending == true
    default: false
    }
  }

  private func applySavedTitles(to model: WorkbenchModel) throws {
    let suggested = descriptionStore.titlesByImage
    let descriptions = descriptionStore.descriptionsByImage
    let tags = descriptionStore.tagsByImage
    var imageTitles: [UUID: String] = [:]
    for item in model.items where needsContentTitle(item) {
      if ShelfGalleryCategory.kind(of: item) == .videos {
        // Publish the content name once the import's searchable metadata is saved.
        if let title = suggested[item.id], descriptions[item.id] != nil, tags[item.id] != nil {
          try model.applyVideoContentTitle(title, to: item)
        }
      } else {
        imageTitles[item.id] = suggested[item.id] ?? ImageContentTitle.fallback(
          description: descriptions[item.id], tags: tags[item.id])
      }
    }
    try model.applyImageContentTitles(imageTitles)
  }

  private func savedPins(in model: WorkbenchModel) -> [ShelfItem] {
    model.pinnedImages.prefix(24).compactMap { pin in
      guard !model.isPendingClipboardPin(pin.id) else { return nil }
      return model.items.first(where: { $0.id == pin.id })
        ?? model.clipboardItems.first(where: { $0.id == pin.id })
    }
  }

  public func describePinnedImages() {
    guard let model else { return }
    generateMetadata(for: savedPins(in: model), job: .pinned)
  }

  func describeGalleryImages(_ ids: [UUID]) {
    guard let model else { return }
    let selected = Set(ids)
    generateMetadata(for: model.items.filter { selected.contains($0.id) }, job: .gallery)
  }

  func regenerateGalleryAsset(_ id: UUID) {
    guard !isBusy, mayEditTags, available, installed, let model else { return }
    guard let item = model.items.first(where: { $0.id == id }),
      let source = source(for: item, includeVideos: true)
    else {
      model.error = "无法读取素材。"
      return
    }
    let expectedTags = imageTags[id]
    let expectedDescription = savedImageDescriptions[id]
    start(.regenerate(id)) { coordinator in
      do {
        var result: ImageMetadataRecipe.Result?
        let purpose: PromptWorkerPurpose = source.isVideo ? .videoMetadata : .imageMetadata
        try await coordinator.infer([source], purpose: purpose) { result = $0[id] }
        try Task.checkCancellation()
        guard coordinator.isCurrent(source),
          let current = coordinator.model?.items.first(where: { $0.id == id }),
          current.title == source.title else { throw ShelfError.staleItem }
        guard let result, let tags = result.tags,
          let description = result.description.flatMap(PinnedImageDescriptionStore.cleanDescription)
        else { throw PromptRunError.protocolFailure }

        let proposedTitle = if source.isVideo {
          result.title.flatMap(ImageContentTitle.cleanVideo)
            ?? ImageContentTitle.videoFallback(description: description, tags: tags)
        } else {
          result.title.flatMap(ImageContentTitle.clean)
            ?? ImageContentTitle.fallback(description: description, tags: tags)
        }
        guard let title = proposedTitle else { throw PromptRunError.protocolFailure }
        guard coordinator.mayEditTags else { throw CocoaError(.fileWriteNoPermission) }
        try coordinator.descriptionStore.replaceGeneratedMetadata(
          tags: tags, description: description, title: title, for: id,
          expectedTags: expectedTags, expectedDescription: expectedDescription
        ) {
          if source.isVideo {
            try model.applyVideoContentTitle(title, to: current)
          } else {
            try model.applyImageContentTitles([id: title], replacingExisting: true)
          }
        }
        coordinator.publishMetadata()
        if !source.isVideo { model.finishOnlineImport(id, metadata: coordinator.descriptionStore) }
      } catch {
        coordinator.publishMetadata()
        model.error = coordinator.failureMessage(error, subject: source.isVideo ? "视频" : "图片")
      }
    }
  }

  public func cancelPinnedImageDescriptions() {
    if isDescribingPinnedImages { cancel() }
  }

  func cancelMetadataGeneration() {
    if isGeneratingMetadata { cancel() }
  }

  private func generateMetadata(for items: [ShelfItem], job: Job) {
    guard !isBusy else { return }
    guard mayEditTags, available, installed else {
      if !installed { modelInstallationOffered = true }
      else { pinnedDescriptionStatus = "当前无法生成图片描述。" }
      return
    }
    let namingIDs = Set(model?.items.filter(needsContentTitle).map(\.id) ?? [])
    let sources = items.filter { needsMetadata($0) || namingIDs.contains($0.id) }
      .compactMap { source(for: $0, includeVideos: job == .automatic) }
    guard !sources.isEmpty else {
      pinnedDescriptionStatus = "没有可处理的图片。"
      return
    }
    let hasVideo = sources.contains(where: \.isVideo)
    let unit = hasVideo ? "项" : "张"
    let subject = hasVideo ? "素材" : "图片"
    let videoNamingIDs = Set(sources.lazy.filter { $0.isVideo && namingIDs.contains($0.id) }.map(\.id))
    let fields = videoNamingIDs.isEmpty ? "描述和标签" : "名称、标签和描述"
    pinnedDescriptionStatus = "正在生成 \(sources.count) \(unit)\(subject)的\(fields)…"
    start(job) { coordinator in
      var saved = 0
      do {
        try await coordinator.infer(sources) { results in
          guard let model = coordinator.model, !results.isEmpty else { return }
          let inventory: Set<UUID>? = if model.store != nil && model.clipboardLibrary != nil {
            Set((model.items + model.clipboardItems).map(\.id)).union(model.deletedItems.map(\.id))
          } else { nil }
          var titles = results.filter { namingIDs.contains($0.key) }.compactMapValues(\.title)
          for (id, result) in results where videoNamingIDs.contains(id) {
            titles[id] = result.title.flatMap(ImageContentTitle.cleanVideo)
              ?? ImageContentTitle.videoFallback(description: result.description, tags: result.tags)
          }
          let ids = try coordinator.descriptionStore.merge(
            results.compactMapValues(\.tags), descriptions: results.compactMapValues(\.description),
            titles: titles,
            eligibleIDs: Set(results.keys), existingFiles: inventory)
          saved += ids.count
          try coordinator.applySavedTitles(to: model)
          coordinator.publishMetadata()
          for id in results.keys {
            model.finishOnlineImport(id, metadata: coordinator.descriptionStore)
          }
        }
        coordinator.pinnedDescriptionStatus = "已保存 \(saved)/\(sources.count) \(unit)。"
      } catch {
        coordinator.publishMetadata()
        coordinator.pinnedDescriptionStatus = coordinator.failureMessage(error, subject: subject)
          + " 已保存 \(saved)/\(sources.count) \(unit)。"
      }
    }
  }

  private func infer(
    _ sources: [Source], purpose: PromptWorkerPurpose = .imageMetadata,
    save: ([UUID: ImageMetadataRecipe.Result]) throws -> Void
  ) async throws {
    let manifest = manifest(Self.modelID)
    let directory = store.directory(Self.modelID)
    try await offMain {
      for file in manifest.files {
        try Task.checkCancellation()
        try file.verify(directory.appendingPathComponent(file.name))
      }
    }
    try Task.checkCancellation()
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
      "designer-notch-descriptions-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: temp) }
    startWatchdog()
    for offset in stride(from: 0, to: sources.count, by: 8) {
      try Task.checkCancellation()
      let group = Array(sources[offset..<min(offset + 8, sources.count)])
      deadline = clock.now.advanced(by: .seconds(120))
      let inputs = try await offMain {
        var inputs: [PromptImageInput] = []
        for source in group {
          try Task.checkCancellation()
          guard source.version.matches(source.file) else { continue }
          let input = if source.isVideo {
            try? await PromptImageSnapshot.makeVideo(
              id: source.id, source: source.file, directory: temp)
          } else {
            try? PromptImageSnapshot.make(
              id: source.id, title: source.title, source: source.file, directory: temp).input
          }
          try Task.checkCancellation()
          guard let input,
            source.version.matches(source.file)
          else { continue }
          inputs.append(input)
        }
        return inputs
      }
      guard !inputs.isEmpty else { continue }
      let ids = Set(inputs.map(\.id))
      let request = PromptWorkerRequest(
        model: Self.modelID, modelDirectory: directory.path, images: inputs,
        repeats: 1, purpose: purpose)
      var results: [UUID: ImageMetadataRecipe.Result] = [:]
      var completed = Set<String>()
      deadline = clock.now.advanced(by: .seconds(120))
      var failure: Error?
      do {
        try await runner.run(request) { [weak self] event in
          guard let self, !Task.isCancelled else { return }
          if event.kind == .roundStarted {
            self.deadline = self.clock.now.advanced(by: .seconds(120))
          }
          guard let result = event.result, result.round == 1, ids.contains(result.imageID),
            completed.insert(result.imageID).inserted,
            result.stopReason == "stop", (1...request.maxTokens).contains(result.outputTokens),
            let id = UUID(uuidString: result.imageID) else { return }
          results[id] = ImageMetadataRecipe.parse(result.text)
        }
      } catch {
        failure = error
      }
      let current = Set(group.filter(isCurrent).map(\.id))
      try save(results.filter { current.contains($0.key) })
      if let failure { throw failure }
      try Task.checkCancellation()
      guard completed == ids else { throw PromptRunError.protocolFailure }
      deadline = nil
    }
  }

  private func publishMetadata() {
    imageTags = descriptionStore.tagsByImage
    savedImageDescriptions = descriptionStore.descriptionsByImage
    if let item = selectedItem, draft == (savedDescription ?? "") {
      savedDescription = savedImageDescriptions[item.id]
      draft = savedDescription ?? ""
    }
  }

  private func failureMessage(_ error: Error, subject: String = "图片") -> String {
    if timedOut { return "\(subject)分析超时。" }
    if error is CancellationError { return "已取消\(subject)分析。" }
    return "\(subject)分析未完成：\(error.localizedDescription)"
  }

  private func startWatchdog() {
    watchdog = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled, let self else { return }
        if let deadline = self.deadline, self.clock.now >= deadline {
          self.timedOut = true
          self.cancel()
          return
        }
      }
    }
  }

  private func offMain<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    let task = Task.detached(priority: .utility, operation: operation)
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }
}
