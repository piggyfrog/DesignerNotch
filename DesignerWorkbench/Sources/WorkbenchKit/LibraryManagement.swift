import AppKit
import Combine
import CryptoKit
import Darwin
import Foundation
import IslandCore
import UniformTypeIdentifiers

struct LibrarySummary: Sendable {
  struct Online: Sendable, Equatable {
    var count = 0
    var originalBytes: Int64 = 0
    var thumbnailBytes: Int64 = 0
  }
  let root: URL
  let itemCount: Int
  let hiddenLinkCount: Int
  let assetBytes: Int64
  let deletedBytes: Int64
  let modelBytes: Int64
  let freeBytes: Int64
  var awaitingFirstItem = false
  var online = Online()
  var previewCacheBytes: Int64?
  var indexVersion: LocalFileVersion?

  var countDescription: String {
    let visible = "\(itemCount.formatted()) 项素材"
    return hiddenLinkCount == 0 ? visible : visible + " · 另有 \(hiddenLinkCount.formatted()) 条隐藏链接"
  }

  var stillMatchesPreview: Bool {
    guard let indexVersion, LocalStateIO.isPlainDirectoryOrMissing(root) else { return false }
    let shelf = root.appendingPathComponent("Shelf")
    return LocalStateIO.isPlainDirectoryOrMissing(shelf)
      && indexVersion.matches(shelf.appendingPathComponent("shelf.json"))
  }
}

enum LibraryManagementError: LocalizedError {
  case invalidLibrary, invalidBackup, unsafePath, destinationExists, changed, disconnected, previewChanged
  case inUse, cannotWrite

  var errorDescription: String? {
    switch self {
    case .invalidLibrary: "请选择包含 Shelf 文件夹的设计岛资料库。"
    case .invalidBackup: "备份不完整或校验失败，请选择其他备份。"
    case .unsafePath: "资料库包含无法安全读取的路径。"
    case .destinationExists: "目标名称已被使用，请换一个名称或位置。"
    case .changed: "资料库在备份过程中发生变化，请稍后重试。"
    case .disconnected: "仍无法连接上次的资料库。请检查磁盘，或手动选择资料库。"
    case .previewChanged: "目标资料库已断开或发生变化。请重新检查后再打开。"
    case .inUse: "暂时无法打开这个资料库。如果其他应用正在使用，请先关闭后再试。"
    case .cannotWrite: "无法写入目标资料库。请检查磁盘是否只读，或选择其他资料库。"
    }
  }
}

/// Backups retain the original store layout and include a checked list of their contents.
/// Model weights can be installed again and are excluded along with transient receiver files.
enum LibraryArchive {
  static let receiptName = "designer-library-backup.json"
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

  /// Only the explicit New Library command writes a new empty index. A failed
  /// preview, an unavailable disk or a damaged library must never take this path.
  static func createEmpty(at destination: URL, outside current: URL) throws -> LibrarySummary {
    try Task.checkCancellation()
    try validateDestination(destination, outside: current)
    var parent = destination.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
    while parent.pathComponents.count > 1 {
      // A nested library would be swept into the enclosing library's backup.
      if FileManager.default.fileExists(atPath: parent.appendingPathComponent("Shelf/shelf.json").path)
        || isBackup(parent) {
        throw LibraryManagementError.unsafePath
      }
      parent.deleteLastPathComponent()
    }
    let stage = try makeStage(beside: destination)
    var committed = false
    defer { if !committed { try? FileManager.default.removeItem(at: stage) } }
    let shelf = stage.appendingPathComponent("Shelf", isDirectory: true)
    try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    try LocalStateIO.writeAtomic(JSONEncoder().encode([ShelfItem]()),
      to: shelf.appendingPathComponent("shelf.json"), maxBytes: 32_000_000)
    _ = try inspect(stage)
    try Task.checkCancellation()
    try validateDestination(destination, outside: current)
    try FileManager.default.moveItem(at: stage, to: destination)
    committed = true
    return try inspect(destination)
  }

  /// Only a known, open store can be empty before its first save. External selections,
  /// backup creation and restoration always require the on-disk index.
  static func currentSummary(_ root: URL, emptyStore: Bool) throws -> LibrarySummary {
    var summary = try readSummary(root, allowNewShelf: emptyStore)
    // Previews are disposable and excluded from backups. A missing or
    // unreadable cache must never prevent inspection of the actual library.
    summary.previewCacheBytes = try? OnlineImagePipeline.cachedBytes(in: root)
    try Task.checkCancellation()
    return summary
  }

  private static func readSummary(_ root: URL, allowNewShelf: Bool) throws -> LibrarySummary {
    try requireDirectory(root)
    let directory = root.appendingPathComponent("Shelf")
    guard LocalStateIO.isPlainDirectoryOrMissing(directory) else { throw LibraryManagementError.unsafePath }
    let index = directory.appendingPathComponent("shelf.json")
    let hasIndex = try LocalStateIO.regularFileSize(index) != nil
    let version = hasIndex ? LocalFileVersion.read(index, byteLimit: .max) : nil
    if !hasIndex {
      guard allowNewShelf, try LocalStateIO.itemExists(directory),
        try FileManager.default.contentsOfDirectory(atPath: directory.path).allSatisfy({ $0 == ".DS_Store" })
      else { throw LibraryManagementError.invalidLibrary }
    }
    let shelf = try ShelfStore(root: directory, limits: .library,
      createIfMissing: false, keepsDeletedItems: true, writeAccess: { false })
    try validateMetadata(in: root)
    var assetBytes: Int64 = 0
    var online = LibrarySummary.Online()
    var count = 0
    for item in shelf.items {
      try Task.checkCancellation()
      if ShelfGalleryCategory.kind(of: item).isVisible { count += 1 }
      if let text = item.text { assetBytes += Int64(text.utf8.count); continue }
      guard let file = shelf.fileURL(for: item), let size = try LocalStateIO.regularFileSize(file) else {
        throw LibraryManagementError.invalidLibrary
      }
      assetBytes += Int64(size)
      if let remote = item.onlineImage {
        online.count += 1
        online.originalBytes += Int64(remote.bytes)
        online.thumbnailBytes += Int64(size)
      }
    }
    let capacity = try root.resourceValues(forKeys: [
      .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
    ])
    return LibrarySummary(root: root, itemCount: count, hiddenLinkCount: shelf.items.count - count, assetBytes: assetBytes,
      deletedBytes: Int64(shelf.deletedBytes), modelBytes: try directoryBytes(root.appendingPathComponent("LocalModels")),
      freeBytes: capacity.volumeAvailableCapacityForImportantUsage
        ?? capacity.volumeAvailableCapacity.map(Int64.init) ?? 0, awaitingFirstItem: !hasIndex, online: online,
      indexVersion: version)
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
    return LibrarySummary(root: destination, itemCount: summary.itemCount, hiddenLinkCount: summary.hiddenLinkCount,
      assetBytes: summary.assetBytes,
      deletedBytes: summary.deletedBytes, modelBytes: 0, freeBytes: summary.freeBytes, online: summary.online)
  }

  /// Reuse the existing backup format. Stream known local files with their
  /// expected contents, then append each verified online original in turn.
  private struct PendingPackage {
    let writer: SafePackageArchive.Writer
    let root: URL
    let before: Inventory
    let originals: [ShelfStore.PackageOriginal]
    let receipt: Data
    let summary: LibrarySummary

    func finish() throws -> LibrarySummary {
      guard try inventory(root, excluding: excluded) == before else { throw LibraryManagementError.changed }
      try writer.appendData(receipt, path: receiptName)
      try writer.publish()
      return summary
    }
  }

  static func packageSnapshot(from root: URL, at destination: URL) throws -> LibrarySummary {
    try preparePackage(from: root, at: destination, resolveOriginals: false).finish()
  }

  static func completePackage(from root: URL, at destination: URL, using pipeline: OnlineImagePipeline,
    includeOnlineOriginals: Bool = true,
    progress: @Sendable (PackageProgress) -> Void = { _ in }) async throws -> LibrarySummary
  {
    progress(.checking)
    let package = try preparePackage(from: root, at: destination, resolveOriginals: includeOnlineOriginals,
      progress: progress)
    for (index, entry) in package.originals.enumerated() {
      try Task.checkCancellation()
      progress(.downloading(index: index + 1, total: package.originals.count, title: entry.title))
      let data: Data
      do { data = try await pipeline.originalData(entry.original, at: entry.url) }
      catch let reason as OnlineImageFailure {
        throw PackageOriginalFailure(id: entry.id, title: entry.title, reason: reason)
      }
      try package.writer.appendData(data, path: "Shelf/" + entry.filename)
    }
    progress(.verifying)
    return try package.finish()
  }

  private static func preparePackage(from root: URL, at destination: URL, resolveOriginals: Bool,
    progress: (PackageProgress) -> Void = { _ in }) throws -> PendingPackage
  {
    try Task.checkCancellation()
    try validateDestination(destination, outside: root)
    let before = try inventory(root, excluding: excluded)
    try validate(before)
    let summary = try inspect(root)
    let writer = try SafePackageArchive.Writer(from: root, at: destination)
    for directory in before.directories { try writer.appendDirectory(directory) }
    var originals: [ShelfStore.PackageOriginal] = []
    var skipped: Set<String> = []
    var files: [FileRecord] = []
    let includeOriginals = resolveOriginals && summary.online.count > 0
    if includeOriginals {
      let shelf = try ShelfStore(root: root.appendingPathComponent("Shelf"), limits: .library,
        createIfMissing: false, writeAccess: { false })
      let manifest = try shelf.portableManifest()
      originals = manifest.originals
      let index = "Shelf/shelf.json"
      skipped.insert(index)
      files.append(FileRecord(path: index, bytes: Int64(manifest.data.count), sha256: OnlineImage.digest(manifest.data)))
      for entry in originals {
        skipped.insert("Shelf/" + entry.thumbnail)
        files.append(FileRecord(path: "Shelf/" + entry.filename, bytes: Int64(entry.original.bytes),
          sha256: entry.original.sha256))
      }
      guard summary.online.count == originals.count, skipped.isSubset(of: Set(before.files.map(\.path)))
      else { throw LibraryManagementError.changed }
      try writer.appendData(manifest.data, path: index)
    }
    let local = before.files.filter { !skipped.contains($0.path) }
    files.append(contentsOf: local)
    let contents = Inventory(files: files.sorted { $0.path < $1.path }, directories: before.directories)
    try validate(contents)
    let receipt = try JSONEncoder().encode(Receipt(schema: 1, created: Date(), inventory: contents))
    guard receipt.count <= 32_000_000 else { throw PackageArchiveError.tooLarge }
    // Check expanded sizes before compressing a large selection or making
    // network requests. The writer still checks each entry as it is emitted.
    let limits = SafePackageArchive.Limits.standard
    guard files.count + contents.directories.count + 1 <= limits.maxEntries else {
      throw PackageArchiveError.tooLarge
    }
    var available = limits.maxTotalBytes - Int64(receipt.count)
    for file in files {
      guard file.bytes <= limits.maxFileBytes, file.bytes <= available else { throw PackageArchiveError.tooLarge }
      available -= file.bytes
    }
    let total = local.reduce(Int64(0)) { $0 + $1.bytes }
    var completed: Int64 = 0
    var lastUpdate = ContinuousClock.now
    progress(.writing(bytes: 0, total: total))
    for file in local {
      try writer.appendFile(file.path, size: file.bytes, sha256: file.sha256) { bytes in
        let now = ContinuousClock.now
        if now - lastUpdate >= .milliseconds(140) {
          lastUpdate = now
          progress(.writing(bytes: completed + bytes, total: total))
        }
      }
      completed += file.bytes
    }
    progress(.writing(bytes: completed, total: total))
    let delta = includeOriginals ? summary.online.originalBytes - summary.online.thumbnailBytes : 0
    let result = LibrarySummary(root: destination, itemCount: summary.itemCount,
      hiddenLinkCount: summary.hiddenLinkCount, assetBytes: summary.assetBytes + delta, deletedBytes: summary.deletedBytes,
      modelBytes: 0, freeBytes: summary.freeBytes, online: includeOriginals ? .init() : summary.online)
    return PendingPackage(writer: writer, root: root, before: before, originals: originals,
      receipt: receipt, summary: result)
  }

  private static func verifiedInventory(of backup: URL) throws -> Inventory {
    try requireDirectory(backup)
    guard let data = try LocalStateIO.readIfPresent(backup.appendingPathComponent(receiptName), maxBytes: 32_000_000),
      let receipt = try? JSONDecoder().decode(Receipt.self, from: data), receipt.schema == 1
    else { throw LibraryManagementError.invalidBackup }
    try validate(receipt.inventory)
    let before = try inventory(backup, excluding: [receiptName])
    guard before == receipt.inventory else { throw LibraryManagementError.invalidBackup }
    return before
  }

  /// Only a private, freshly extracted package can be adopted by rename. If
  /// Finder added anything outside the receipt, retain the filtered copy path.
  static func inspectExtraction(_ backup: URL) throws -> (summary: LibrarySummary, needsCopy: Bool) {
    let expected = try verifiedInventory(of: backup)
    let summary = try inspect(backup)
    var ignored = false
    let current = try inventory(backup, excluding: [receiptName], ignoredFinderFile: { ignored = true })
    guard current == expected else { throw LibraryManagementError.changed }
    return (summary, ignored)
  }

  static func restore(from backup: URL, at destination: URL) throws -> LibrarySummary {
    try validateDestination(destination, outside: backup)
    let before = try verifiedInventory(of: backup)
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

  static func validateDestination(_ destination: URL, outside source: URL) throws {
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

  private static func inventory(_ root: URL, excluding omitted: Set<String>, ignoredFinderFile: () -> Void = {}) throws
    -> Inventory
  {
    var files: [FileRecord] = []
    var directories: [String] = []
    func scan(_ directory: URL, prefix: String) throws {
      try requireDirectory(directory)
      for child in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
        try Task.checkCancellation()
        if child.lastPathComponent == ".DS_Store" { ignoredFinderFile(); continue }
        if prefix.isEmpty && omitted.contains(child.lastPathComponent) { continue }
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
  case added, reused, incomplete(wasNew: Bool, reason: String), libraryFull, failed(String)

  var addedThisSession: Bool {
    switch self {
    case .added: true
    case .incomplete(let wasNew, _): wasNew
    case .reused, .libraryFull, .failed: false
    }
  }

  var completed: Bool {
    switch self {
    case .added, .reused: true
    case .incomplete, .libraryFull, .failed: false
    }
  }

  var title: String {
    switch self {
    case .added: "已添加"
    case .reused: "已复用"
    case .incomplete: "待补全"
    case .libraryFull: "未添加"
    case .failed: "可重试"
    }
  }

  var help: String {
    switch self {
    case .added: "已添加到灵感库，无需重复导入"
    case .reused: "已关联灵感库中的现有素材"
    case .incomplete(_, let reason): "素材已保存，重试可补全信息。\(reason)"
    case .libraryFull: "新增素材已达上限。可在结束导入后切换资料库，再选择这项素材。"
    case .failed(let reason): reason
    }
  }
}

struct EagleImportIssues: Identifiable {
  let id = UUID()
  let rows: [LibraryImportIssue]
  let guidance: String?
  var list: String { rows.map(\.line).joined(separator: "\n") }

  init?(plan: EagleImportPlan, outcomes: [String: EagleImportOutcome]) {
    // Report only attempted rows. Unchecked and not-yet-processed items have
    // no outcome, and preflight skips already have a separate report.
    var entries: [(index: Int, name: String, reason: String)] = []
    var seen = Set<String>(), repeated = Set<String>()
    var full = true
    for (index, asset) in plan.assets.enumerated() {
      guard let status = outcomes[asset.id], !status.completed else { continue }
      let name = asset.displayName
      if !seen.insert(name).inserted { repeated.insert(name) }
      let reason: String
      switch status {
      case .libraryFull: reason = "资料库已满，未添加"
      case .failed(let message):
        full = false
        reason = "未添加 · " + Self.summary(message)
      case .incomplete(_, let message):
        full = false
        reason = "文件已保存，信息待补全 · " + Self.summary(message)
      case .added, .reused: continue
      }
      entries.append((index + 1, name, reason))
    }
    guard !entries.isEmpty else { return nil }
    rows = entries.map { entry in
      let title = repeated.contains(entry.name) ? "第 \(entry.index) 项 · \(entry.name)" : entry.name
      return LibraryImportIssue(name: title, reason: entry.reason)
    }
    guidance = full ? "资料库已满。可复制下列未添加的文件名，结束导入后换一个资料库再选取。" : nil
  }

  private static func summary(_ message: String) -> String {
    let text = message.components(separatedBy: CharacterSet.controlCharacters.union(.newlines))
      .joined(separator: " ").trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty, !text.contains("/") else { return "请检查原文件和资料库" }
    return text
  }
}

@MainActor final class LibraryManagement: ObservableObject {
  @Published var showing = false {
    didSet {
      guard showing != oldValue else { return }
      if showing {
        observeStorage()
      } else {
        storageObservation = nil
        storageRefresh?.cancel()
        storageRefresh = nil
        if !busy { clearPresentation() }
      }
    }
  }
  @Published private(set) var summary: LibrarySummary?
  @Published private(set) var summaryError: String?
  @Published private(set) var candidate: LibrarySummary?
  @Published private var reconnectionConfiguration: URL?
  @Published var previousLibrary: URL?
  @Published private(set) var busy = false
  @Published private(set) var cancelling = false
  @Published private(set) var operation: String?
  @Published private(set) var packageProgress: PackageProgress?
  @Published private(set) var failedOriginalID: UUID?
  @Published private(set) var exportedPackage: URL?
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
  private var storageObservation: AnyCancellable?
  private var storageRefresh: Task<Void, Never>?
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
      model.$pendingImports.map { $0 > 0 }.removeDuplicates(), prompts.$job.removeDuplicates(),
      model.$downloadingOriginals.map { !$0.isEmpty }.removeDuplicates()
    ).dropFirst().sink { [weak self] _ in
      guard let self, self.showing else { return }
      self.objectWillChange.send()
    }
    terminalObservation = terminal?.$phase.removeDuplicates().dropFirst().sink { [weak self] _ in
      guard let self, self.showing, self.candidate != nil else { return }
      self.objectWillChange.send()
    }
  }

  // Online conversions can finish after the sheet opens without touching
  // pendingImports. Coalesce changes, and never scan on model progress ticks.
  private func observeStorage() {
    storageObservation = Publishers.Merge3(
      model.$items.dropFirst().map { _ in () },
      model.$deletedItems.dropFirst().map { _ in () },
      prompts.$installed.removeDuplicates().dropFirst().map { _ in () }
    ).sink { [weak self] _ in
      guard let self, self.showing, self.canRefreshSummary else { return }
      self.storageRefresh?.cancel()
      self.storageRefresh = Task { @MainActor [weak self] in
        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        guard let self, self.showing, self.canRefreshSummary else { return }
        await self.refresh()
      }
    }
  }

  var root: URL { model.root }
  var remainingLibraryItems: Int? { model.remainingLibraryItems }
  var eagleCapacityWarning: String? {
    guard let remaining = remainingLibraryItems, eagleSelection.count > remaining else { return nil }
    return remaining == 0 ? "资料库已满，仅能复用已有素材" : "最多新增 \(remaining.formatted()) 项，已有素材可复用"
  }
  var labellingInstalled: Bool { prompts.installed }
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
    if !model.downloadingOriginals.isEmpty { return "正在取回在线原图" }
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

  var offersReconnection: Bool { reconnectionConfiguration != nil }
  func offerReconnection(configuration: URL = LibraryLocation.configuration) {
    // Keep the action available after closing the sheet. Only an explicit
    // click resolves the saved location, and a separate confirmation opens it.
    reconnectionConfiguration = configuration
  }

  func reconnectPreviousLibrary() {
    guard let configuration = reconnectionConfiguration else { return }
    previewLibrary {
      guard let selection = try? LibraryLocation.selected(in: configuration) else {
        throw LibraryManagementError.disconnected
      }
      return selection
    }
  }

  func revealCurrentLibrary() { NSWorkspace.shared.activateFileViewerSelecting([root]) }
  func revealExport() {
    guard let exportedPackage else { return }
    guard (try? LocalStateIO.regularFileSize(exportedPackage)) != nil else {
      self.exportedPackage = nil
      notice = nil
      error = "找不到刚导出的文件包，可能已被移动。"
      return
    }
    NSWorkspace.shared.activateFileViewerSelecting([exportedPackage])
  }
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
    failedOriginalID = nil
    exportedPackage = nil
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

  var hasEagleIssues: Bool { eagleOutcomes.values.contains { !$0.completed } }

  func eagleIssueReport() -> EagleImportIssues? {
    guard let eaglePreview, !busy else { return nil }
    return EagleImportIssues(plan: eaglePreview, outcomes: eagleOutcomes)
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
      case .libraryFull, .failed: failed += 1; continue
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

  private static let snapshotNotice = "可能包含剪贴板副本、最近删除的素材、隐藏链接和来源网址。分享前请检查。"
  static let packageHelp = "将整个资料库导出为 .\(LibraryPackage.pathExtension) 文件，不含本地模型。\n" + snapshotNotice
  static let backupHelp = "将整个资料库备份为 .designerlibrary 文件夹，不含本地模型。\n" + snapshotNotice
  var packageDescription: String {
    var message = Self.packageHelp
    let count = onlineCount
    if count > 0 {
      message += "\n当前资料库有 \(count) 张在线原图。"
    }
    if model.deletedItems.contains(where: { $0.item.onlineImage != nil }) {
      message += "\n最近删除的在线图片仍保留缩略图和网址。如需原图，请先恢复素材。"
    }
    return message
  }

  // This is a per-export choice. Never persist a previous opt-out or silently
  // switch an unsuccessful full export to one that depends on the source site.
  func packageOriginalsChoice() -> PackageOriginalsChoice? {
    let bytes = model.items.reduce(Int64(0)) { $0 + Int64($1.onlineImage?.bytes ?? 0) }
    return bytes > 0 ? PackageOriginalsChoice(bytes: bytes) : nil
  }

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
    panel.message = packageDescription
    panel.nameFieldStringValue = "设计岛灵感库-" + Self.timestamp + "." + LibraryPackage.pathExtension
    panel.canCreateDirectories = true
    let choice = packageOriginalsChoice()
    panel.accessoryView = choice?.accessoryView()
    guard let destination = selectedURL(in: panel) else { return }
    exportPackage(to: destination, includeOnlineOriginals: choice?.included ?? true)
  }

  func exportPackage(to destination: URL, includeOnlineOriginals: Bool = true) {
    guard readyToExport() else { return }
    showing = true
    let root = root
    run("正在打包并校验灵感库") { management in
      let (updates, channel) = AsyncStream.makeStream(of: PackageProgress.self, bufferingPolicy: .bufferingNewest(1))
      management.packageProgress = .checking
      let observer = Task { @MainActor in
        for await phase in updates {
          guard !Task.isCancelled else { return }
          management.packageProgress = phase
        }
      }
      defer {
        observer.cancel()
        channel.finish()
        management.packageProgress = nil
      }
      let result = try await LibraryArchive.completePackage(from: root, at: destination,
        using: management.model.onlineImages, includeOnlineOriginals: includeOnlineOriginals,
        progress: { channel.yield($0) })
      management.exportedPackage = result.root
      if result.online.count > 0 {
        management.notice = "已导出 \(result.itemCount) 项素材。其中 \(result.online.count) 张在线图片保留缩略图和网址，查看原图仍需联网。"
      } else {
        management.notice = "已导出 \(result.itemCount) 项素材到 \(destination.lastPathComponent)。"
      }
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
      let (plan, adjusted) = try await management.offMain {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false,
          attributes: [.posixPermissions: 0o700])
        let extracted = workspace.appendingPathComponent("contents", isDirectory: true)
        try SafePackageArchive.extract(package, to: extracted)
        let plan = try EaglePackageImport.inspect(extractedAt: extracted)
        let adjusted = try plan.assets.contains { asset in
          try Task.checkCancellation()
          return EagleEditableMetadata(asset: asset).adjusted
        }
        return (plan, adjusted)
      }
      try Task.checkCancellation()
      management.eagleWorkspace = workspace
      management.eagleMetadataAdjusted = adjusted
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
      guard let store = management.model.store else { throw CocoaError(.fileWriteNoPermission) }
      let root = management.model.root, items = management.model.items
      let existing = management.folders.folders
      let (names, receipts) = try await management.offMain {
        let names = try EagleLibraryImport.folderNames(for: selected, plan: plan, existing: existing)
        return (names, try EagleLibraryImport.previousImports(root: root, items: items))
      }
      try Task.checkCancellation()
      var previous = receipts.merging(management.eaglePartialImports) { $0 + $1 }
      var processed = 0
      for (index, asset) in selected.enumerated() {
        if Task.isCancelled { break }
        let wasAdded = management.eagleOutcomes[asset.id]?.addedThisSession == true
        management.operation = "正在导入 \(index + 1)/\(selected.count) · \(asset.name)"
        do {
          let result = try await EagleLibraryImport.transfer(asset, into: store, previous: previous[asset.id] ?? [])
          try management.withLibraryWrites {
            try EagleLibraryImport.record(result, for: asset, plan: plan, into: management.model,
              prompts: management.prompts, folders: management.folders, folderNames: names)
          }
          previous[asset.id, default: []].append(result.item.id)
          management.eagleOutcomes[asset.id] = wasAdded || !result.wasDuplicate ? .added : .reused
          management.eagleChoice.set(asset, selected: false)
        } catch is CancellationError {
          break
        } catch {
          if let partial = error as? EagleImportAssetFailure {
            previous[asset.id, default: []].append(partial.savedItem.id)
            management.eaglePartialImports[asset.id, default: []].append(partial.savedItem.id)
            management.eagleOutcomes[asset.id] = .incomplete(wasNew: wasAdded || partial.wasNew,
              reason: partial.underlying.localizedDescription)
          } else if management.eaglePartialImports[asset.id] == nil {
            if case ShelfError.tooManyItems = error {
              management.eagleOutcomes[asset.id] = .libraryFull
            } else {
              management.eagleOutcomes[asset.id] = .failed(error.localizedDescription)
            }
          }
        }
        processed += 1
        await Task.yield()
      }
      let remaining = selected.count - processed
      var message = management.eagleResultText
      if remaining > 0 { message += "已停止，剩余 \(remaining) 项可继续导入。" }
      management.notice = message
      if management.eagleSelection.isEmpty && !management.hasEagleIssues { management.discardEaglePreview() }
    }
  }

  /// Busy keeps all other writers paused. Each synchronous commit enables the normal
  /// lease and compare-and-swap checks without yielding to another UI action.
  private func withLibraryWrites<T>(_ action: () throws -> T) rethrows -> T {
    model.libraryOperationActive = false
    defer { model.libraryOperationActive = true }
    return try action()
  }

  func chooseNewLibrary() {
    guard readyToBegin() else { return }
    let panel = NSSavePanel()
    panel.title = "新建空白资料库"
    panel.prompt = "新建"
    panel.message = "选择新资料库的名称和位置。原有素材和本地模型留在原处，创建后再决定是否切换。"
    panel.nameFieldStringValue = "设计岛资料库"
    panel.canCreateDirectories = true
    panel.showsTagField = false
    guard let destination = selectedURL(in: panel) else { return }
    createLibrary(at: destination)
  }

  func createLibrary(at destination: URL) {
    guard !busy, candidate == nil, eaglePreview == nil else { return }
    showing = true
    let current = root
    run("正在新建资料库") { management in
      do {
        let summary = try await management.offMain {
          try LibraryArchive.createEmpty(at: destination, outside: current)
        }
        management.candidate = summary
        management.notice = "已新建空白资料库。取消切换会保留这个空库。"
      } catch LibraryManagementError.unsafePath {
        management.error = "请选择已有资料库和备份以外的可用位置。"
      }
    }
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
    previewLibrary { selection }
  }

  private func previewLibrary(resolve: @escaping @Sendable () throws -> URL) {
    guard !busy else { return }
    showing = true
    run("正在检查资料库") { management in
      let info = try await management.offMain {
        let selection = try resolve()
        guard !LibraryArchive.isBackup(selection) else { throw LibraryManagementError.invalidLibrary }
        return try LibraryArchive.inspect(selection)
      }
      try Task.checkCancellation()
      guard info.root.standardizedFileURL.path != management.root.standardizedFileURL.path else {
        management.notice = "已在使用这个资料库。"
        return
      }
      try management.checkAvailable(info)
      management.candidate = info
    }
  }

  func confirmSwitch() {
    guard let candidate, switchUnavailableReason == nil, readyToBegin() else { return }
    do {
      try checkAvailable(candidate)
      self.candidate = nil
      showing = false
      requestSwitch(candidate.root)
    } catch {
      if case LibraryManagementError.previewChanged = error {
        self.candidate = nil
        notice = nil
      }
      self.error = error.localizedDescription
    }
  }

  private func checkAvailable(_ info: LibrarySummary) throws {
    guard info.stillMatchesPreview else { throw LibraryManagementError.previewChanged }
    let lease: DirectoryLease
    do {
      lease = try DirectoryLease(root: info.root, createIfMissing: false)
    } catch CocoaError.fileLocking {
      throw LibraryManagementError.inUse
    } catch CocoaError.fileWriteNoPermission {
      throw LibraryManagementError.cannotWrite
    }
    guard lease.isValid else { throw LibraryManagementError.previewChanged }
    guard info.stillMatchesPreview else { throw LibraryManagementError.previewChanged }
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
    failedOriginalID = nil
    exportedPackage = nil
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
      catch let failure as PackageOriginalFailure {
        self.failedOriginalID = failure.id
        self.error = failure.localizedDescription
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
