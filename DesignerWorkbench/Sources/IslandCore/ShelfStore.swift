import Darwin
import Foundation
import UniformTypeIdentifiers

public enum ShelfImageOrigin: String, Codable, Sendable {
  case file, drop, clipboard, screenshot, web

  public var title: String {
    switch self {
    case .file: "本地文件"
    case .drop: "拖入"
    case .clipboard: "剪贴板"
    case .screenshot: "截图"
    case .web: "网页图片"
    }
  }

  public static func webURL(_ url: URL) -> URL? {
    guard url.absoluteString.utf8.count <= 16_384,
      let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
      let host = components.host, !host.isEmpty, components.user == nil, components.password == nil
    else { return nil }
    return components.url
  }
}

public struct ShelfItem: Codable, Identifiable, Equatable, Sendable {
  /// A still keeps its source and presentation time even if either item is renamed.
  /// Existing images have no such marker and are never inferred from their names.
  public struct VideoFrame: Codable, Hashable, Sendable {
    public let videoID: UUID
    fileprivate let fileID: UUID
    public let value: Int64
    public let timescale: Int32
    public let usesMilliseconds: Bool
    public var seconds: Double { Double(value) / Double(timescale) }

    public func belongs(to video: ShelfItem) -> Bool {
      video.id == videoID && video.ownedFileID == fileID
    }

    fileprivate func sameFrame(as other: VideoFrame?) -> Bool {
      guard let other else { return false }
      return videoID == other.videoID && fileID == other.fileID && seconds == other.seconds
    }
  }

  public let id: UUID
  public fileprivate(set) var title: String
  public fileprivate(set) var filename: String?
  public let text: String?
  public let created: Date
  public let recoveryID: UUID?
  public fileprivate(set) var autoDescribeImage: Bool?
  public let autoDescribeVideo: Bool?
  public fileprivate(set) var imageOrigin: ShelfImageOrigin?
  public fileprivate(set) var sourceURL: URL?
  public fileprivate(set) var originalImageURL: URL?
  public fileprivate(set) var onlineImage: OnlineImage?
  public fileprivate(set) var videoFrame: VideoFrame?
  fileprivate var ownedFileID: UUID? { filename.flatMap { UUID(uuidString: String($0.prefix(36))) } }

  var validImageStorage: Bool {
    if let videoFrame {
      guard videoFrame.videoID != id, videoFrame.value >= 0, videoFrame.timescale > 0,
        filename != nil, text == nil, onlineImage == nil else { return false }
    }
    if let originalImageURL {
      guard imageOrigin == .web || imageOrigin == .drop,
        OnlineImage.reusableURL(originalImageURL) != nil else { return false }
    }
    guard let onlineImage else { return true }
    guard let filename else { return false }
    return originalImageURL != nil && onlineImage.valid && recoveryID == nil && text == nil
      && (filename.hasSuffix("-preview.png") || filename.hasSuffix("-preview.jpg"))
  }
  public fileprivate(set) var imageNamePending: Bool?
  public fileprivate(set) var originalImageTitle: String?
  public fileprivate(set) var videoNamePending: Bool?
  public fileprivate(set) var originalVideoTitle: String?
  public var needsImageContentTitle: Bool {
    imageNamePending ?? ImageContentTitle.needsReplacement(title)
  }
  public init(
    id: UUID = UUID(), title: String, filename: String? = nil, text: String? = nil,
    recoveryID: UUID? = nil, autoDescribeImage: Bool = false, autoDescribeVideo: Bool = false,
    imageOrigin: ShelfImageOrigin? = nil, sourceURL: URL? = nil, created: Date = Date()
  ) {
    self.id = id
    self.title = title
    self.filename = filename
    self.text = text
    self.created = created
    self.recoveryID = recoveryID
    self.autoDescribeImage = autoDescribeImage ? true : nil
    self.autoDescribeVideo = autoDescribeVideo ? true : nil
    self.imageOrigin = imageOrigin
    self.sourceURL = sourceURL.flatMap(ShelfImageOrigin.webURL)
  }
}

public struct ShelfImportResult: Sendable {
  public let item: ShelfItem
  public let wasDuplicate: Bool
}

public struct ShelfReplacementResult: Sendable {
  public let item: ShelfItem
  public let removedPreviousFile: Bool
}

public struct ShelfLimits: Sendable {
  public let maxItems: Int
  public let maxFileBytes: Int
  public let maxTotalBytes: Int
  public let maxNoteBytes: Int
  public init(
    maxItems: Int = 200, maxFileBytes: Int = 100_000_000, maxTotalBytes: Int = 2_000_000_000,
    maxNoteBytes: Int = 100_000
  ) {
    self.maxItems = maxItems
    self.maxFileBytes = maxFileBytes
    self.maxTotalBytes = maxTotalBytes
    self.maxNoteBytes = maxNoteBytes
  }
}
public enum ShelfError: LocalizedError {
  case tooManyItems, fileTooLarge, storageFull, noteTooLarge, invalidFile, invalidMetadata
  case cleanupIncomplete(Int)
  case partialMove, staleItem, invalidImageTitle, invalidVideoTitle
  public var errorDescription: String? {
    switch self {
    case .tooManyItems: return "灵感库已达条目上限。"
    case .fileTooLarge: return "文件超过大小上限。"
    case .storageFull: return "灵感库空间不足。"
    case .noteTooLarge: return "文字过长。请分段保存。"
    case .invalidFile: return "请选择普通本地文件。"
    case .invalidMetadata: return "无法读取灵感库记录。"
    case .cleanupIncomplete(let count): return "有 \(count) 个副本未能删除。"
    case .staleItem: return "素材已变更。请重新选择。"
    case .partialMove: return "文件已另存。灵感库副本移除失败。"
    case .invalidImageTitle: return "未生成有效的图片名称。"
    case .invalidVideoTitle: return "未生成有效的视频名称。"
    }
  }
}

/// Owns copies only. Never deletes or relocates an imported original.
public final class ShelfStore {
  public let root: URL
  public private(set) var items: [ShelfItem] = []
  private var positions: [UUID: Int] = [:]
  private let limits: ShelfLimits
  private let copyIntoShelf: (URL, URL) throws -> Void
  private let availableBytes: (URL) throws -> Int64?
  private let writeAccess: () -> Bool
  private let keepsDeletedItems: Bool
  private var trash: ShelfTrashStore {
    ShelfTrashStore(root: root.appendingPathComponent("RecentlyDeleted", isDirectory: true),
      noteLimit: limits.maxNoteBytes, writeAccess: writeAccess)
  }
  public var deletedItems: [ShelfDeletedItem] {
    keepsDeletedItems ? trash.entries(excluding: Set(items.map(\.id))) : []
  }
  // The live window and pin bar share a listing for this session. Inspection,
  // backup and file access still read the validated records on disk.
  private var listedDeletions: [ShelfDeletedItem]?
  package var deletionListing: [ShelfDeletedItem] {
    if let listedDeletions { return listedDeletions }
    let entries = deletedItems
    listedDeletions = entries
    return entries
  }

  private func listDeletion(_ id: UUID) {
    guard keepsDeletedItems, listedDeletions != nil else { return }
    guard let entry = try? trash.entry(id) else { listedDeletions = nil; return }
    // A previously prepared snapshot can predate later deletions.
    let offset = listedDeletions?.firstIndex { $0.deletedAt < entry.deletedAt }
    if let offset { listedDeletions?.insert(entry, at: offset) }
    else { listedDeletions?.append(entry) }
  }

  public var deletedBytes: Int {
    let reader = trash
    return deletedItems.reduce(0) { $0 + reader.byteCount(for: $1) }
  }

  package static func deletedBytes(for entries: [ShelfDeletedItem], in root: URL) async throws -> Int {
    let reader = ShelfTrashStore(root: root.appendingPathComponent("RecentlyDeleted", isDirectory: true),
      writeAccess: { false })
    var total = 0
    for entry in entries {
      try Task.checkCancellation()
      total += reader.byteCount(for: entry)
    }
    return total
  }
  private var manifest: URL { root.appendingPathComponent("shelf.json") }
  private let manifestLimit = 32_000_000
  public var usedBytes: Int {
    items.reduce(0) { result, item in
      if let text = item.text { return result + text.utf8.count }
      guard let file = fileURL(for: item) else { return result }
      return result + ((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }
  }
  public convenience init(
    root: URL, limits: ShelfLimits = ShelfLimits(), createIfMissing: Bool = true,
    keepsDeletedItems: Bool = false,
    writeAccess: @escaping () -> Bool = { true }
  ) throws {
    try self.init(
      root: root, limits: limits, createIfMissing: createIfMissing, keepsDeletedItems: keepsDeletedItems,
      copyIntoShelf: { try FileManager.default.copyItem(at: $0, to: $1) }, writeAccess: writeAccess)
  }
  init(
    root: URL, limits: ShelfLimits, createIfMissing: Bool = true,
    keepsDeletedItems: Bool = false,
    availableBytes: @escaping (URL) throws -> Int64? = ShelfStore.volumeCapacity,
    copyIntoShelf: @escaping (URL, URL) throws -> Void, writeAccess: @escaping () -> Bool = { true }
  ) throws {
    self.copyIntoShelf = copyIntoShelf
    self.availableBytes = availableBytes
    self.writeAccess = writeAccess
    self.keepsDeletedItems = keepsDeletedItems
    guard !createIfMissing || writeAccess() else { throw CocoaError(.fileWriteNoPermission) }
    self.root = root
    self.limits = limits
    try LocalStateIO.ensureDirectory(root, create: createIfMissing)
    if let data = try LocalStateIO.readIfPresent(manifest, maxBytes: manifestLimit) {
      let decoded = try JSONDecoder().decode([ShelfItem].self, from: data)
      guard decoded.count <= limits.maxItems, Set(decoded.map(\.id)).count == decoded.count else {
        throw ShelfError.invalidMetadata
      }
      let origins = decoded.compactMap(\.recoveryID)
      guard Set(origins).count == origins.count else { throw ShelfError.invalidMetadata }
      let filenames = decoded.compactMap(\.filename)
      guard Set(filenames).count == filenames.count else { throw ShelfError.invalidMetadata }
      for item in decoded {
        guard !item.title.isEmpty, item.title.count <= 160,
          (item.filename == nil) != (item.text == nil),
          item.imageOrigin == nil || item.filename != nil, item.validImageStorage,
          item.sourceURL.map({ ShelfImageOrigin.webURL($0) != nil && item.filename != nil }) ?? true
        else { throw ShelfError.invalidMetadata }
        if let text = item.text {
          guard text.utf8.count <= limits.maxNoteBytes else { throw ShelfError.invalidMetadata }
        }
        if item.filename != nil {
          guard ownedPath(for: item) != nil else { throw ShelfError.invalidMetadata }
        }
      }
      updateItems(decoded)
    }
  }

  // Index records, not file URLs. Each lookup still verifies the owned file on disk.
  private func updateItems(_ records: [ShelfItem]) {
    positions = Dictionary(uniqueKeysWithValues: records.indices.map { (records[$0].id, $0) })
    items = records
  }

  public func item(withID id: UUID) -> ShelfItem? {
    positions[id].map { items[$0] }
  }

  private func persist(_ updated: [ShelfItem]) throws {
    let data = try JSONEncoder().encode(updated)
    try persist(updated, encoded: data)
  }

  private func persist(_ updated: [ShelfItem], encoded data: Data) throws {
    guard data.count <= manifestLimit else { throw ShelfError.storageFull }
    guard writeAccess() else { throw CocoaError(.fileWriteNoPermission) }
    try LocalStateIO.writeAtomic(data, to: manifest, maxBytes: manifestLimit)
    updateItems(updated)
  }
  /// The production library is limited by available disk space, not a fixed
  /// aggregate quota. Only bounded stores need an inventory for each write.
  private func remainingQuota(replacing oldSize: Int = 0) -> Int {
    guard limits.maxTotalBytes != .max else { return .max }
    return limits.maxTotalBytes - max(0, usedBytes - oldSize)
  }
  private static func volumeCapacity(_ folder: URL) throws -> Int64? {
    var volume = folder
    volume.removeAllCachedResourceValues()
    let values = try volume.resourceValues(forKeys: [
      .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
    ])
    return values.volumeAvailableCapacityForImportantUsage ?? values.volumeAvailableCapacity.map(Int64.init)
  }
  private func checkCapacity(bytes: Int, alreadyOnVolume: Bool = false) throws {
    guard items.count < limits.maxItems else { throw ShelfError.tooManyItems }
    guard bytes <= remainingQuota() else { throw ShelfError.storageFull }
    if keepsDeletedItems, let available = try availableBytes(root) {
      // A fresh capacity reading after the copy already reflects its disk
      // usage. Only the atomic manifest write still needs free space then.
      let reserve = Int64(manifestLimit)
      guard available >= reserve, alreadyOnVolume || Int64(bytes) <= available - reserve else {
        throw CocoaError(.fileWriteOutOfSpace)
      }
    }
  }
  @discardableResult public func importCopy(
    from source: URL, title: String? = nil, recoveryID: UUID? = nil, autoDescribeImage: Bool = false,
    autoDescribeVideo: Bool = false,
    imageOrigin: ShelfImageOrigin? = nil, sourceURL: URL? = nil, originalImageURL: URL? = nil, editedCopy: Bool = false,
    preservingMetadata: Bool = false, created: Date? = nil
  ) throws -> ShelfImportResult {
    guard writeAccess() else { throw CocoaError(.fileWriteNoPermission) }
    guard created?.timeIntervalSinceReferenceDate.isFinite ?? true else { throw ShelfError.invalidMetadata }
    if let recoveryID, items.contains(where: { $0.recoveryID == recoveryID }) {
      throw ShelfError.staleItem
    }
    let size = try importSize(of: source)
    let checksDuplicates = imageOrigin != nil && recoveryID == nil && !editedCopy
    if checksDuplicates, imageOrigin == .web, let link = originalImageURL,
      let match = items.first(where: { $0.originalImageURL == link && $0.onlineImage?.bytes == size }),
      fileURL(for: match) != nil, let bytes = try LocalStateIO.readIfPresent(source, maxBytes: size),
      match.onlineImage?.matches(bytes) == true {
      return ShelfImportResult(item: match, wasDuplicate: true)
    }
    if checksDuplicates, let match = duplicateImage(of: source, byteCount: size) {
      if preservingMetadata { return ShelfImportResult(item: match, wasDuplicate: true) }
      return try reuseImage(match, origin: imageOrigin, sourceURL: sourceURL,
        autoDescribeImage: autoDescribeImage)
    }
    try checkCapacity(bytes: size)
    let destination = newOwnedPath(for: source)
    do {
      try copyIntoShelf(source, destination)
      let copiedSize = try importSize(of: destination)
      if checksDuplicates, let match = duplicateImage(of: destination, byteCount: copiedSize) {
        try FileManager.default.removeItem(at: destination)
        if preservingMetadata { return ShelfImportResult(item: match, wasDuplicate: true) }
        return try reuseImage(match, origin: imageOrigin, sourceURL: sourceURL,
          autoDescribeImage: autoDescribeImage)
      }
      try checkCapacity(bytes: copiedSize, alreadyOnVolume: true)
      let item = importedItem(source: source, destination: destination, title: title, recoveryID: recoveryID,
        autoDescribeImage: autoDescribeImage, autoDescribeVideo: autoDescribeVideo,
        imageOrigin: imageOrigin, sourceURL: sourceURL, originalImageURL: originalImageURL,
        editedCopy: editedCopy, preservingMetadata: preservingMetadata, created: created)
      try persist([item] + items)
      return ShelfImportResult(item: item, wasDuplicate: false)
    } catch {
      try? FileManager.default.removeItem(at: destination)
      throw error
    }
  }

  /// For explicit local URLs from Finder or the open panel. Never enqueue
  /// transient file representations whose lifetime ends in a drop callback.
  @MainActor public func importSelectedFile(
    from source: URL, isImage: Bool, isVideo: Bool, origin: ShelfImageOrigin = .file
  ) async throws -> ShelfImportResult {
    try await importLocalFile(from: source, isImage: isImage, isVideo: isVideo, origin: origin, metadata: nil)
  }

  /// A reviewed archive owns its extracted source until the operation returns.
  /// Preserve its title and dates, including on a retry of an existing import.
  @MainActor public func importPackageFile(
    from source: URL, isImage: Bool, title: String, sourceURL: URL?, created: Date?, previous: [UUID]
  ) async throws -> ShelfImportResult {
    guard created?.timeIntervalSinceReferenceDate.isFinite ?? true else { throw ShelfError.invalidMetadata }
    let metadata = LocalMetadata(title: title, sourceURL: sourceURL, created: created,
      previous: previous.compactMap { item(withID: $0) })
    return try await importLocalFile(from: source, isImage: isImage, isVideo: !isImage,
      origin: .file, metadata: metadata)
  }

  @MainActor public func importVideoFrame(
    from source: URL, video: ShelfItem, timeValue: Int64, timescale: Int32, usesMilliseconds: Bool, title: String,
    validateSource: @MainActor () -> Bool
  ) async throws -> ShelfImportResult {
    guard timeValue >= 0, timescale > 0, let fileID = video.ownedFileID, source.pathExtension.lowercased() == "png",
      !title.isEmpty, let file = fileURL(for: video),
      UTType(filenameExtension: file.pathExtension)?.conforms(to: .movie) == true
    else { throw ShelfError.invalidMetadata }
    let metadata = LocalMetadata(title: title, sourceURL: video.sourceURL, created: nil, previous: [],
      frame: ShelfItem.VideoFrame(videoID: video.id, fileID: fileID, value: timeValue,
        timescale: timescale, usesMilliseconds: usesMilliseconds))
    return try await importLocalFile(from: source, isImage: true, isVideo: false, origin: .file, metadata: metadata) {
      self.item(withID: video.id)?.filename == video.filename && validateSource()
    }
  }

  private struct LocalMetadata: Sendable {
    let title: String
    let sourceURL: URL?
    let created: Date?
    let previous: [ShelfItem]
    var frame: ShelfItem.VideoFrame?
  }

  private static func fileWork<T: Sendable>(_ action: @escaping @Sendable () async throws -> T) async throws -> T {
    let task = Task.detached(priority: .userInitiated, operation: action)
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: { task.cancel() }
  }

  @MainActor private func importLocalFile(from source: URL, isImage: Bool, isVideo: Bool,
    origin: ShelfImageOrigin, metadata: LocalMetadata?,
    validateSource: @MainActor () -> Bool = { true }) async throws -> ShelfImportResult {
    try Task.checkCancellation()
    guard validateSource() else { throw ShelfError.staleItem }
    guard writeAccess(), LocalStateIO.isPlainDirectoryOrMissing(root) else {
      throw CocoaError(.fileWriteNoPermission)
    }
    let scoped = metadata == nil && source.startAccessingSecurityScopedResource()
    defer { if scoped { source.stopAccessingSecurityScopedResource() } }

    let limit = limits.maxFileBytes
    let folder = root
    let records = items
    // A file selection or Finder drop can reuse a local movie. Package movies
    // have their own metadata and only match their recorded import IDs.
    let media: ComparableMedia? = isImage ? .image : (isVideo && metadata == nil ? .movie : nil)
    let (size, existing) = try await Self.fileWork { () throws -> (Int, ShelfItem?) in
      let size = try Self.importSize(of: source, limit: limit)
      // An archive receipt narrows video candidates, but never proves that
      // the bytes are unchanged. An edited video with the same ID is new.
      if let metadata {
        for item in metadata.previous {
          try Task.checkCancellation()
          guard let file = Self.checkedURL(for: item, in: folder),
            file.pathExtension.lowercased() == source.pathExtension.lowercased(),
            Self.sameContents(file, source, size: size, cancellable: true)
          else { continue }
          return (size, item)
        }
      }
      try Task.checkCancellation()
      let match = Self.duplicateMedia(media, of: source, byteCount: size, in: folder, records: records,
        matchingFrame: metadata?.frame, cancellable: true)
      return (size, match)
    }
    try Task.checkCancellation()
    guard writeAccess() else { throw CocoaError(.fileWriteNoPermission) }
    guard validateSource() else { throw ShelfError.staleItem }
    if let existing, fileURL(for: existing) != nil {
      if metadata != nil || !isImage { return ShelfImportResult(item: existing, wasDuplicate: true) }
      return try reuseImage(existing, origin: origin, sourceURL: nil, autoDescribeImage: true)
    }
    try checkCapacity(bytes: size)

    // Stage on the destination volume. The final move is a rename, and a cancelled
    // transfer never exposes a partial file among the library's owned assets.
    let transfer = try stagedFile(named: UUID().uuidString + fileSuffix(of: source))
    defer { discardStaging(for: transfer) }
    let copiedSize = try await Task.detached(priority: .userInitiated) {
      try FileManager.default.copyItem(at: source, to: transfer)
      return try Self.importSize(of: transfer, limit: limit)
    }.value
    let destination = newOwnedPath(for: source)
    let item = importedItem(source: source, destination: destination, title: metadata?.title,
      autoDescribeImage: isImage, autoDescribeVideo: isVideo, imageOrigin: isImage ? origin : nil,
      sourceURL: metadata?.sourceURL, editedCopy: metadata?.frame != nil,
      preservingMetadata: metadata != nil && metadata?.frame == nil, created: metadata?.created,
      frame: metadata?.frame)
    while true {
      try Task.checkCancellation()
      let snapshot = items
      let (match, updated, data) = try await Self.fileWork {
        // The second content check and manifest encoding read the same immutable
        // snapshot. Only the main actor can publish it, after checking freshness.
        async let duplicate = Self.duplicateMedia(media, of: transfer, byteCount: copiedSize, in: folder,
          records: snapshot, matchingFrame: metadata?.frame, cancellable: true)
        let updated = [item] + snapshot
        let data = try JSONEncoder().encode(updated)
        return await (duplicate, updated, data)
      }
      try Task.checkCancellation()
      guard writeAccess(), LocalStateIO.isPlainDirectoryOrMissing(root) else {
        throw CocoaError(.fileWriteNoPermission)
      }
      // Another import, edit or deletion may have completed during the scan.
      // Refresh the snapshot before committing, without copying the source again.
      guard snapshot == items else { continue }
      guard validateSource() else { throw ShelfError.staleItem }
      if let match {
        guard fileURL(for: match) != nil else { throw ShelfError.staleItem }
        if metadata != nil || !isImage { return ShelfImportResult(item: match, wasDuplicate: true) }
        return try reuseImage(match, origin: origin, sourceURL: nil, autoDescribeImage: true)
      }
      try checkCapacity(bytes: copiedSize, alreadyOnVolume: true)
      try FileManager.default.moveItem(at: transfer, to: destination)
      do {
        try persist(updated, encoded: data)
        return ShelfImportResult(item: item, wasDuplicate: false)
      } catch {
        _ = destination.path.withCString { unlink($0) }
        throw error
      }
    }
  }

  private func stagedFile(named name: String) throws -> URL {
    let staging = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
      appropriateFor: root, create: true)
    return staging.appendingPathComponent(name)
  }

  private func discardStaging(for file: URL) {
    _ = file.path.withCString { unlink($0) }
    _ = file.deletingLastPathComponent().path.withCString { rmdir($0) }
  }

  /// Publish the new file and record before cleaning up the previous library-owned copy.
  public func replaceOwnedCopy(
    _ item: ShelfItem, with source: URL, title: String
  ) throws -> ShelfReplacementResult {
    guard writeAccess() else { throw CocoaError(.fileWriteNoPermission) }
    return try changePayload(item, with: source, title: title, online: nil, restore: false)
  }

  public func keepThumbnail(_ item: ShelfItem, preview: URL, original: OnlineImage) throws -> ShelfReplacementResult {
    guard original.valid, item.originalImageURL != nil, item.onlineImage == nil,
      !item.needsImageContentTitle, item.recoveryID == nil,
      let file = fileURL(for: item), file.pathExtension.lowercased() == original.fileExtension,
      let data = try LocalStateIO.readIfPresent(file, maxBytes: original.bytes), original.matches(data),
      try importSize(of: preview) < original.bytes
    else { throw ShelfError.staleItem }
    return try changePayload(item, with: preview, title: item.title, online: original, restore: false)
  }

  public func restoreOriginal(_ item: ShelfItem, from source: URL) throws -> ShelfReplacementResult {
    guard let original = item.onlineImage, source.pathExtension.lowercased() == original.fileExtension
    else { throw ShelfError.invalidMetadata }
    return try changePayload(item, with: source, title: item.title, online: nil, restore: true)
  }

  package struct PackageOriginal: Sendable {
    package let id: UUID
    package let title: String
    package let thumbnail: String
    package let filename: String
    package let original: OnlineImage
    package let url: URL
  }

  /// A portable manifest replaces live thumbnail paths in memory. No record or
  /// payload is written to the user's shelf, including during a failed export.
  package func portableManifest() throws -> (data: Data, originals: [PackageOriginal]) {
    var originals: [PackageOriginal] = []
    let records = try items.map { item -> ShelfItem in
      try Task.checkCancellation()
      guard let original = item.onlineImage else { return item }
      guard let url = item.originalImageURL, let thumbnail = item.filename, item.validImageStorage
      else { throw ShelfError.invalidMetadata }
      let filename = UUID().uuidString + "-original." + original.fileExtension
      var local = item
      local.filename = filename
      local.onlineImage = nil
      local.imageNamePending = false
      guard local.validImageStorage else { throw ShelfError.invalidMetadata }
      originals.append(PackageOriginal(id: item.id, title: item.title, thumbnail: thumbnail,
        filename: filename, original: original, url: url))
      return local
    }
    let data = try JSONEncoder().encode(records)
    guard data.count <= manifestLimit else { throw ShelfError.storageFull }
    return (data, originals)
  }

  package enum OnlinePayload: Sendable {
    case original(Data)
    case thumbnail(Data, suffix: String, original: OnlineImage, validate: @Sendable (URL) -> Bool)
  }

  /// For the live library, prepare and verify on the destination volume before
  /// touching the current record. The exporter's isolated snapshot is synchronous.
  @MainActor package func saveOnlinePayload(_ change: OnlinePayload, for item: ShelfItem,
    canCommit: @MainActor () -> Bool
  ) async throws -> ShelfReplacementResult {
    try Task.checkCancellation()
    guard writeAccess(), LocalStateIO.isPlainDirectoryOrMissing(root), let old = fileURL(for: item),
      let version = LocalFileVersion.read(old, byteLimit: Int64(limits.maxFileBytes))
    else { throw ShelfError.staleItem }
    let online: OnlineImage?
    let name: String
    let data: Data
    switch change {
    case .original(let bytes):
      guard let original = item.onlineImage, original.valid, bytes.count == original.bytes
      else { throw ShelfError.invalidFile }
      online = nil
      name = "original." + original.fileExtension
      data = bytes
    case .thumbnail(let bytes, let suffix, let original, _):
      guard original.valid, item.originalImageURL != nil, item.onlineImage == nil,
        !item.needsImageContentTitle, item.recoveryID == nil, old.pathExtension.lowercased() == original.fileExtension,
        original.bytes == version.bytes, !bytes.isEmpty, bytes.count < original.bytes, bytes.count <= 4_000_000,
        suffix == "png" || suffix == "jpg" else { throw ShelfError.invalidMetadata }
      online = original
      name = "preview." + suffix
      data = bytes
    }
    guard data.count <= limits.maxFileBytes, data.count <= remainingQuota(replacing: Int(version.bytes))
    else { throw ShelfError.storageFull }
    let transfer = try stagedFile(named: name)
    defer { discardStaging(for: transfer) }
    let destination = newOwnedPath(for: transfer)
    var replacement = item
    replacement.filename = destination.lastPathComponent
    replacement.onlineImage = online
    replacement.imageNamePending = false
    guard replacement.validImageStorage else { throw ShelfError.invalidMetadata }
    let next = replacement
    let staged = try await Self.fileWork { () throws -> LocalFileVersion in
      try Task.checkCancellation()
      try LocalStateIO.writeAtomic(data, to: transfer, maxBytes: data.count)
      guard let stamp = LocalFileVersion.read(transfer, byteLimit: Int64(data.count)),
        stamp.bytes == data.count, let stored = try LocalStateIO.readIfPresent(transfer, maxBytes: data.count)
      else { throw ShelfError.invalidFile }
      try Task.checkCancellation()
      switch change {
      case .original:
        guard item.onlineImage?.matches(stored) == true else { throw ShelfError.invalidFile }
      case .thumbnail(_, _, let original, let validate):
        guard data == stored, validate(transfer), version.matches(old),
          let local = try LocalStateIO.readIfPresent(old, maxBytes: original.bytes),
          original.matches(local) else { throw ShelfError.staleItem }
      }
      return stamp
    }
    while true {
      try Task.checkCancellation()
      let snapshot = items
      let (updated, manifest) = try await Self.fileWork {
        let updated = snapshot.map { $0.id == item.id ? next : $0 }
        return (updated, try JSONEncoder().encode(updated))
      }
      try Task.checkCancellation()
      guard canCommit(), writeAccess(), LocalStateIO.isPlainDirectoryOrMissing(root),
        fileURL(for: item) == old, version.matches(old), staged.matches(transfer)
      else { throw ShelfError.staleItem }
      // A different asset may finish importing while the manifest is encoded.
      guard snapshot == items else { continue }
      guard data.count <= remainingQuota(replacing: Int(version.bytes)) else { throw ShelfError.storageFull }
      try Task.checkCancellation()
      try FileManager.default.moveItem(at: transfer, to: destination)
      do { try persist(updated, encoded: manifest) }
      catch {
        _ = destination.path.withCString { unlink($0) }
        throw error
      }
      return finishReplacement(of: item, with: next)
    }
  }

  private func changePayload(
    _ item: ShelfItem, with source: URL, title: String, online: OnlineImage?, restore: Bool
  ) throws -> ShelfReplacementResult {
    guard writeAccess(), restore == (item.onlineImage != nil) else { throw ShelfError.staleItem }
    let previous = try currentRecord(item)
    guard let oldFile = fileURL(for: previous) else { throw CocoaError(.fileNoSuchFile) }
    let oldSize = try importSize(of: oldFile)
    let remaining = remainingQuota(replacing: oldSize)
    guard try importSize(of: source) <= remaining else { throw ShelfError.storageFull }

    let destination = newOwnedPath(for: source)
    var replacement = previous
    replacement.filename = destination.lastPathComponent
    replacement.onlineImage = online
    if !restore && online == nil { replacement.originalImageURL = nil }
    guard replacement.validImageStorage else { throw ShelfError.invalidMetadata }
    replacement.title = String(title.prefix(160))
    if replacement.title.isEmpty { replacement.title = String(source.lastPathComponent.prefix(160)) }
    replacement.imageNamePending = false
    do {
      try copyIntoShelf(source, destination)
      guard try importSize(of: destination) <= remaining else { throw ShelfError.storageFull }
      if let original = previous.onlineImage {
        guard let data = try LocalStateIO.readIfPresent(destination, maxBytes: original.bytes),
          original.matches(data) else { throw ShelfError.invalidFile }
      }
      if online != nil {
        guard FileManager.default.contentsEqual(atPath: source.path, andPath: destination.path)
        else { throw ShelfError.invalidFile }
      }
      try persist(items.map { $0.id == previous.id ? replacement : $0 })
    } catch {
      try? FileManager.default.removeItem(at: destination)
      throw error
    }
    return finishReplacement(of: previous, with: replacement)
  }

  private func finishReplacement(of previous: ShelfItem, with replacement: ShelfItem) -> ShelfReplacementResult {
    do {
      try deleteCopies([previous])
      return ShelfReplacementResult(item: replacement, removedPreviousFile: true)
    } catch {
      return ShelfReplacementResult(item: replacement, removedPreviousFile: false)
    }
  }

  private func importedItem(
    source: URL, destination: URL, title: String? = nil, recoveryID: UUID? = nil,
    autoDescribeImage: Bool, autoDescribeVideo: Bool, imageOrigin: ShelfImageOrigin?,
    sourceURL: URL? = nil, originalImageURL: URL? = nil, editedCopy: Bool = false,
    preservingMetadata: Bool = false, created: Date? = nil, frame: ShelfItem.VideoFrame? = nil
  ) -> ShelfItem {
    let name = destination.lastPathComponent
    var label = (title ?? source.lastPathComponent).trimmingCharacters(in: .whitespacesAndNewlines)
    if label.isEmpty { label = source.lastPathComponent }
    var item = ShelfItem(title: String(label.prefix(160)), filename: name, recoveryID: recoveryID,
      autoDescribeImage: autoDescribeImage && !preservingMetadata,
      autoDescribeVideo: autoDescribeVideo && !preservingMetadata,
      imageOrigin: imageOrigin, sourceURL: sourceURL, created: created ?? Date())
    item.videoFrame = frame
    if !editedCopy && !preservingMetadata && (imageOrigin == .web || imageOrigin == .drop) {
      item.originalImageURL = originalImageURL.flatMap(OnlineImage.reusableURL)
    }
    if preservingMetadata {
      item.imageNamePending = false
      item.videoNamePending = false
    }
    if autoDescribeVideo && !editedCopy && !preservingMetadata {
      item.videoNamePending = true
    }
    if autoDescribeImage && !preservingMetadata {
      item.imageNamePending = !editedCopy
      if !editedCopy && ImageContentTitle.needsReplacement(item.title) {
        item.originalImageTitle = item.title
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HHmmss"
        let prefix = imageOrigin == .file || imageOrigin == .drop ? "图片" : imageOrigin?.title ?? "图片"
        item.title = prefix + " " + formatter.string(from: item.created) + fileSuffix(of: destination)
      }
    }
    return item
  }

  private func importSize(of file: URL) throws -> Int {
    try Self.importSize(of: file, limit: limits.maxFileBytes)
  }

  private static func importSize(of file: URL, limit: Int) throws -> Int {
    guard file.isFileURL else { throw ShelfError.invalidFile }
    let values = try file.resourceValues(forKeys: [
      .isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey,
    ])
    guard values.isRegularFile == true, values.isSymbolicLink != true, values.isAliasFile != true,
      let size = try LocalStateIO.regularFileSize(file)
    else { throw ShelfError.invalidFile }
    guard size <= limit else { throw ShelfError.fileTooLarge }
    return size
  }

  private func fileSuffix(of source: URL) -> String {
    let ext = source.pathExtension
    return ext.range(of: "^[A-Za-z0-9]{1,16}$", options: .regularExpression) == nil ? "" : "." + ext
  }

  private func newOwnedPath(for source: URL) -> URL {
    var basename = source.deletingPathExtension().lastPathComponent
    while basename.utf8.count > 150 { basename.removeLast() }
    if basename.isEmpty { basename = "file" }
    return root.appendingPathComponent(UUID().uuidString + "-" + basename + fileSuffix(of: source))
  }
  public func applyImageContentTitles(_ proposed: [UUID: String], replacingExisting: Bool = false) throws {
    try applyTitles(proposed, replacingExisting: replacingExisting, pendingVideos: [:])
  }

  /// Preserve both file identity and the first searchable title. Clear just
  /// the naming flag so in-flight automatic tagging can still finish.
  @discardableResult public func renameMedia(_ item: ShelfItem, to draft: String) throws -> ShelfItem {
    let current = try currentRecord(item)
    guard let name = ShelfMediaName(current), let index = positions[current.id],
      fileURL(for: current) != nil else { throw ShelfError.staleItem }
    var renamed = current
    renamed.title = try name.title(for: draft)
    if name.isVideo {
      renamed.videoNamePending = false
      if renamed.title != current.title { renamed.originalVideoTitle = current.originalVideoTitle ?? current.title }
    } else {
      renamed.imageNamePending = false
      if renamed.title != current.title { renamed.originalImageTitle = current.originalImageTitle ?? current.title }
    }
    guard renamed != current else { return current }
    var updated = items
    updated[index] = renamed
    try persist(updated)
    return renamed
  }

  /// Replay one batch of saved metadata, including mixed image and video
  /// imports, in a single manifest commit. A missing file stays pending.
  public func applyPendingContentTitles(images: [UUID: String], videos: [UUID: String]) throws {
    try applyTitles(images, replacingExisting: false, pendingVideos: videos)
  }

  private func applyTitles(_ proposed: [UUID: String], replacingExisting: Bool,
    pendingVideos: [UUID: String]) throws {
    var applied = 0
    let updated = try items.map { item in
      if item.videoNamePending == true, let name = pendingVideos[item.id] {
        return (try? videoRecord(item, titled: name)) ?? item
      }
      guard let proposal = proposed[item.id], replacingExisting || item.needsImageContentTitle else { return item }
      guard let name = ImageContentTitle.clean(proposal) else {
        if replacingExisting { throw ShelfError.invalidImageTitle }
        return item
      }
      guard let file = fileURL(for: item) else {
        if replacingExisting { throw ShelfError.staleItem }
        return item
      }
      let acceptsExtension = replacingExisting
        ? ImageContentTitle.imageExtensions.contains(file.pathExtension.lowercased())
        : item.imageOrigin != nil
      guard acceptsExtension || UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true else {
        if replacingExisting { throw ShelfError.staleItem }
        return item
      }
      var renamed = item
      let suffix = item.onlineImage?.fileExtension ?? file.pathExtension
      renamed.title = suffix.isEmpty ? name : name + "." + suffix
      renamed.imageNamePending = false
      if renamed.originalImageTitle == nil, item.title != renamed.title {
        renamed.originalImageTitle = item.title
      }
      applied += 1
      return renamed
    }
    if replacingExisting && applied != proposed.count { throw ShelfError.staleItem }
    if updated != items { try persist(updated) }
  }

  public func applyVideoContentTitle(_ proposed: String, to item: ShelfItem) throws {
    let current = try currentRecord(item)
    let renamed = try videoRecord(current, titled: proposed)
    guard renamed != current else { return }
    var updated = items
    guard let index = positions[current.id] else { throw ShelfError.staleItem }
    updated[index] = renamed
    try persist(updated)
  }

  /// Restore an earlier name verbatim, including its original-name search fields.
  /// Never let a naming change replace a newer file or unrelated shelf fields.
  public func restoreContentTitle(_ previous: ShelfItem, replacing expected: ShelfItem) throws {
    let current = try currentRecord(expected)
    var restored = current
    restored.title = previous.title
    restored.originalImageTitle = previous.originalImageTitle
    restored.originalVideoTitle = previous.originalVideoTitle
    restored.imageNamePending = previous.imageNamePending
    restored.videoNamePending = previous.videoNamePending
    guard restored == previous, let index = positions[current.id], fileURL(for: current) != nil
    else { throw ShelfError.staleItem }
    guard current != restored else { return }
    var updated = items
    updated[index] = restored
    try persist(updated)
  }

  private func videoRecord(_ current: ShelfItem, titled proposed: String) throws -> ShelfItem {
    guard let file = fileURL(for: current),
      UTType(filenameExtension: file.pathExtension.lowercased())?.conforms(to: .movie) == true
    else { throw ShelfError.staleItem }
    guard let name = ImageContentTitle.cleanVideo(proposed) else { throw ShelfError.invalidVideoTitle }
    let title = name + "." + file.pathExtension
    guard title != current.title || current.videoNamePending == true else { return current }
    var renamed = current
    renamed.videoNamePending = false
    if title != current.title {
      renamed.title = title
      renamed.originalVideoTitle = current.originalVideoTitle ?? current.title
    }
    return renamed
  }

  private func duplicateImage(of source: URL, byteCount: Int) -> ShelfItem? {
    Self.duplicateMedia(.image, of: source, byteCount: byteCount, in: root, records: items)
  }

  /// Compare regular files in bounded chunks. Never follow a link or wait
  /// on a special file if a path changed during an import.
  private static func sameContents(_ left: URL, _ right: URL, size: Int, cancellable: Bool) -> Bool {
    func reader(_ file: URL) -> FileHandle? {
      guard file.isFileURL else { return nil }
      let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
      guard fd >= 0 else { return nil }
      var info = stat()
      guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
        info.st_size == size else { close(fd); return nil }
      return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
    guard let a = reader(left), let b = reader(right) else { return false }
    defer { try? a.close(); try? b.close() }
    var remaining = size
    while remaining > 0 {
      let chunk = min(remaining, 1_048_576)
      guard !(cancellable && Task.isCancelled), let x = try? a.read(upToCount: chunk), x.count == chunk,
        let y = try? b.read(upToCount: chunk), x == y else { return false }
      remaining -= chunk
    }
    return (try? LocalStateIO.regularFileSize(left)) == size && (try? LocalStateIO.regularFileSize(right)) == size
  }

  private enum ComparableMedia: Sendable { case image, movie }

  private static func duplicateMedia(
    _ media: ComparableMedia?, of source: URL, byteCount: Int, in root: URL, records: [ShelfItem],
    matchingFrame: ShelfItem.VideoFrame? = nil, cancellable: Bool = false
  ) -> ShelfItem? {
    guard let media, media != .movie || byteCount > 0 else { return nil }
    // All stored filenames are validated single components. Size is only a
    // prefilter: avoid resolving a URL and checking Finder aliases for every
    // unrelated file, without keeping a stale size index across imports.
    let directory = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    defer { if directory >= 0 { close(directory) } }
    for item in records {
      if cancellable && Task.isCancelled { return nil }
      if let matchingFrame, !matchingFrame.sameFrame(as: item.videoFrame) { continue }
      guard item.onlineImage == nil, let filename = item.filename else { continue }
      if directory >= 0 {
        var info = stat()
        guard fstatat(directory, filename, &info, AT_SYMLINK_NOFOLLOW) == 0,
          info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_size == byteCount
        else { continue }
      }
      guard let file = checkedURL(for: item, in: root),
        (try? LocalStateIO.regularFileSize(file)) == byteCount
      else { continue }
      switch media {
      case .image:
        guard item.imageOrigin != nil || UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true
        else { continue }
      case .movie:
        guard item.imageOrigin == nil, UTType(filenameExtension: file.pathExtension)?.conforms(to: .movie) == true
        else { continue }
      }
      if sameContents(file, source, size: byteCount, cancellable: cancellable) { return item }
    }
    return nil
  }
  private func reuseImage(
    _ item: ShelfItem, origin: ShelfImageOrigin?, sourceURL: URL?, autoDescribeImage: Bool
  ) throws -> ShelfImportResult {
    var result = item
    if result.imageOrigin == nil { result.imageOrigin = origin }
    if result.sourceURL == nil { result.sourceURL = sourceURL.flatMap(ShelfImageOrigin.webURL) }
    if autoDescribeImage { result.autoDescribeImage = true }
    if item != result {
      try persist(items.map { $0.id == item.id ? result : $0 })
    }
    return ShelfImportResult(item: result, wasDuplicate: true)
  }
  public func add(text: String, preservingWhitespace: Bool = false) throws {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    let text = preservingWhitespace ? text : trimmed
    guard text.utf8.count <= limits.maxNoteBytes else { throw ShelfError.noteTooLarge }
    try checkCapacity(bytes: text.utf8.count)
    try persist([ShelfItem(title: String(text.prefix(60)), text: text)] + items)
  }
  private func ownedPath(for item: ShelfItem) -> URL? {
    Self.ownedPath(for: item, in: root)
  }

  private static func ownedPath(for item: ShelfItem, in root: URL) -> URL? {
    guard let filename = item.filename,
      filename == URL(fileURLWithPath: filename, isDirectory: false).lastPathComponent,
      !filename.utf8.contains(0), filename.count > 37,
      UUID(uuidString: String(filename.prefix(36))) != nil,
      filename[filename.index(filename.startIndex, offsetBy: 36)] == "-"
    else { return nil }
    return root.appendingPathComponent(filename, isDirectory: false)
  }
  public func fileURL(for item: ShelfItem) -> URL? {
    guard self.item(withID: item.id) == item else { return nil }
    return Self.checkedURL(for: item, in: root)
  }

  private static func checkedURL(for item: ShelfItem, in root: URL) -> URL? {
    guard let path = ownedPath(for: item, in: root),
      let values = try? path.resourceValues(forKeys: [
        .isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey,
      ]),
      values.isRegularFile == true, values.isSymbolicLink != true, values.isAliasFile != true
    else { return nil }
    return path
  }
  private func currentRecord(_ item: ShelfItem) throws -> ShelfItem {
    guard let current = self.item(withID: item.id), current == item else {
      throw ShelfError.staleItem
    }
    return current
  }
  public func exportCopy(_ item: ShelfItem, to destination: URL) throws {
    guard destination.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
    let current = try currentRecord(item)
    guard current.onlineImage == nil, let source = fileURL(for: current) else { throw CocoaError(.fileNoSuchFile) }
    try FileManager.default.copyItem(at: source, to: destination)
  }
  /// Partial failure preserves the destination copy; never rolls back by deleting user-visible output.
  public func moveOwnedCopy(_ item: ShelfItem, to destination: URL, wasPinned: Bool = false) throws {
    let current = try currentRecord(item)
    guard current.onlineImage == nil, let source = fileURL(for: current) else { throw CocoaError(.fileNoSuchFile) }
    guard destination.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
    // The final leaf does not exist yet; resolve its existing parent, not the full missing path.
    let target = destination.deletingLastPathComponent().resolvingSymlinksInPath()
      .appendingPathComponent(destination.lastPathComponent).standardizedFileURL
    let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL
    guard !target.pathComponents.starts(with: canonicalRoot.pathComponents) else {
      throw CocoaError(.fileWriteInvalidFileName)
    }
    try FileManager.default.copyItem(at: source, to: destination)
    do { try remove(item, wasPinned: wasPinned) } catch { throw ShelfError.partialMove }
  }
  private func deleteCopies(_ records: [ShelfItem]) throws {
    var failures = 0
    for item in records {
      guard let file = ownedPath(for: item) else { continue }
      do {
        if try LocalStateIO.itemExists(file) { try FileManager.default.removeItem(at: file) }
      } catch { failures += 1 }
    }
    if failures > 0 { throw ShelfError.cleanupIncomplete(failures) }
  }

  public func remove(_ item: ShelfItem, wasPinned: Bool = false) throws {
    guard positions[item.id] != nil else { return }
    let current = try currentRecord(item)
    if keepsDeletedItems { try prepareDeletedCopy(current, wasPinned: wasPinned) }
    try persist(items.filter { $0.id != current.id })
    listDeletion(current.id)
    try deleteCopies([current])
  }
  public func clear() throws {
    let old = items
    if keepsDeletedItems {
      for item in old { try prepareDeletedCopy(item, wasPinned: false) }
    }
    try persist([])
    listedDeletions = nil
    try deleteCopies(old)
  }

  public func fileURL(forDeleted entry: ShelfDeletedItem) -> URL? {
    guard keepsDeletedItems, positions[entry.id] == nil else { return nil }
    return trash.file(for: entry)
  }

  @discardableResult public func restoreDeleted(_ id: UUID) throws -> ShelfItem {
    guard keepsDeletedItems, writeAccess() else { throw CocoaError(.fileWriteNoPermission) }
    if let active = self.item(withID: id) { return active }
    let entry: ShelfDeletedItem
    do {
      entry = try trash.entry(id)
      if let listedDeletions, !listedDeletions.contains(entry) { throw ShelfError.staleItem }
    } catch {
      listedDeletions = nil
      throw error
    }
    let item = entry.item
    if let recoveryID = item.recoveryID, items.contains(where: { $0.recoveryID == recoveryID }) {
      throw ShelfError.staleItem
    }
    var copiedFile: URL?
    do {
      if item.filename != nil {
        guard let source = trash.file(for: entry), let destination = ownedPath(for: item),
          !items.contains(where: { $0.filename == item.filename })
        else { throw ShelfError.staleItem }
        try checkCapacity(bytes: try importSize(of: source))
        if try LocalStateIO.itemExists(destination) {
          guard (try? LocalStateIO.regularFileSize(destination)) != nil,
            FileManager.default.contentsEqual(atPath: source.path, andPath: destination.path)
          else { throw CocoaError(.fileWriteFileExists) }
        } else {
          copiedFile = destination
          try copyIntoShelf(source, destination)
          guard FileManager.default.contentsEqual(atPath: source.path, andPath: destination.path) else {
            throw CocoaError(.fileReadCorruptFile)
          }
        }
      } else {
        try checkCapacity(bytes: item.text?.utf8.count ?? 0)
      }
      try persist([item] + items)
    } catch {
      if let copiedFile { try? FileManager.default.removeItem(at: copiedFile) }
      throw error
    }
    // A cleanup interruption is harmless: the active ID hides any remaining snapshot.
    listedDeletions?.removeAll { $0.id == id }
    try? trash.discard(id)
    return item
  }

  private func prepareDeletedCopy(_ item: ShelfItem, wasPinned: Bool) throws {
    guard writeAccess() else { throw CocoaError(.fileWriteNoPermission) }
    let source = fileURL(for: item)
    if item.filename != nil && source == nil { throw CocoaError(.fileNoSuchFile) }
    try trash.prepare(item, source: source, wasPinned: wasPinned)
  }
}

public enum AgentState: Equatable, Sendable {
  case running, waitingApproval, waitingInput, idle, unavailable, failed
  public static func parse(_ status: [String: Any]) -> AgentState {
    switch status["type"] as? String {
    case "active":
      guard let flags = status["activeFlags"] as? [String],
        flags.allSatisfy({ ["waitingOnApproval", "waitingOnUserInput"].contains($0) })
      else { return .unavailable }
      if flags.contains("waitingOnApproval") { return .waitingApproval }
      if flags.contains("waitingOnUserInput") { return .waitingInput }
      return .running
    case "idle": return .idle  // Idle is not proof that a task completed.
    case "systemError": return .failed
    default: return .unavailable
    }
  }
}
