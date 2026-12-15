import AppKit
import Combine
import CryptoKit
import Darwin
import Foundation
import IslandCore
import UniformTypeIdentifiers

struct LibrarySummary: Sendable {
  let root: URL
  let itemCount: Int
  let assetBytes: Int64
  let deletedBytes: Int64
  let modelBytes: Int64
  let freeBytes: Int64
  var awaitingFirstItem = false
}

enum LibraryManagementError: LocalizedError {
  case invalidLibrary, invalidBackup, unsafePath, destinationExists, changed

  var errorDescription: String? {
    switch self {
    case .invalidLibrary: "请选择包含 Shelf 文件夹的设计岛资料库。"
    case .invalidBackup: "备份不完整或校验失败，请选择其他备份。"
    case .unsafePath: "资料库包含无法安全读取的路径。"
    case .destinationExists: "目标目录已存在，请选择新的备份名称。"
    case .changed: "资料库在备份过程中发生变化，请稍后重试。"
    }
  }
}

/// Backups retain the original store layout and include a checked list of their contents.
/// Model weights can be installed again and are excluded along with transient receiver files.
enum LibraryArchive {
  private static let receiptName = "designer-library-backup.json"
  private static let excluded = Set([".writer-lock", "ChromeInbox", "ChromeNotchDrags", "LocalModels",
    OnlineImagePipeline.cacheFolder, "web-image-storage.json"])

  private struct FileRecord: Codable, Equatable {
    let path: String
    let bytes: Int64
    let sha256: String
  }

  private struct Inventory: Codable, Equatable {
    let files: [FileRecord]
    let directories: [String]
  }

  private struct Receipt: Codable {
    let schema: Int
    let created: Date
    let inventory: Inventory
  }

  static func inspect(_ root: URL) throws -> LibrarySummary {
    try readSummary(root, allowNewShelf: false)
  }

  /// Only a known, open store can be empty before its first save. External selections,
  /// backup creation and restoration always require the on-disk index.
  static func currentSummary(_ root: URL, emptyStore: Bool) throws -> LibrarySummary {
    try readSummary(root, allowNewShelf: emptyStore)
  }

  private static func readSummary(_ root: URL, allowNewShelf: Bool) throws -> LibrarySummary {
    try requireDirectory(root)
    let directory = root.appendingPathComponent("Shelf")
    guard LocalStateIO.isPlainDirectoryOrMissing(directory) else { throw LibraryManagementError.unsafePath }
    let hasIndex = try LocalStateIO.regularFileSize(directory.appendingPathComponent("shelf.json")) != nil
    if !hasIndex {
      guard allowNewShelf, try LocalStateIO.itemExists(directory),
        try FileManager.default.contentsOfDirectory(atPath: directory.path).allSatisfy({ $0 == ".DS_Store" })
      else { throw LibraryManagementError.invalidLibrary }
    }
    let shelf = try ShelfStore(root: directory, limits: .library,
      createIfMissing: false, keepsDeletedItems: true, writeAccess: { false })
    try validateMetadata(in: root)
    for item in shelf.items where item.filename != nil {
      try Task.checkCancellation()
      guard let file = shelf.fileURL(for: item), try LocalStateIO.regularFileSize(file) != nil else {
        throw LibraryManagementError.invalidLibrary
      }
    }
    let capacity = try root.resourceValues(forKeys: [
      .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
    ])
    return LibrarySummary(root: root, itemCount: shelf.items.filter { ShelfGalleryCategory.kind(of: $0).isVisible }.count, assetBytes: Int64(shelf.usedBytes),
      deletedBytes: Int64(shelf.deletedBytes), modelBytes: try directoryBytes(root.appendingPathComponent("LocalModels")),
      freeBytes: capacity.volumeAvailableCapacityForImportantUsage
        ?? capacity.volumeAvailableCapacity.map(Int64.init) ?? 0, awaitingFirstItem: !hasIndex)
  }

  private struct MetadataDescription: Decodable {
    let updated: Date
    let text: String?
    let description: String?
    let title: String?
    let tags: [String]?
  }

  private struct FolderState: Decodable {
    let folders: [InspirationFolder]
    let assignment: [UUID: UUID]
  }

  private static func validateMetadata(in root: URL) throws {
    _ = try PinnedImageStore(file: root.appendingPathComponent("pinned-images.json"), writeAccess: { false })
    if let bytes = try LocalStateIO.readIfPresent(root.appendingPathComponent("inspiration-folders.json"), maxBytes: 4_000_000) {
      let state = try JSONDecoder().decode(FolderState.self, from: bytes)
      let ids = Set(state.folders.map(\.id))
      guard state.folders.count <= 64, ids.count == state.folders.count,
        state.assignment.count <= 2 * ShelfLimits.library.maxItems,
        state.assignment.values.allSatisfy(ids.contains),
        state.folders.allSatisfy({ !$0.name.isEmpty && $0.name.count <= 48 && !$0.name.contains(where: \.isNewline) && $0.description.count <= 200 }),
        Set(state.folders.map { $0.name.folding(options: [.caseInsensitive, .widthInsensitive],
          locale: Locale(identifier: "en_US_POSIX")) }).count == state.folders.count
      else { throw LibraryManagementError.invalidLibrary }
    }
    if let bytes = try LocalStateIO.readIfPresent(root.appendingPathComponent("pinned-image-descriptions.json"), maxBytes: 2 * ShelfLimits.library.maxItems * 10_240) {
      let entries = try JSONDecoder().decode([UUID: MetadataDescription].self, from: bytes)
      guard entries.values.allSatisfy({ entry in
        entry.updated.timeIntervalSinceReferenceDate.isFinite
          && (entry.text != nil || entry.description != nil || entry.title != nil || entry.tags != nil)
          && (entry.title.map { !$0.isEmpty && $0.count <= 160 } ?? true)
          && (entry.tags.map { $0.count <= 24 } ?? true)
      }) else { throw LibraryManagementError.invalidLibrary }
    }
    let clipboard = root.appendingPathComponent("ClipboardLibrary")
    if try LocalStateIO.itemExists(clipboard) {
      _ = try ClipboardLibraryStore(root: clipboard, create: false, mayWrite: { false })
    }
  }

  static func isBackup(_ root: URL) -> Bool {
    (try? LocalStateIO.regularFileSize(root.appendingPathComponent(receiptName))) != nil
  }

  static func create(from root: URL, at destination: URL) throws -> LibrarySummary {
    let summary = try inspect(root)
    try validateDestination(destination, outside: root)
    let before = try inventory(root, excluding: excluded)
    let stage = try makeStage(beside: destination)
    var committed = false
    defer { if !committed { try? FileManager.default.removeItem(at: stage) } }
    try copy(before, from: root, to: stage)
    let receipt = Receipt(schema: 1, created: Date(), inventory: before)
    try LocalStateIO.writeAtomic(JSONEncoder().encode(receipt), to: stage.appendingPathComponent(receiptName),
      maxBytes: 32_000_000)
    guard try inventory(root, excluding: excluded) == before else { throw LibraryManagementError.changed }
    try Task.checkCancellation()
    try FileManager.default.moveItem(at: stage, to: destination)
    committed = true
    return LibrarySummary(root: destination, itemCount: summary.itemCount, assetBytes: summary.assetBytes,
      deletedBytes: summary.deletedBytes, modelBytes: 0, freeBytes: summary.freeBytes)
  }

  /// Resolve originals in a disposable snapshot only. Never change the live library to export a package.
  static func completePackage(from root: URL, at destination: URL, using pipeline: OnlineImagePipeline)
    async throws -> LibrarySummary
  {
    try validateDestination(destination, outside: root)
    let shelf = try ShelfStore(root: root.appendingPathComponent("Shelf"), limits: .library,
      createIfMissing: false, writeAccess: { false })
    guard shelf.items.contains(where: { $0.onlineImage != nil }) else {
      return try LibraryPackage.create(from: root, at: destination)
    }
    let workspace = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: workspace) }
    let staging = workspace.appendingPathComponent("library")
    try LocalStateIO.ensureDirectory(staging, create: true)
    let before = try inventory(root, excluding: excluded)
    try copy(before, from: root, to: staging)
    let staged = try ShelfStore(root: staging.appendingPathComponent("Shelf"), limits: .library,
      createIfMissing: false)
    for item in staged.items {
      guard let online = item.onlineImage, let url = item.originalImageURL else { continue }
      try Task.checkCancellation()
      let bytes = try await pipeline.originalData(online, at: url)
      let source = workspace.appendingPathComponent("original." + online.fileExtension)
      try LocalStateIO.writeAtomic(bytes, to: source, maxBytes: online.bytes)
      _ = try staged.restoreOriginal(item, from: source)
      try FileManager.default.removeItem(at: source)
    }
    guard try inventory(root, excluding: excluded) == before else { throw LibraryManagementError.changed }
    return try LibraryPackage.create(from: staging, at: destination)
  }

  static func restore(from backup: URL, at destination: URL) throws -> LibrarySummary {
    try requireDirectory(backup)
    try validateDestination(destination, outside: backup)
    guard let data = try LocalStateIO.readIfPresent(backup.appendingPathComponent(receiptName), maxBytes: 32_000_000),
      let receipt = try? JSONDecoder().decode(Receipt.self, from: data), receipt.schema == 1
    else { throw LibraryManagementError.invalidBackup }
    try validate(receipt.inventory)
    let before = try inventory(backup, excluding: [receiptName])
    guard before == receipt.inventory else { throw LibraryManagementError.invalidBackup }
    let stage = try makeStage(beside: destination)
    var committed = false
    defer { if !committed { try? FileManager.default.removeItem(at: stage) } }
    try copy(before, from: backup, to: stage)
    _ = try inspect(stage)
    guard try inventory(backup, excluding: [receiptName]) == before else {
      throw LibraryManagementError.changed
    }
    try Task.checkCancellation()
    try FileManager.default.moveItem(at: stage, to: destination)
    committed = true
    return try inspect(destination)
  }

  private static func requireDirectory(_ directory: URL) throws {
    guard directory.isFileURL, !directory.path.utf8.contains(0),
      try LocalStateIO.itemExists(directory), LocalStateIO.isPlainDirectoryOrMissing(directory)
    else { throw LibraryManagementError.unsafePath }
  }

  private static func validateDestination(_ destination: URL, outside source: URL) throws {
    guard destination.isFileURL, !destination.lastPathComponent.isEmpty,
      !destination.path.utf8.contains(0) else { throw LibraryManagementError.unsafePath }
    try requireDirectory(destination.deletingLastPathComponent())
    let sourceParts = source.resolvingSymlinksInPath().standardizedFileURL.pathComponents
    let targetParts = destination.deletingLastPathComponent().resolvingSymlinksInPath()
      .appendingPathComponent(destination.lastPathComponent).standardizedFileURL.pathComponents
    guard !targetParts.starts(with: sourceParts), !sourceParts.starts(with: targetParts) else {
      throw LibraryManagementError.unsafePath
    }
    guard try !LocalStateIO.itemExists(destination) else { throw LibraryManagementError.destinationExists }
  }

  private static func makeStage(beside destination: URL) throws -> URL {
    let stage = destination.deletingLastPathComponent()
      .appendingPathComponent(".designer-library-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    return stage
  }

  private static func validRelativePath(_ path: String) -> Bool {
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    return !parts.isEmpty && !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
      && !path.contains("\\") && !path.utf8.contains(0)
  }

  private static func validate(_ snapshot: Inventory) throws {
    let names = snapshot.files.map(\.path) + snapshot.directories
    guard Set(names).count == names.count, names.allSatisfy(validRelativePath),
      snapshot.files.allSatisfy({ $0.bytes >= 0 && $0.sha256.count == 64 }),
      names.allSatisfy({ !excluded.contains(String($0.split(separator: "/").first ?? "")) && $0 != receiptName })
    else { throw LibraryManagementError.invalidBackup }
  }

  private static func inventory(_ root: URL, excluding omitted: Set<String>) throws -> Inventory {
    var files: [FileRecord] = []
    var directories: [String] = []
    func scan(_ directory: URL, prefix: String) throws {
      try requireDirectory(directory)
      for child in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
        try Task.checkCancellation()
        if child.lastPathComponent == ".DS_Store" || (prefix.isEmpty && omitted.contains(child.lastPathComponent)) { continue }
        let relative = prefix + child.lastPathComponent
        guard validRelativePath(relative) else { throw LibraryManagementError.unsafePath }
        if LocalStateIO.isPlainDirectoryOrMissing(child) {
          try requireDirectory(child)
          directories.append(relative)
          try scan(child, prefix: relative + "/")
        } else {
          guard let size = try LocalStateIO.regularFileSize(child) else { throw LibraryManagementError.unsafePath }
          files.append(FileRecord(path: relative, bytes: Int64(size), sha256: try digest(child)))
        }
      }
    }
    try scan(root, prefix: "")
    return Inventory(files: files.sorted { $0.path < $1.path }, directories: directories.sorted())
  }

  private static func directoryBytes(_ directory: URL) throws -> Int64 {
    guard try LocalStateIO.itemExists(directory) else { return 0 }
    try requireDirectory(directory)
    var total: Int64 = 0
    for child in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
      try Task.checkCancellation()
      if LocalStateIO.isPlainDirectoryOrMissing(child) { total += try directoryBytes(child) }
      else if let size = try LocalStateIO.regularFileSize(child) { total += Int64(size) }
    }
    return total
  }

  private static func digest(_ file: URL, copyingTo destination: URL? = nil) throws -> String {
    let input = Darwin.open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard input >= 0 else { throw CocoaError(.fileReadNoPermission) }
    defer { Darwin.close(input) }
    var attributes = stat()
    guard fstat(input, &attributes) == 0, attributes.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
      throw LibraryManagementError.unsafePath
    }
    let reader = FileHandle(fileDescriptor: input, closeOnDealloc: false)
    let writer: FileHandle?
    if let destination {
      let output = Darwin.open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
      guard output >= 0 else { throw CocoaError(.fileWriteNoPermission) }
      writer = FileHandle(fileDescriptor: output, closeOnDealloc: true)
    } else { writer = nil }
    defer { try? writer?.close() }
    var hash = SHA256()
    var count: Int64 = 0
    while let bytes = try reader.read(upToCount: 1_048_576), !bytes.isEmpty {
      try Task.checkCancellation()
      count += Int64(bytes.count)
      guard count <= attributes.st_size else { throw LibraryManagementError.changed }
      hash.update(data: bytes)
      try writer?.write(contentsOf: bytes)
    }
    guard count == attributes.st_size else { throw LibraryManagementError.changed }
    try writer?.synchronize()
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
  }

  private static func copy(_ snapshot: Inventory, from root: URL, to destination: URL) throws {
    for path in snapshot.directories.sorted(by: { $0.count < $1.count }) {
      try Task.checkCancellation()
      try FileManager.default.createDirectory(at: destination.appendingPathComponent(path),
        withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    for file in snapshot.files {
      try Task.checkCancellation()
      let source = root.appendingPathComponent(file.path)
      guard try LocalStateIO.regularFileSize(source).map(Int64.init) == file.bytes,
        try digest(source, copyingTo: destination.appendingPathComponent(file.path)) == file.sha256
      else { throw LibraryManagementError.changed }
    }
    guard try inventory(destination, excluding: []) == snapshot else {
      throw LibraryManagementError.invalidBackup
    }
  }
}

enum EagleImportOutcome: Equatable {
  case added, reused, incomplete(wasNew: Bool, reason: String), failed(String)

  var addedThisSession: Bool {
    switch self {
    case .added: true
    case .incomplete(let wasNew, _): wasNew
    case .reused, .failed: false
    }
  }

  var completed: Bool {
    switch self {
    case .added, .reused: true
    case .incomplete, .failed: false
    }
  }

  var title: String {
    switch self {
    case .added: "已添加"
    case .reused: "已复用"
    case .incomplete: "待补全"
    case .failed: "可重试"
    }
  }

  var help: String {
    switch self {
    case .added: "已添加到灵感库，无需重复导入"
    case .reused: "已关联灵感库中的现有素材"
    case .incomplete(_, let reason): "素材已保存，重试可补全信息。\(reason)"
    case .failed(let reason): reason
    }
  }
}

@MainActor final class LibraryManagement: ObservableObject {
  @Published var showing = false {
    didSet { if !showing && !busy { clearPresentation() } }
  }
  @Published private(set) var summary: LibrarySummary?
  @Published private(set) var summaryError: String?
  @Published private(set) var candidate: LibrarySummary?
  @Published private(set) var busy = false
  @Published private(set) var cancelling = false
  @Published private(set) var operation: String?
  @Published private(set) var error: String?
  @Published private(set) var notice: String?
  @Published private(set) var eaglePreview: EagleImportPlan?
  @Published private(set) var eagleOutcomes: [String: EagleImportOutcome] = [:]
  private(set) var eagleMetadataAdjusted = false
  @Published private(set) var eagleChoice = EagleImportSelection()
  var eagleSelection: Set<String> {
    get { eagleChoice.ids }
    set {
      guard !busy, let plan = eaglePreview else { return }
      guard !newValue.isEmpty else { eagleChoice = EagleImportSelection(); return }
      eagleChoice = EagleImportSelection(plan) { newValue.contains($0.id) && eagleOutcomes[$0.id]?.completed != true }
    }
  }
  private let model: WorkbenchModel
  private let prompts: ImagePromptCoordinator
  private let folders: InspirationFolders
  private let terminal: EmbeddedTerminalSession?
  private let requestSwitch: (URL) -> Void
  private var task: Task<Void, Never>?
  private var availabilityObservation: AnyCancellable?
  private var terminalObservation: AnyCancellable?
  private var summaryRevision = 0
  private var eagleWorkspace: URL?
  private var eaglePartialImports: [String: [UUID]] = [:]

  init(model: WorkbenchModel, prompts: ImagePromptCoordinator, folders: InspirationFolders,
    terminal: EmbeddedTerminalSession? = nil,
    requestSwitch: @escaping (URL) -> Void) {
    self.model = model
    self.prompts = prompts
    self.folders = folders
    self.terminal = terminal
    self.requestSwitch = requestSwitch
    // Forward only state changes that affect an open management sheet, not model progress ticks.
    let interaction = model.$capturing.combineLatest(model.$sampling, model.$presentingDialog,
      model.$previewingImage.map { $0 != nil }.removeDuplicates())
    availabilityObservation = interaction.combineLatest(
      model.$pendingImports.map { $0 > 0 }.removeDuplicates(), prompts.$job.removeDuplicates()
    ).dropFirst().sink { [weak self] _ in
      guard let self, self.showing else { return }
      self.objectWillChange.send()
    }
    terminalObservation = terminal?.$phase.removeDuplicates().dropFirst().sink { [weak self] _ in
      guard let self, self.showing, self.candidate != nil else { return }
      self.objectWillChange.send()
    }
  }

  var root: URL { model.root }
  var imageStorageMode: ImageStorageMode {
    get { model.imageStorageMode }
    set {
      do {
        try model.setStorageMode(newValue)
        objectWillChange.send()
      } catch { self.error = "无法保存网页图片设置。" }
    }
  }
  var onlineCount: Int { model.items.filter { $0.onlineImage != nil }.count }
  var canRefreshSummary: Bool { !busy && model.pendingImports == 0 }
  var snapshotHint: String? {
    if summaryError != nil { return "请先检查当前资料库" }
    if summary?.awaitingFirstItem == true && model.items.isEmpty {
      return "添加首项素材后可备份或打包导出"
    }
    return nil
  }
  var unavailableReason: String? {
    if busy || model.libraryOperationActive { return "资料库操作进行中" }
    if !model.mayWrite { return "当前资料库不可写" }
    if model.pendingImports > 0 || !model.webImageImports.isEmpty || !model.webVideoImports.isEmpty {
      return "正在导入素材"
    }
    if let job = prompts.job { return job == .download ? "正在安装本地模型" : "正在生成素材信息" }
    if model.capturing { return "正在截屏" }
    if model.sampling { return "正在取色" }
    if model.presentingDialog { return "请先完成当前对话框中的操作" }
    return nil
  }

  var switchUnavailableReason: String? {
    if let unavailableReason { return unavailableReason }
    if model.previewingImage != nil { return "请先关闭图片预览，再切换资料库" }
    if terminal?.phase == .ending { return "正在结束终端会话" }
    if terminal?.hasLiveSession == true { return "请先结束终端会话，再切换资料库" }
    return nil
  }

  private func readyToBegin() -> Bool {
    guard unavailableReason == nil else {
      showing = true
      return false
    }
    // Recheck the external queue at action time, including after a file picker closes.
    guard !model.hasPendingBrowserImport else {
      error = "还有浏览器素材待接收，请在接收完成后重试。"
      showing = true
      return false
    }
    return true
  }

  func refresh() async {
    let root = root
    let emptyStore = model.store != nil && model.items.isEmpty && model.deletedItems.isEmpty
    summaryRevision &+= 1
    let revision = summaryRevision
    summaryError = nil
    do {
      let result = try await offMain { try LibraryArchive.currentSummary(root, emptyStore: emptyStore) }
      guard !Task.isCancelled, revision == summaryRevision else { return }
      summary = result
    } catch {
      guard !Task.isCancelled, revision == summaryRevision else { return }
      summary = nil
      summaryError = "无法读取当前资料库，请检查索引和素材文件。"
    }
  }

  func reportSwitchFailure(_ message: String) { error = message; showing = true }

  func revealCurrentLibrary() { NSWorkspace.shared.activateFileViewerSelecting([root]) }
  func cancel() {
    guard busy else { discardEaglePreview(); return }
    guard !cancelling else { return }
    cancelling = true
    task?.cancel()
  }
  func cancelSwitch() {
    guard !busy, candidate != nil else { return }
    candidate = nil
    error = nil
    notice = nil
  }

  private func clearPresentation() {
    discardEaglePreview()
    candidate = nil
    error = nil
    notice = nil
  }

  func discardEaglePreview() {
    eagleMetadataAdjusted = false
    eaglePreview = nil
    eagleChoice = EagleImportSelection()
    eagleOutcomes = [:]
    eaglePartialImports = [:]
    if let eagleWorkspace { try? FileManager.default.removeItem(at: eagleWorkspace) }
    eagleWorkspace = nil
  }

  var eagleRemainingCount: Int {
    (eaglePreview?.assets.count ?? 0) - eagleOutcomes.values.lazy.filter(\.completed).count
  }

  func selectRemainingEagleAssets() {
    guard !busy, let plan = eaglePreview else { return }
    eagleChoice = EagleImportSelection(plan) { eagleOutcomes[$0.id]?.completed != true }
  }

  func selectEagleAsset(_ asset: EagleImportAsset, selected: Bool) {
    guard !busy, eaglePreview != nil, eagleOutcomes[asset.id]?.completed != true else { return }
    eagleChoice.set(asset, selected: selected)
  }

  func closeEaglePreview() {
    guard !busy else { return }
    notice = eagleOutcomes.isEmpty ? nil : eagleResultText
    error = nil
    discardEaglePreview()
  }

  private var eagleResultText: String {
    var added = 0
    var reused = 0
    var incomplete = 0
    var failed = 0
    for result in eagleOutcomes.values {
      switch result {
      case .failed: failed += 1; continue
      case .incomplete: incomplete += 1
      case .added, .reused: break
      }
      if result.addedThisSession { added += 1 } else { reused += 1 }
    }
    var message = "已添加 \(added) 项，复用 \(reused) 项。"
    if incomplete > 0 { message += "\(incomplete) 项信息未补全。" }
    if failed > 0 { message += "\(failed) 项未导入。" }
    return message
  }

  private func readyToExport() -> Bool {
    guard readyToBegin() else { return false }
    if model.items.isEmpty,
      (try? LocalStateIO.itemExists(root.appendingPathComponent("Shelf/shelf.json"))) == false {
      showing = true
      return false
    }
    return true
  }

  private static let snapshotNotice = "可能包含剪贴板库副本、最近删除的素材和来源网址。分享前请检查。"
  static let packageHelp = "将整个资料库导出为 .\(LibraryPackage.pathExtension) 文件，不含本地模型。\n" + snapshotNotice
  static let backupHelp = "将整个资料库备份为 .designerlibrary 文件夹，不含本地模型。\n" + snapshotNotice

  // The native panel runs a nested event loop. Release the interaction guard before
  // validating the choice, so work started while the picker was open is rechecked.
  func withFilePicker(_ choose: () -> URL?) -> URL? {
    guard !model.presentingDialog else { return nil }
    model.presentingDialog = true
    defer { model.presentingDialog = false }
    return choose()
  }

  private func selectedURL(in panel: NSSavePanel) -> URL? {
    WorkbenchAppearance.apply(to: panel)
    return withFilePicker { panel.runModal() == .OK ? panel.url : nil }
  }

  func choosePackageDestination() {
    guard readyToExport() else { return }
    let panel = NSSavePanel()
    panel.title = "打包导出灵感库"
    panel.prompt = "导出"
    panel.message = Self.packageHelp + (onlineCount > 0
      ? "\n将联网获取并校验 \(onlineCount) 张在线原图。任何一张不可用时都不会导出残缺文件。" : "")
    panel.nameFieldStringValue = "设计岛灵感库-" + Self.timestamp + "." + LibraryPackage.pathExtension
    panel.canCreateDirectories = true
    guard let destination = selectedURL(in: panel) else { return }
    showing = true
    let root = root
    run("正在打包并校验灵感库") { management in
      let result = try await LibraryArchive.completePackage(from: root, at: destination,
        using: management.model.onlineImages)
      management.notice = "已导出 \(result.itemCount) 项素材到 \(destination.lastPathComponent)。"
    }
  }

  func chooseEaglePackage() {
    guard readyToBegin() else { return }
    let panel = NSOpenPanel()
    panel.title = "导入 Eagle 文件包"
    panel.prompt = "预览"
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.allowedContentTypes = [UTType(filenameExtension: "eaglepack") ?? .zip, .zip]
    guard let package = selectedURL(in: panel) else { return }
    previewEaglePackage(package)
  }

  func previewEaglePackage(_ package: URL) {
    guard readyToBegin() else { return }
    discardEaglePreview()
    candidate = nil
    showing = true
    let workspace = FileManager.default.temporaryDirectory
      .appendingPathComponent("designer-eagle-import-" + UUID().uuidString, isDirectory: true)
    run("正在读取 Eagle 文件包") { management in
      var retained = false
      defer { if !retained { try? FileManager.default.removeItem(at: workspace) } }
      let plan = try await management.offMain {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false,
          attributes: [.posixPermissions: 0o700])
        let extracted = workspace.appendingPathComponent("contents", isDirectory: true)
        try SafePackageArchive.extract(package, to: extracted)
        return try EaglePackageImport.inspect(extractedAt: extracted)
      }
      try Task.checkCancellation()
      management.eagleWorkspace = workspace
      management.eagleMetadataAdjusted = plan.assets.contains { EagleEditableMetadata(asset: $0).adjusted }
      management.eaglePreview = plan
      management.eagleChoice = EagleImportSelection(plan) { _ in true }
      retained = true
    }
  }

  func confirmEagleImport() {
    guard readyToBegin(), let plan = eaglePreview else { return }
    let selected = plan.assets.filter { eagleSelection.contains($0.id) && eagleOutcomes[$0.id]?.completed != true }
    guard !selected.isEmpty else { return }
    run("正在导入 Eagle 素材") { management in
      let names = try EagleLibraryImport.folderNames(for: selected, plan: plan, existing: management.folders.folders)
      let destinations = try management.withLibraryWrites {
        try EagleLibraryImport.createFolders(names: names, plan: plan, folders: management.folders)
      }
      var previous = try EagleLibraryImport.previousImports(in: management.model)
      previous.merge(management.eaglePartialImports) { $0 + $1 }
      var processed = 0
      var firstError: String?
      for (index, asset) in selected.enumerated() {
        if Task.isCancelled { break }
        let wasAdded = management.eagleOutcomes[asset.id]?.addedThisSession == true
        management.operation = "正在导入 \(index + 1)/\(selected.count) · \(asset.name)"
        do {
          let result = try management.withLibraryWrites {
            try EagleLibraryImport.importAsset(asset, plan: plan, into: management.model,
              prompts: management.prompts, folders: management.folders, destinations: destinations,
              previous: previous[asset.id] ?? [])
          }
          previous[asset.id, default: []].append(result.item.id)
          management.eagleOutcomes[asset.id] = wasAdded || !result.wasDuplicate ? .added : .reused
          management.eagleChoice.set(asset, selected: false)
        } catch {
          if let partial = error as? EagleImportAssetFailure {
            previous[asset.id, default: []].append(partial.savedItem.id)
            management.eaglePartialImports[asset.id, default: []].append(partial.savedItem.id)
            management.eagleOutcomes[asset.id] = .incomplete(wasNew: wasAdded || partial.wasNew,
              reason: partial.underlying.localizedDescription)
          } else if management.eaglePartialImports[asset.id] == nil {
            management.eagleOutcomes[asset.id] = .failed(error.localizedDescription)
          }
          if firstError == nil { firstError = "\(asset.name)：\(error.localizedDescription)" }
        }
        processed += 1
        await Task.yield()
      }
      let remaining = selected.count - processed
      var message = management.eagleResultText
      if remaining > 0 { message += "已停止，剩余 \(remaining) 项可继续导入。" }
      management.notice = message
      if let firstError { management.error = firstError }
      if management.eagleSelection.isEmpty { management.discardEaglePreview() }
    }
  }

  /// Busy keeps all other writers paused. Each synchronous commit enables the normal
  /// lease and compare-and-swap checks without yielding to another UI action.
  private func withLibraryWrites<T>(_ action: () throws -> T) rethrows -> T {
    model.libraryOperationActive = false
    defer { model.libraryOperationActive = true }
    return try action()
  }

  func chooseLibrary() {
    guard readyToBegin() else { return }
    let panel = NSOpenPanel()
    panel.title = "选择设计岛资料库"
    panel.prompt = "选择"
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    guard let selection = selectedURL(in: panel) else { return }
    previewLibrary(selection)
  }

  func previewLibrary(_ selection: URL) {
    guard !busy else { return }
    showing = true
    run("正在检查资料库") { management in
      guard !LibraryArchive.isBackup(selection) else { throw LibraryManagementError.invalidLibrary }
      let info = try await management.offMain { try LibraryArchive.inspect(selection) }
      try Task.checkCancellation()
      guard info.root.standardizedFileURL != management.root.standardizedFileURL else {
        management.notice = "已在使用这个资料库。"
        return
      }
      try management.checkAvailable(selection)
      management.candidate = info
    }
  }

  func confirmSwitch() {
    guard let candidate, switchUnavailableReason == nil, readyToBegin() else { return }
    do {
      try checkAvailable(candidate.root)
      self.candidate = nil
      showing = false
      requestSwitch(candidate.root)
    } catch { self.error = error.localizedDescription }
  }

  private func checkAvailable(_ root: URL) throws {
    let lease = try DirectoryLease(root: root)
    guard lease.isValid else { throw CocoaError(.fileLocking) }
  }

  func chooseBackupDestination() {
    guard readyToExport() else { return }
    let panel = NSSavePanel()
    panel.title = "备份灵感库"
    panel.prompt = "备份"
    panel.message = Self.backupHelp + (onlineCount > 0
      ? "\n在线图片保留网址、缩略图和搜索信息。如需包含原图，请选择打包导出。" : "")
    panel.nameFieldStringValue = "设计岛备份-" + Self.timestamp + ".designerlibrary"
    panel.canCreateDirectories = true
    guard let destination = selectedURL(in: panel) else { return }
    let root = root
    run("正在备份并校验资料库") { management in
      let result = try await management.offMain { try LibraryArchive.create(from: root, at: destination) }
      management.notice = "已备份 \(result.itemCount) 项素材。"
    }
  }

  func chooseRestoreBackup(packagesOnly: Bool = false) {
    guard readyToBegin() else { return }
    let panel = NSOpenPanel()
    panel.title = packagesOnly ? "导入设计岛文件包" : "选择设计岛文件包或备份"
    panel.prompt = "下一步"
    panel.canChooseFiles = true
    panel.canChooseDirectories = !packagesOnly
    panel.treatsFilePackagesAsDirectories = true
    panel.allowsMultipleSelection = false
    if packagesOnly {
      panel.allowedContentTypes = [UTType(filenameExtension: LibraryPackage.pathExtension) ?? .zip, .zip]
    }
    guard let backup = selectedURL(in: panel) else { return }
    let isDirectory = (try? backup.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    panel.title = "选择恢复位置"
    panel.prompt = "恢复"
    panel.message = "将在所选位置新建恢复后的资料库。"
    panel.directoryURL = backup.deletingLastPathComponent()
    panel.canCreateDirectories = true
    panel.allowedContentTypes = []
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    guard let parent = selectedURL(in: panel) else { return }
    showing = true
    let destination = parent.appendingPathComponent("设计岛资料库-恢复-" + Self.timestamp, isDirectory: true)
    let activePath = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
    let restoredPath = destination.resolvingSymlinksInPath().standardizedFileURL.pathComponents
    guard !restoredPath.starts(with: activePath), !activePath.starts(with: restoredPath) else {
      error = "请选择当前资料库以外的恢复位置。"
      return
    }
    run("正在恢复并校验备份") { management in
      management.candidate = try await management.offMain {
        if isDirectory { return try LibraryArchive.restore(from: backup, at: destination) }
        return try LibraryPackage.restore(from: backup, at: destination)
      }
      management.showing = true
      management.notice = "已恢复为独立资料库，请确认是否打开。"
    }
  }

  private func run(_ operation: String, action: @escaping @MainActor (LibraryManagement) async throws -> Void) {
    guard readyToBegin() else { return }
    candidate = nil
    busy = true
    model.libraryOperationActive = true
    self.operation = operation
    error = nil
    notice = nil
    task = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        self.model.libraryOperationActive = false
        self.busy = false
        self.cancelling = false
        self.operation = nil
        self.task = nil
        if !self.showing { self.clearPresentation() }
      }
      do {
        try Task.checkCancellation()
        try await action(self)
        try Task.checkCancellation()
      } catch is CancellationError {
        if self.notice == nil { self.notice = "操作已取消。" }
      }
      catch { self.error = error.localizedDescription }
    }
  }

  private func offMain<T: Sendable>(_ action: @escaping @Sendable () throws -> T) async throws -> T {
    let task = Task.detached(priority: .utility, operation: action)
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: { task.cancel() }
  }

  private static var timestamp: String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd-HHmmss"
    return formatter.string(from: Date())
  }
}
