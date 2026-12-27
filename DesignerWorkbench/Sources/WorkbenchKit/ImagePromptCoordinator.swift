import Combine
import Foundation
import IslandCore
import PromptInferenceProtocol
import SwiftUI

@MainActor public final class ImagePromptCoordinator: ObservableObject {
  enum Job: Equatable {
    case automatic, pinned, gallery, draft, download
    case regenerate(UUID), stoppingRegeneration(UUID)
  }

  public enum PinDescriptionAction: Equatable {
    case generate, showInstallation, cancel, disabled(String)
  }

  enum ModelInstallation: Equatable {
    case idle, downloading, copying, verifying, installing, failed(String), cancelled, completed
  }

  enum ModelCheck: Equatable {
    case idle, checking, verified, cancelled, incomplete, corrupt, unreadable
  }

  /// Only the progress bar needs to update while a transfer is running.
  @MainActor final class ModelTransfer: ObservableObject {
    @Published private(set) var received: Int64 = 0
    @Published private(set) var recovery: PromptArtifactRecovery?
    let total: Int64
    var fraction: Double { total > 0 ? Double(received) / Double(total) : 0 }
    var percent: Int {
      if total > 0 && received == total { return 100 }
      return min(99, Int((fraction * 100).rounded()))
    }
    var downloadSize: String { Self.format(total) }
    // Bytes stream directly into the stage. Publishing renames that directory on
    // the same volume. Keep the existing safety margin and round up for display.
    var requiredSpace: Int64 {
      let unit: Int64 = 10_000_000
      return ((total + 512_000_000 + unit - 1) / unit) * unit
    }
    var installationSize: String { Self.format(requiredSpace) }

    init(total: Int64) { self.total = total }
    func reset() { received = 0; recovery = nil }
    func beginFile() { recovery = nil }
    func receive(_ update: DownloadUpdate, base: Int64, size: Int64) {
      switch update {
      case .bytes(let bytes):
        advance(to: base + max(0, min(bytes, size)))
      case .connection(let state):
        if state == .restarted { received = base }
        recovery = state
      }
    }
    func advance(to bytes: Int64) {
      let next = min(bytes, total)
      if next > received { received = next }
    }
    static func format(_ bytes: Int64) -> String {
      bytes <= 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
  }

  enum DownloadUpdate: Sendable {
    case bytes(Int64), connection(PromptArtifactRecovery)
  }

  typealias ModelArtifactDownload = (
    URL, URL, Int64, @escaping @Sendable (DownloadUpdate) -> Void
  ) async throws -> Void

  static let modelID = PromptModelID.qwen352b4bit
  @Published public var showing = false
  private(set) var editingInLibraryWindow = false
  @Published private(set) var selectedItem: ShelfItem?
  @Published var editingTagsFor: ShelfItem?
  @Published private(set) var imageTags: [UUID: [String]]
  @Published private(set) var savedImageDescriptions: [UUID: String]
  @Published public private(set) var pinnedDescriptionStatus: String?
  @Published private(set) var metadataActivity: String?
  struct LabellingReceipt: Equatable {
    let id = UUID()
    let count: Int
  }
  @Published private(set) var labellingReceipt: LabellingReceipt?
  struct Regeneration: Identifiable {
    let id = UUID()
    fileprivate let before: ShelfItem
    let item: ShelfItem
    fileprivate let metadata: PinnedImageDescriptionStore.Replacement
    fileprivate let source: Source
    let comparison: LibraryGenerationChanges
    var help: String { "撤销重新生成，恢复「\(before.title)」原来的名称、标签和描述" }
  }
  @Published private(set) var lastRegeneration: Regeneration?
  @Published private(set) var job: Job?
  @Published private(set) var installed: Bool
  @Published private(set) var labellingMode: AutomaticLabelling
  private var stoppingForManualMode = false
  @Published private(set) var notice: String?
  @Published private(set) var modelInstallation: ModelInstallation = .idle
  private(set) var localInstallation = false
  @Published private(set) var modelCheck: ModelCheck = .idle
  private var modelCheckTask: Task<Void, Never>?
  private enum InstallationOffer { case none, automatic, requested, dismissed }
  @Published private var installationOffer: InstallationOffer = .none
  private var validatedDraft: Result<String, PinnedImageDescriptionStore.DescriptionError> = .failure(.empty)
  @Published var draft = "" {
    didSet {
      validatedDraft = PinnedImageDescriptionStore.validateDescription(draft)
      if oldValue != draft, showing, job == nil { notice = nil }
    }
  }
  @Published private(set) var savedDescription: String?

  private weak var model: WorkbenchModel?
  private let store: PromptModelStore
  private let manifest: (PromptModelID) -> PromptModelManifest
  private let writeAccess: () -> Bool
  private let downloadArtifact: ModelArtifactDownload
  private let availableSpace: @Sendable (URL) throws -> Int64
  private var installationAttempt: UUID?
  private let runner: any PromptInferenceRunning
  private let descriptionStore: PinnedImageDescriptionStore
  private var importObservation: AnyCancellable?
  private var attemptedImports = Set<UUID>()
  @Published private var pausedImports = Set<UUID>()
  @Published private var interruptedImports = Set<UUID>()
  @Published private(set) var interruptionDismissed = false
  private(set) var interruptionReason: String?
  private var titleIndex = TitleIndex()
  private var task: Task<Void, Never>?
  private var watchdog: Task<Void, Never>?
  private var deadline: ContinuousClock.Instant?
  private var timedOut = false
  private var draftTags: [String]?
  // Manual edits only need to identify the displayed file. Inference uses
  // source(for:) separately and must never treat a preview as an original.
  private var draftVersion: ThumbnailFileVersion?
  private let clock = ContinuousClock()

  var available: Bool { runner.available }
  var isBusy: Bool { job != nil }
  var canWriteModel: Bool { writeAccess() }
  var automaticallyLabels: Bool { labellingMode == .enabled }
  var canChangeLabelling: Bool {
    labellingMode != .unavailable && !stoppingForManualMode && importObservation != nil &&
      model?.mayWrite == true && canWriteModel
  }
  var installationOutcome: String {
    automaticallyLabels ? "安装后会在本机自动标注待处理的图片和视频。" : "安装后可手动生成素材信息。"
  }
  var canInstallModel: Bool { !isBusy && modelCheckTask == nil && available && canWriteModel && !installed }
  var canCheckModel: Bool { installed && !isBusy && modelCheckTask == nil }
  var canRemoveModel: Bool { canCheckModel && canWriteModel }
  var modelDirectory: URL { store.directory(Self.modelID) }
  var modelLibraryName: String { store.root.deletingLastPathComponent().lastPathComponent }

  func installedModelDirectory() -> URL? {
    guard installed, store.isInstalled(Self.modelID) else {
      refreshLocalModel()
      return nil
    }
    return modelDirectory
  }

  func refreshLocalModel() {
    guard !isBusy, modelCheckTask == nil else { return }
    let onDisk = store.isInstalled(Self.modelID)
    if installed != onDisk {
      installed = onDisk
      modelInstallation = .idle
      modelCheck = onDisk ? .idle : .incomplete
    } else if modelCheck == .verified || modelCheck == .cancelled {
      modelCheck = .idle
    }
  }
  var showsModelInstallation: Bool {
    if modelInstallation == .completed && (isGeneratingMetadata || hasUnfinishedImports) { return false }
    return modelInstallation != .idle || (!installed && (installationOffer == .automatic || installationOffer == .requested))
  }
  let modelTransfer: ModelTransfer
  var modelSourceURL: URL {
    let model = Self.modelID
    return URL(string: "https://huggingface.co/\(model.repository)/tree/\(model.revision)")!
  }
  public var isDescribingPinnedImages: Bool { job == .pinned }
  var isProcessingImports: Bool { job == .automatic }
  var pausedImportCount: Int { pausedImports.count }
  var interruptedImportCount: Int { interruptedImports.count }
  var hasUnfinishedImports: Bool { !pausedImports.isEmpty || !interruptedImports.isEmpty }
  var showsLabellingNotice: Bool {
    !pausedImports.isEmpty || (!interruptionDismissed && !interruptedImports.isEmpty)
  }

  func dismissInterruption() {
    guard !interruptedImports.isEmpty else { return }
    interruptionDismissed = true
    pinnedDescriptionStatus = nil
  }

  var interruptedItems: [ShelfItem] {
    guard let store = model?.store else { return [] }
    return interruptedImports.compactMap { store.item(withID: $0) }.sorted { $0.created > $1.created }
  }

  func interruptedFile(_ item: ShelfItem) -> URL? {
    guard interruptedImports.contains(item.id), let url = model?.displayURL(for: item),
      FileManager.default.isReadableFile(atPath: url.path) else { return nil }
    return url
  }

  func previewInterruptedImage(_ id: UUID) {
    guard interruptedImports.contains(id) else { return }
    model?.previewPinnedImage(id)
  }

  func missingFields(_ item: ShelfItem) -> String {
    var fields: [String] = []
    if titleIndex.ids.contains(item.id) { fields.append("名称") }
    if imageTags[item.id] == nil { fields.append("标签") }
    if savedImageDescriptions[item.id] == nil { fields.append("描述") }
    return fields.isEmpty ? "信息已补全" : "缺少" + fields.joined(separator: "、")
  }
  private var canContinueLabelling: Bool {
    !isBusy && !showing && installed && available && mayEditTags && model?.selectedFiles.importing == false
  }
  var canResumeImports: Bool { !pausedImports.isEmpty && canContinueLabelling }
  var canRetryImports: Bool { !interruptedImports.isEmpty && canContinueLabelling }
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
  var regeneratingID: UUID? {
    switch job {
    case .regenerate(let id), .stoppingRegeneration(let id): id
    default: nil
    }
  }
  func isRegeneratingAsset(_ id: UUID) -> Bool { regeneratingID == id }
  var regenerationActivity: String? {
    guard let id = regeneratingID else { return nil }
    if job == .stoppingRegeneration(id) { return "正在停止重新生成…" }
    guard let item = model?.store?.item(withID: id) else { return "正在重新生成素材信息…" }
    return "正在更新「\(item.title)」"
  }

  func stopRegeneration(_ id: UUID) {
    guard job == .regenerate(id) else { return }
    job = .stoppingRegeneration(id)
    // Do not start automatic labelling of the same file as soon as the worker exits.
    attemptedImports.insert(id)
    cancel()
  }
  var mayEditTags: Bool { model?.mayWrite == true && descriptionStore.readable && writeAccess() }
  var editingVideo: Bool { selectedItem.map(ShelfGalleryCategory.kind(of:)) == .videos }
  var descriptionTitle: String { editingVideo ? "视频描述" : "图片描述" }
  var hasDraftEdits: Bool {
    guard let selectedItem else { return false }
    return ((try? validatedDraft.get()) ?? draft) != (savedDescription ?? "")
      || (imageTags[selectedItem.id] == nil && draftTags != nil)
  }
  var draftProblem: String? {
    guard case .failure(let error) = validatedDraft, hasDraftEdits else { return nil }
    switch error {
    case .empty: return "描述不能为空。"
    case .tooLong: return "描述过长，请缩短后再保存。"
    case .controlCharacter: return "请移除描述中的控制字符。"
    }
  }
  var canSaveDescription: Bool {
    guard case .success = validatedDraft else { return false }
    return job != .draft && hasDraftEdits && mayEditTags
  }
  func copySelectedImage() {
    if let selectedItem { model?.copyImage(selectedItem) }
  }
  var selectedFile: URL? { selectedItem.flatMap { model?.displayURL(for: $0) } }
  var displayedTags: [String] { selectedItem.flatMap { imageTags[$0.id] } ?? draftTags ?? [] }

  init(
    model: WorkbenchModel, root: URL, writeAccess: @escaping () -> Bool,
    runner: any PromptInferenceRunning = BundledPromptInferenceRunner(),
    manifest: @escaping (PromptModelID) -> PromptModelManifest = PromptModelCatalog.manifest,
    availableSpace: @escaping @Sendable (URL) throws -> Int64 = ImagePromptCoordinator.volumeCapacity,
    downloadArtifact: @escaping ModelArtifactDownload = { url, destination, size, progress in
      try await PromptArtifactDownloader().download(from: url, to: destination, size: size,
        recovery: { progress(.connection($0)) }, progress: { progress(.bytes($0)) })
    }
  ) {
    self.model = model
    self.manifest = manifest
    self.modelTransfer = ModelTransfer(total: manifest(Self.modelID).bytes)
    let store = PromptModelStore(root: root, mayWrite: writeAccess, manifest: manifest)
    self.store = store
    self.writeAccess = writeAccess
    self.downloadArtifact = downloadArtifact
    self.availableSpace = availableSpace
    self.runner = runner
    let descriptions = PinnedImageDescriptionStore(root: model.root, writeAccess: writeAccess)
    descriptionStore = descriptions
    imageTags = descriptions.tagsByImage
    savedImageDescriptions = descriptions.descriptionsByImage
    labellingMode = AutomaticLabelling.read(at: model.root)
    installed = store.isInstalled(Self.modelID)
    importObservation = model.$items.combineLatest(model.selectedFiles.$importing)
      .receive(on: RunLoop.main).sink { [weak self] _, picking in
        if !picking { self?.processImportedMedia() }
      }
  }

  func present(_ item: ShelfItem, inLibraryWindow: Bool = false) {
    guard !showing, let model, model.store?.item(withID: item.id) == item,
      ShelfGalleryCategory.kind(of: item).supportsTags, let file = model.displayURL(for: item),
      let version = ThumbnailFileVersion.read(file, byteLimit: .max) else { return }
    selectedItem = item
    savedDescription = savedImageDescriptions[item.id]
    draft = savedDescription ?? ""
    draftTags = nil
    draftVersion = version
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
    draftVersion = nil
    draftTags = nil
    processImportedMedia()
  }

  func shutdown() {
    importObservation = nil
    cancelModelCheck()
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
      if !self.installed, self.modelInstallation == .completed { self.modelInstallation = .idle }
      self.job = nil
      self.task = nil
      self.processImportedMedia(allowWhileEditing: job == .download && self.installed)
    }
  }

  func selectModelFolder(_ choose: () -> URL?) -> URL? {
    guard canInstallModel, let model, !model.presentingDialog else { return nil }
    model.presentingDialog = true
    defer { model.presentingDialog = false }
    return choose()
  }

  func inspectModelFolder(_ folder: URL) async throws -> LocalModelSource {
    let manifest = manifest(Self.modelID)
    let destination = modelDirectory
    return try await offMain {
      try LocalModelSource.inspect(folder, manifest: manifest, destination: destination)
    }
  }

  func download() { installModel(source: nil) }
  func installLocalModel(_ source: LocalModelSource) { installModel(source: source) }

  private func installModel(source: LocalModelSource?) {
    guard canInstallModel else { return }
    modelCheck = .idle
    let attempt = UUID()
    installationAttempt = attempt
    modelTransfer.reset()
    localInstallation = source != nil
    let transfer: ModelInstallation = source == nil ? .downloading : .copying
    modelInstallation = transfer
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
        let availableSpace = coordinator.availableSpace
        let free = try await coordinator.offMain { try availableSpace(parent) }
        try Task.checkCancellation()
        if let issue = coordinator.modelSpaceIssue(available: free) {
          coordinator.modelInstallation = .failed(issue)
          return
        }
        let directory = try coordinator.store.makeStage(id)
        stage = directory
        var completed: Int64 = 0
        // Check smaller dependencies before fetching the weights. Verify the entire staged
        // set again immediately before installation, including files received early.
        let files = manifest.files.sorted { $0.size < $1.size }
        for (index, file) in files.enumerated() {
          try Task.checkCancellation()
          let before = completed
          let destination = directory.appendingPathComponent(file.name)
          // A server can start the current file over. Preserve event order
          // so an earlier progress sample cannot undo that reset.
          coordinator.modelTransfer.beginFile()
          let (events, sink) = AsyncStream.makeStream(of: DownloadUpdate.self)
          let observer = Task { @MainActor [weak coordinator] in
            for await event in events {
              guard let coordinator, coordinator.installationAttempt == attempt,
                !Task.isCancelled, coordinator.modelInstallation == transfer
              else { return }
              coordinator.modelTransfer.receive(event, base: before, size: file.size)
            }
          }
          defer { observer.cancel(); sink.finish() }
          if let source {
            try await coordinator.offMain {
              try source.copy(file, to: destination) { sink.yield(.bytes($0)) }
            }
          } else {
            guard let url = manifest.downloadURL(file) else { throw CocoaError(.fileReadCorruptFile) }
            try await coordinator.downloadArtifact(url, destination, file.size) { sink.yield($0) }
          }
          sink.finish()
          await observer.value
          try Task.checkCancellation()
          completed += file.size
          coordinator.modelTransfer.advance(to: completed)
          if index + 1 < files.count {
            try await coordinator.offMain { try file.verify(destination) }
          }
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
        coordinator.pausedImports.removeAll()
        coordinator.interruptedImports.removeAll()
        coordinator.interruptionReason = nil
        coordinator.modelInstallation = .completed
      } catch is CancellationError {
        coordinator.modelInstallation = .cancelled
      } catch {
        coordinator.modelInstallation = .failed(coordinator.modelInstallationMessage(error))
      }
    }
  }

  func showModelInstallation() {
    guard !installed else { return }
    installationOffer = .requested
  }

  func dismissModelInstallationNotice() {
    switch modelInstallation {
    case .downloading, .copying, .verifying, .installing: return
    case .idle, .failed, .cancelled, .completed:
      installationOffer = .dismissed
      modelInstallation = .idle
    }
  }

  private nonisolated static func volumeCapacity(at directory: URL) throws -> Int64 {
    let capacity = try directory.resourceValues(forKeys: [
      .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
    ])
    guard let free = capacity.volumeAvailableCapacityForImportantUsage
      ?? capacity.volumeAvailableCapacity.map(Int64.init)
    else { throw CocoaError(.fileReadUnknown) }
    return free
  }

  func modelSpaceIssue(available: Int64) -> String? {
    guard available < modelTransfer.requiredSpace else { return nil }
    let free = ModelTransfer.format(available)
    if free == modelTransfer.installationSize {
      let shortfall = ModelTransfer.format(modelTransfer.requiredSpace - available)
      return "安装 Qwen 还差 \(shortfall) 可用空间。请腾出空间后重试。"
    }
    return "安装 Qwen 需预留 \(modelTransfer.installationSize)，当前可用 \(free)。请腾出空间后重试。"
  }

  func modelInstallationMessage(_ error: Error) -> String {
    if let failure = error as? LocalModelSource.Failure { return failure.localizedDescription }
    if localInstallation {
      switch (error as? CocoaError)?.code {
      case .fileReadCorruptFile: return "所选模型未通过校验。请改选完整、版本匹配的模型文件夹。"
      case .fileWriteOutOfSpace, .fileWriteNoPermission: break
      default: return "本机安装未完成。请检查所选文件夹和磁盘，再重新选择。"
      }
    }
    if let download = error as? PromptArtifactDownloadError {
      switch download {
      case .httpStatus(429): return "模型服务器请求过多（HTTP 429），请稍后重试。"
      case .httpStatus(let code): return "模型下载失败（HTTP \(code)），请稍后重试。"
      case .untrustedSource: return "下载来源验证失败，请重试。"
      case .invalidFile: return "下载文件不完整，请重新下载。"
      }
    }
    if let network = error as? URLError {
      switch network.code {
      case .notConnectedToInternet: return "当前未联网，连接网络后可重新下载 Qwen。"
      case .networkConnectionLost: return "下载中断，网络恢复后请重新下载 Qwen。"
      case .timedOut: return "模型下载超时，请检查网络后重试。"
      default: return "无法连接模型服务器，请检查网络后重试。"
      }
    }
    switch (error as? CocoaError)?.code {
    case .fileWriteOutOfSpace:
      return "磁盘空间不足，安装 Qwen 需预留 \(modelTransfer.installationSize)。"
    case .fileReadUnknown: return "无法读取模型文件或磁盘空间，请稍后重试。"
    case .fileReadCorruptFile: return "模型文件校验失败，请重新下载。"
    case .fileWriteNoPermission: return "模型目录无法写入，请检查灵感库是否有写入权限。"
    default: return "无法安装模型：\(error.localizedDescription)"
    }
  }

  /// Checking is independent of a prompt job. Its completion must not launch
  /// inference, mark an import attempted, or reset a paused batch.
  func checkModel() {
    guard canCheckModel else { return }
    modelCheck = .checking
    modelCheckTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer { self.modelCheckTask = nil }
      do {
        try Task.checkCancellation()
        try await self.verifyModelFiles()
        try Task.checkCancellation()
        self.modelCheck = .verified
      } catch is CancellationError {
        self.modelCheck = .cancelled
        return
      } catch CocoaError.fileReadCorruptFile {
        self.modelCheck = .corrupt
      } catch {
        self.modelCheck = .unreadable
      }
      if !self.store.isInstalled(Self.modelID) {
        self.installed = false
        self.modelCheck = .incomplete
        self.modelInstallation = .idle
      }
    }
  }

  func cancelModelCheck() { modelCheckTask?.cancel() }

  @discardableResult func removeModel() -> Bool {
    guard canRemoveModel else {
      notice = canWriteModel ? "当前无法移除模型，请稍后重试。" : "当前资料库为只读。"
      return false
    }
    do {
      try store.remove(Self.modelID)
      modelCheck = .idle
      pausedImports.removeAll()
      interruptedImports.removeAll()
      interruptionReason = nil
      installed = false
      installationOffer = .dismissed
      modelInstallation = .idle
      notice = "本地模型已移除。"
      return true
    } catch {
      notice = "未能移除模型。请检查磁盘是否可写，或模型目录中是否有其他文件。"
      installed = store.isInstalled(Self.modelID)
      if !installed {
        modelCheck = .incomplete
        modelInstallation = .idle
      }
      return false
    }
  }

  struct MetadataEdit: Identifiable {
    enum Field { case tags, description }
    let field: Field
    let id = UUID()
    let item: ShelfItem
    fileprivate let metadata: PinnedImageDescriptionStore.Replacement
    fileprivate let version: ThumbnailFileVersion
  }

  private var latestMetadataEditID: UUID?

  @discardableResult func saveEditedTags(_ tags: [String], for id: UUID, expected: [String]?) throws -> MetadataEdit {
    guard mayEditTags, let model, let item = model.store?.item(withID: id),
      ShelfGalleryCategory.kind(of: item).supportsTags, let file = model.displayURL(for: item),
      let version = ThumbnailFileVersion.read(file, byteLimit: .max)
    else { throw CocoaError(.fileWriteNoPermission) }
    let change = try descriptionStore.replaceTags(tags, for: id, expected: expected)
    let receipt = MetadataEdit(field: .tags, item: item, metadata: change, version: version)
    latestMetadataEditID = receipt.id
    publishMetadataEdit(for: id)
    return receipt
  }

  func matchesMetadataEdit(_ change: MetadataEdit) -> Bool {
    latestMetadataEditID == change.id && model?.store?.item(withID: change.item.id) == change.item
      && descriptionStore.matches(change.metadata)
  }

  func undoMetadataEdit(_ change: MetadataEdit) throws {
    guard mayEditTags else { throw CocoaError(.fileWriteNoPermission) }
    guard matchesMetadataEdit(change), !isRegeneratingAsset(change.item.id),
      let file = model?.displayURL(for: change.item), change.version.matches(file)
    else { throw CocoaError(.fileWriteFileExists) }
    // Restore the exact previous entry. No tags yet and deliberately cleared
    // tags have different meanings to automatic labelling.
    try descriptionStore.undo(change.metadata) {}
    latestMetadataEditID = nil
    publishMetadataEdit(for: change.item.id)
  }

  private func publishMetadataEdit(for id: UUID) {
    discardStaleRegeneration()
    let tags = descriptionStore.tags(for: id)
    if imageTags[id] != tags { imageTags[id] = tags }
    let description = descriptionStore.description(for: id)
    if savedImageDescriptions[id] != description { savedImageDescriptions[id] = description }
    if interruptedImports.contains(id), let item = model?.store?.item(withID: id),
      !needsAutomaticMetadata(item) {
      interruptedImports.remove(id)
      if interruptedImports.isEmpty {
        interruptionReason = nil
        pinnedDescriptionStatus = nil
      }
    }
    if selectedItem?.id == id { refreshDescriptionDraft() }
  }

  func importMetadata(tags: [String], description: String?, for id: UUID) throws {
    guard mayEditTags, let model, model.items.contains(where: { $0.id == id })
    else { throw CocoaError(.fileWriteNoPermission) }
    // A package may reuse thousands of already edited items. Publish only
    // the fields that the merge changed, using the stored values.
    let saved = try descriptionStore.mergeImported(tags: tags, description: description, for: id)
    if imageTags[id] != saved.tags { imageTags[id] = saved.tags }
    if savedImageDescriptions[id] != saved.description {
      savedImageDescriptions[id] = saved.description
      if selectedItem?.id == id { refreshDescriptionDraft() }
    }
  }

  func generateDraft() {
    guard !isBusy, mayEditTags, available, installed, let item = selectedItem, item.onlineImage == nil
    else { return }
    guard let source = source(for: item, includeVideos: true), source.version == draftVersion else {
      notice = "无法读取原素材或内容已变化，请重新打开。"
      return
    }
    notice = "正在生成描述和标签…"
    start(.draft) { coordinator in
      do {
        var result: ImageMetadataRecipe.Result?
        try await coordinator.infer([source], purpose: source.isVideo ? .videoMetadata : .imageMetadata) { results in result = results[item.id] }
        try Task.checkCancellation()
        guard coordinator.selectedItem?.id == item.id, let result,
          let description = result.description.flatMap(PinnedImageDescriptionStore.cleanDescription)
        else { throw PromptRunError.protocolFailure }
        coordinator.draftTags = result.tags
        coordinator.draft = description
        coordinator.notice = nil
      } catch {
        coordinator.notice = coordinator.failureMessage(error, subject: source.isVideo ? "视频" : "图片")
      }
    }
  }

  @discardableResult func saveDraft() -> MetadataEdit? {
    guard canSaveDescription else { return nil }
    guard let selectedItem, let model, let item = model.store?.item(withID: selectedItem.id),
      let version = draftVersion, let file = model.displayURL(for: selectedItem), version.matches(file),
      !isRegeneratingAsset(item.id) else {
      notice = "素材已变化或正在重新生成，请稍后重新打开。"
      return nil
    }
    do {
      let change = try descriptionStore.replaceDescription(draft, for: item.id, expected: savedDescription,
        suggestedTags: draftTags)
      let receipt = MetadataEdit(field: .description, item: item, metadata: change, version: version)
      latestMetadataEditID = receipt.id
      draftTags = nil
      publishMetadataEdit(for: item.id)
      savedDescription = savedImageDescriptions[item.id]
      draft = savedDescription ?? ""
      notice = "已保存\(descriptionTitle)。"
      return receipt
    } catch CocoaError.fileWriteFileExists {
      notice = "描述已更新。请先复制当前文字，再重新打开核对。"
    } catch {
      notice = "保存失败。\(error.localizedDescription)"
    }
    return nil
  }

  func undoDraftSave(_ change: MetadataEdit) -> Bool {
    guard change.field == .description, change.item.id == selectedItem?.id,
      !hasDraftEdits, job != .draft else { return false }
    do {
      try undoMetadataEdit(change)
      notice = "已撤销保存。"
      return true
    } catch CocoaError.fileWriteFileExists {
      notice = "素材或描述已变化，无法撤销。"
    } catch {
      notice = "撤销失败。\(error.localizedDescription)"
    }
    return false
  }

  fileprivate struct Source: Sendable {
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
    guard let model, let item = model.store?.item(withID: source.id)
      ?? model.clipboardItems.first(where: { $0.id == source.id })
    else { return false }
    return model.url(for: item) == source.file && source.version.matches(source.file)
  }

  func needsMetadata(_ item: ShelfItem) -> Bool {
    imageTags[item.id] == nil || savedImageDescriptions[item.id] == nil
  }

  private func needsAutomaticMetadata(_ item: ShelfItem) -> Bool {
    let automaticallyDescribe = item.autoDescribeImage == true || item.autoDescribeVideo == true
    return (automaticallyDescribe && needsMetadata(item)) || titleIndex.ids.contains(item.id)
  }

  func resumeImports() {
    guard canResumeImports else { return }
    let ids = pausedImports
    pausedImports.removeAll()
    continueLabelling(ids)
  }

  func retryImports() {
    guard canRetryImports else { return }
    let ids = interruptedImports
    interruptedImports.removeAll()
    interruptionReason = nil
    interruptionDismissed = false
    continueLabelling(ids)
  }

  private func continueLabelling(_ ids: Set<UUID>) {
    guard let model else { return }
    titleIndex.update(model.items)
    let remaining = model.items.reversed().filter {
      ids.contains($0.id) && needsAutomaticMetadata($0)
    }
    if remaining.isEmpty {
      pinnedDescriptionStatus = nil
    } else {
      generateMetadata(for: remaining, job: .automatic, continuing: true)
    }
  }

  private func awaitsAutomaticLabelling(_ item: ShelfItem) -> Bool {
    !attemptedImports.contains(item.id) && needsAutomaticMetadata(item)
  }

  /// Confirm the actual set, not just its count. Media can still arrive from
  /// Chrome or finish importing while the model panel is on screen.
  func setAutomaticLabelling(_ enabled: Bool, confirming ids: Set<UUID> = []) throws -> AutomaticLabelling.Change {
    guard let model, canChangeLabelling else { throw CocoaError(.fileWriteNoPermission) }
    guard enabled != automaticallyLabels else { return .saved }
    if enabled {
      titleIndex.update(model.items)
      let pending = Set(model.items.lazy.filter(awaitsAutomaticLabelling).map(\.id))
      if !pending.isSubset(of: ids) { return .confirm(pending) }
    }
    let choice: AutomaticLabelling = enabled ? .enabled : .manual
    try choice.save(at: model.root, replacing: labellingMode)
    if !enabled, job == .automatic, task?.isCancelled == false {
      stoppingForManualMode = true
      cancel()
    }
    labellingMode = choice
    if installationOffer == .automatic || (enabled && installationOffer == .dismissed) {
      installationOffer = .none
    }
    if enabled { processImportedMedia() }
    return .saved
  }

  private func processImportedMedia(allowWhileEditing: Bool = false) {
    discardStaleRegeneration()
    guard importObservation != nil, !isBusy, mayEditTags, let model, !model.selectedFiles.importing else { return }
    if automaticallyLabels {
      do { try applySavedTitles(to: model) } catch {
        pinnedDescriptionStatus = failureMessage(error)
        return
      }
    } else if !hasUnfinishedImports {
      return
    }
    // Applying a saved name may have replaced the item array.
    titleIndex.update(model.items)
    if hasUnfinishedImports {
      func unfinished(_ id: UUID) -> Bool {
        guard let item = model.store?.item(withID: id) else { return false }
        return needsAutomaticMetadata(item)
      }
      let remaining = pausedImports.filter { unfinished($0) }
      if remaining.count != pausedImports.count { pausedImports = remaining }
      let retry = interruptedImports.filter { unfinished($0) }
      if retry.count != interruptedImports.count { interruptedImports = retry }
      if retry.isEmpty, interruptionReason != nil {
        interruptionReason = nil
        pinnedDescriptionStatus = nil
      }
    }
    guard automaticallyLabels else { return }
    if installationOffer == .none || installationOffer == .automatic {
      let offer: InstallationOffer = !installed && model.items.contains(where: awaitsAutomaticLabelling) ? .automatic : .none
      if offer != installationOffer { installationOffer = offer }
    }
    guard installed, available, !showing || allowWhileEditing else { return }
    let imports = model.items.reversed().filter(awaitsAutomaticLabelling)
    guard !imports.isEmpty else { return }
    attemptedImports.formUnion(imports.map(\.id))
    generateMetadata(for: imports, job: .automatic)
  }

  private func needsContentTitle(_ item: ShelfItem) -> Bool {
    switch ShelfGalleryCategory.kind(of: item) {
    case .images: item.needsImageContentTitle
    case .videos: item.videoNamePending == true
    default: false
    }
  }

  /// Cache only the name decision. Tags, descriptions and file availability
  /// are checked at the point of use. Legacy suggestions depend on the title
  /// itself, so a rename or a new explicit pending flag always takes effect.
  struct TitleIndex {
    private var previous: [ShelfItem] = []
    private var legacy: [String: Bool] = [:]
    private(set) var items: [ShelfItem] = []
    private(set) var ids = Set<UUID>()

    mutating func update(_ records: [ShelfItem]) {
      guard records != previous else { return }
      var nextLegacy: [String: Bool] = [:]
      var awaiting: [ShelfItem] = []
      for item in records where item.filename != nil {
        if item.imageNamePending == false && item.videoNamePending != true { continue }
        switch ShelfGalleryCategory.kind(of: item) {
        case .images:
          if let pending = item.imageNamePending {
            if pending { awaiting.append(item) }
          } else {
            let pending = legacy[item.title] ?? nextLegacy[item.title] ?? item.needsImageContentTitle
            nextLegacy[item.title] = pending
            if pending { awaiting.append(item) }
          }
        case .videos:
          if item.videoNamePending == true { awaiting.append(item) }
        default: break
        }
      }
      previous = records
      legacy = nextLegacy
      items = awaiting
      ids = Set(awaiting.map(\.id))
    }
  }

  private func applySavedTitles(to model: WorkbenchModel, limitedTo ids: Set<UUID>? = nil) throws {
    titleIndex.update(model.items)
    var imageTitles: [UUID: String] = [:]
    var videoTitles: [UUID: String] = [:]
    for item in titleIndex.items {
      if let ids, !ids.contains(item.id) { continue }
      if ShelfGalleryCategory.kind(of: item) == .videos {
        // Publish the content name once the import's searchable metadata is saved.
        videoTitles[item.id] = descriptionStore.savedVideoTitle(for: item.id)
      } else {
        imageTitles[item.id] = descriptionStore.savedImageTitle(for: item.id)
      }
    }
    try model.applyPendingContentTitles(images: imageTitles, videos: videoTitles)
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
        try Task.checkCancellation()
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
        let change = try coordinator.descriptionStore.replaceGeneratedMetadata(
          tags: tags, description: description, title: title, for: id,
          expectedTags: expectedTags, expectedDescription: expectedDescription
        ) {
          if source.isVideo {
            try model.applyVideoContentTitle(title, to: current)
          } else {
            try model.applyImageContentTitles([id: title], replacingExisting: true)
          }
        }
        if let updated = model.store?.item(withID: id), change.changed || updated != current {
          let comparison = LibraryGenerationChanges(
            before: .init(name: current.title, tags: expectedTags ?? [], description: expectedDescription),
            current: .init(name: updated.title, tags: tags, description: description))
          coordinator.lastRegeneration = Regeneration(
            before: current, item: updated, metadata: change, source: source, comparison: comparison)
        }
        coordinator.publishMetadata()
        if !source.isVideo { model.finishOnlineImport(id, metadata: coordinator.descriptionStore) }
      } catch {
        if Task.isCancelled && !coordinator.timedOut { return }
        coordinator.publishMetadata()
        model.error = coordinator.failureMessage(error, subject: source.isVideo ? "视频" : "图片")
      }
    }
  }

  private func discardStaleRegeneration() {
    guard let change = lastRegeneration else { return }
    if model?.store?.item(withID: change.item.id) != change.item || !descriptionStore.matches(change.metadata) {
      lastRegeneration = nil
    }
  }

  func canUndoRegeneration(_ change: Regeneration) -> Bool {
    lastRegeneration?.id == change.id && !isBusy && !showing && editingTagsFor == nil &&
      mayEditTags && model?.store?.item(withID: change.item.id) == change.item &&
      descriptionStore.matches(change.metadata)
  }

  @discardableResult func undoRegeneration(_ change: Regeneration) -> Bool {
    discardStaleRegeneration()
    guard let model, canUndoRegeneration(change) else { return false }
    guard isCurrent(change.source) else {
      lastRegeneration = nil
      model.error = "素材文件已变化，无法撤销本次生成。"
      return false
    }
    do {
      try descriptionStore.undo(change.metadata) {
        try model.restoreContentTitle(change.before, replacing: change.item)
      }
      lastRegeneration = nil
      // Do not immediately schedule another automatic analysis for a restored empty entry.
      attemptedImports.insert(change.item.id)
      publishMetadata()
      return true
    } catch {
      publishMetadata()
      if (error as? CocoaError)?.code == .fileWriteFileExists {
        lastRegeneration = nil
        model.error = "素材信息已变化，已保留最新内容。"
      } else {
        model.error = "无法撤销本次生成。\(error.localizedDescription)"
      }
      return false
    }
  }

  public func cancelPinnedImageDescriptions() {
    if isDescribingPinnedImages { cancel() }
  }

  func cancelMetadataGeneration() {
    if isGeneratingMetadata { cancel() }
  }

  private func prepareSources(_ items: [ShelfItem], includeVideos: Bool) async throws -> [Source] {
    var sources: [Source] = []
    for (index, item) in items.enumerated() {
      if index.isMultiple(of: 24) {
        if index > 0 { await Task.yield() }
        try Task.checkCancellation()
        if items.count > 24 && index.isMultiple(of: 240) {
          metadataActivity = "准备素材 \(index)/\(items.count)"
        }
      }
      if let source = source(for: item, includeVideos: includeVideos) { sources.append(source) }
    }
    return sources
  }

  private func generateMetadata(for items: [ShelfItem], job: Job, continuing: Bool = false) {
    guard !isBusy else { return }
    guard mayEditTags, available, installed else {
      if !installed { showModelInstallation() }
      else { pinnedDescriptionStatus = "当前无法生成图片描述。" }
      return
    }
    titleIndex.update(model?.items ?? [])
    let namingIDs = titleIndex.ids
    let targets = items.filter { needsMetadata($0) || namingIDs.contains($0.id) }
    guard !targets.isEmpty else {
      pinnedDescriptionStatus = "没有可处理的图片。"
      return
    }
    if labellingReceipt != nil { labellingReceipt = nil }
    pinnedDescriptionStatus = "正在准备素材…"
    start(job) { coordinator in
      defer {
        coordinator.metadataActivity = nil
        // Keep the interrupted batch separate from new imports. The normal
        // reconciliation pass removes completed and deleted records.
        if job == .automatic && coordinator.stoppingForManualMode {
          coordinator.stoppingForManualMode = false
          // The switch owns only this batch. Earlier pauses and failures
          // still require the separate Continue and Retry actions.
          coordinator.attemptedImports.subtract(targets.map(\.id))
          coordinator.pinnedDescriptionStatus = nil
        } else if job == .automatic && Task.isCancelled && !coordinator.timedOut && coordinator.importObservation != nil {
          coordinator.pausedImports.formUnion(targets.map(\.id))
        }
      }
      let sources: [Source]
      do {
        sources = try await coordinator.prepareSources(targets, includeVideos: job == .automatic)
      } catch {
        coordinator.pinnedDescriptionStatus = coordinator.failureMessage(error, subject: "素材")
        return
      }
      if job == .automatic, sources.count < targets.count, !Task.isCancelled, coordinator.importObservation != nil {
        let available = Set(sources.map(\.id))
        let unavailable = targets.map(\.id).filter { !available.contains($0) }
        coordinator.interruptedImports.formUnion(unavailable)
        coordinator.interruptionDismissed = false
        coordinator.interruptionReason = "部分素材的原文件无法读取。"
      }
      guard !sources.isEmpty else {
        coordinator.pinnedDescriptionStatus = "没有可处理的素材。"
        return
      }
      let hasVideo = sources.contains(where: \.isVideo)
      let unit = hasVideo ? "项" : "张"
      let subject = hasVideo ? "素材" : "图片"
      let videoNamingIDs = Set(sources.lazy.filter { $0.isVideo && namingIDs.contains($0.id) }.map(\.id))
      let fields = namingIDs.isDisjoint(with: sources.lazy.map(\.id)) ? "描述和标签" : "名称、标签和描述"
      coordinator.pinnedDescriptionStatus = "正在生成 \(sources.count) \(unit)\(subject)的\(fields)…"
      coordinator.metadataActivity = "准备本地模型"
      var saved = 0
      var interruption: String?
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
          try coordinator.applySavedTitles(to: model,
            limitedTo: coordinator.automaticallyLabels ? nil : Set(results.keys))
          coordinator.publishMetadata()
          saved += ids.filter { id in
            coordinator.imageTags[id] != nil && coordinator.savedImageDescriptions[id] != nil
              && (!namingIDs.contains(id) || model.store?.item(withID: id).map(coordinator.needsContentTitle) == false)
          }.count
          for id in results.keys {
            model.finishOnlineImport(id, metadata: coordinator.descriptionStore)
          }
        }
        coordinator.pinnedDescriptionStatus = "已保存 \(saved)/\(targets.count) \(unit)。"
      } catch {
        coordinator.publishMetadata()
        let reason = coordinator.failureMessage(error, subject: subject)
        coordinator.pinnedDescriptionStatus = reason + " 已保存 \(saved)/\(targets.count) \(unit)。"
        interruption = reason
      }
      // Never automatically repeat a failed worker request. A user pause
      // remains separate so retrying a failure cannot restart paused work.
      if job == .automatic, coordinator.importObservation != nil, !Task.isCancelled || coordinator.timedOut,
        let model = coordinator.model {
        coordinator.titleIndex.update(model.items)
        let unfinished = sources.compactMap { source -> UUID? in
          guard let item = model.store?.item(withID: source.id), coordinator.needsAutomaticMetadata(item)
          else { return nil }
          return source.id
        }
        if !unfinished.isEmpty {
          coordinator.interruptionReason = interruption ?? "部分素材未生成完整信息。"
          coordinator.interruptionDismissed = false
          coordinator.interruptedImports.formUnion(unfinished)
        } else if continuing, interruption == nil, saved == targets.count {
          coordinator.labellingReceipt = LabellingReceipt(count: saved)
        }
      }
    }
  }

  private func verifyModelFiles() async throws {
    let id = Self.modelID
    let manifest = manifest(id)
    let root = store.root
    try await offMain {
      try Task.checkCancellation()
      guard manifest.valid else { throw CocoaError(.fileReadCorruptFile) }
      let readOnly = PromptModelStore(root: root, mayWrite: { false }, manifest: { _ in manifest })
      try readOnly.verify(id)
    }
  }

  private func infer(
    _ sources: [Source], purpose: PromptWorkerPurpose = .imageMetadata,
    save: ([UUID: ImageMetadataRecipe.Result]) throws -> Void
  ) async throws {
    let directory = modelDirectory
    do {
      try await verifyModelFiles()
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      modelCheck = (error as? CocoaError)?.code == .fileReadCorruptFile ? .corrupt : .unreadable
      throw ModelReadFailure()
    }
    try Task.checkCancellation()
    startWatchdog()
    for offset in stride(from: 0, to: sources.count, by: 8) {
      try Task.checkCancellation()
      // Keep at most one worker batch on disk, including sampled video frames.
      let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
        "designer-notch-descriptions-" + UUID().uuidString, isDirectory: true)
      try FileManager.default.createDirectory(
        at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      defer { try? FileManager.default.removeItem(at: temp) }
      let group = Array(sources[offset..<min(offset + 8, sources.count)])
      if isGeneratingMetadata { metadataActivity = "读取素材 \(offset + 1)/\(sources.count)" }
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
            if self.isGeneratingMetadata, let id = event.imageID,
              let position = group.firstIndex(where: { $0.id.uuidString == id }) {
              self.metadataActivity = "正在标注 \(offset + position + 1)/\(sources.count)"
            }
          }
          guard let result = event.result, result.round == 1, ids.contains(result.imageID),
            completed.insert(result.imageID).inserted,
            result.stopReason == "stop", (1...request.maxTokens).contains(result.outputTokens),
            let id = UUID(uuidString: result.imageID) else { return }
          results[id] = ImageMetadataRecipe.parse(result.text)
        }
        // A valid name and description can be followed by an unusable tag line.
        // Reuse the same bounded PNGs for one tags-only pass, never a recursive retry.
        try Task.checkCancellation()
        let missing = inputs.filter { input in
          guard input.additionalVideoFramePaths == nil, let id = UUID(uuidString: input.id),
            let parsed = results[id], parsed.description != nil, parsed.tags == nil,
            let source = group.first(where: { $0.id == id }), isCurrent(source)
          else { return false }
          return imageTags[id] == nil || job == .regenerate(id)
        }
        if !missing.isEmpty && completed == ids {
          let tagsOnly = PromptWorkerRequest(model: Self.modelID, modelDirectory: directory.path,
            images: missing, repeats: 1, purpose: .pinnedDescription)
          if isGeneratingMetadata { metadataActivity = "正在补全标签" }
          deadline = clock.now.advanced(by: .seconds(120))
          try await runner.run(tagsOnly) { [weak self] event in
            guard let self, !Task.isCancelled else { return }
            if event.kind == .roundStarted { self.deadline = self.clock.now.advanced(by: .seconds(120)) }
            guard let result = event.result, result.round == 1, result.stopReason == "stop",
              (1...tagsOnly.maxTokens).contains(result.outputTokens),
              missing.contains(where: { $0.id == result.imageID }),
              let id = UUID(uuidString: result.imageID), let parsed = results[id] else { return }
            results[id] = parsed.fillingMissingTags(from: result.text)
          }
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
    discardStaleRegeneration()
    imageTags = descriptionStore.tagsByImage
    savedImageDescriptions = descriptionStore.descriptionsByImage
    refreshDescriptionDraft()
  }

  private func refreshDescriptionDraft() {
    if let item = selectedItem, !hasDraftEdits {
      savedDescription = savedImageDescriptions[item.id]
      draft = savedDescription ?? ""
    }
  }

  private struct ModelReadFailure: LocalizedError {
    var errorDescription: String? {
      "无法验证 Qwen 文件。请在灵感库齿轮菜单打开「本地模型…」检查。"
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
