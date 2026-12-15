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

  var validImageStorage: Bool {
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
  private let writeAccess: () -> Bool
  private let keepsDeletedItems: Bool
  private var trash: ShelfTrashStore {
    ShelfTrashStore(root: root.appendingPathComponent("RecentlyDeleted", isDirectory: true),
      noteLimit: limits.maxNoteBytes, writeAccess: writeAccess)
  }
  public var deletedItems: [ShelfDeletedItem] {
    keepsDeletedItems ? trash.entries(excluding: Set(items.map(\.id))) : []
  }
  public var deletedBytes: Int {
    deletedItems.reduce(0) { total, entry in
      if let text = entry.item.text { return total + text.utf8.count }
      guard let file = trash.file(for: entry) else { return total }
      return total + ((try? LocalStateIO.regularFileSize(file)) ?? 0)
    }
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
    copyIntoShelf: @escaping (URL, URL) throws -> Void, writeAccess: @escaping () -> Bool = { true }
  ) throws {
    self.copyIntoShelf = copyIntoShelf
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
    guard data.count <= manifestLimit else { throw ShelfError.storageFull }
    guard writeAccess() else { throw CocoaError(.fileWriteNoPermission) }
    try LocalStateIO.writeAtomic(data, to: manifest, maxBytes: manifestLimit)
    updateItems(updated)
  }
  private func checkCapacity(bytes: Int) throws {
    guard items.count < limits.maxItems else { throw ShelfError.tooManyItems }
    guard bytes <= limits.maxTotalBytes - usedBytes else { throw ShelfError.storageFull }
    if keepsDeletedItems {
      let capacity = try root.resourceValues(forKeys: [
        .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
      ])
      if let available = capacity.volumeAvailableCapacityForImportantUsage
        ?? capacity.volumeAvailableCapacity.map(Int64.init) {
        guard Int64(bytes) <= max(0, available - 32_000_000) else {
          throw CocoaError(.fileWriteOutOfSpace)
        }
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
    let name = destination.lastPathComponent
    var label = (title ?? source.lastPathComponent).trimmingCharacters(in: .whitespacesAndNewlines)
    if label.isEmpty { label = source.lastPathComponent }
    do {
      try copyIntoShelf(source, destination)
      let copiedSize = try importSize(of: destination)
      if checksDuplicates, let match = duplicateImage(of: destination, byteCount: copiedSize) {
        try FileManager.default.removeItem(at: destination)
        if preservingMetadata { return ShelfImportResult(item: match, wasDuplicate: true) }
        return try reuseImage(match, origin: imageOrigin, sourceURL: sourceURL,
          autoDescribeImage: autoDescribeImage)
      }
      try checkCapacity(bytes: copiedSize)
      var item = ShelfItem(title: String(label.prefix(160)), filename: name, recoveryID: recoveryID,
        autoDescribeImage: autoDescribeImage && !preservingMetadata,
        autoDescribeVideo: autoDescribeVideo && !preservingMetadata,
        imageOrigin: imageOrigin, sourceURL: sourceURL, created: created ?? Date())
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
      try persist([item] + items)
      return ShelfImportResult(item: item, wasDuplicate: false)
    } catch {
      try? FileManager.default.removeItem(at: destination)
      throw error
    }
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

  private func changePayload(
    _ item: ShelfItem, with source: URL, title: String, online: OnlineImage?, restore: Bool
  ) throws -> ShelfReplacementResult {
    guard writeAccess(), restore == (item.onlineImage != nil) else { throw ShelfError.staleItem }
    let previous = try currentRecord(item)
    guard let oldFile = fileURL(for: previous) else { throw CocoaError(.fileNoSuchFile) }
    let oldSize = try importSize(of: oldFile)
    let remaining = limits.maxTotalBytes - (usedBytes - oldSize)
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
    do {
      try deleteCopies([previous])
      return ShelfReplacementResult(item: replacement, removedPreviousFile: true)
    } catch {
      return ShelfReplacementResult(item: replacement, removedPreviousFile: false)
    }
  }

  private func importSize(of file: URL) throws -> Int {
    guard file.isFileURL else { throw ShelfError.invalidFile }
    let values = try file.resourceValues(forKeys: [
      .isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey,
    ])
    guard values.isRegularFile == true, values.isSymbolicLink != true, values.isAliasFile != true,
      let size = try LocalStateIO.regularFileSize(file)
    else { throw ShelfError.invalidFile }
    guard size <= limits.maxFileBytes else { throw ShelfError.fileTooLarge }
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
    var applied = 0
    let updated = try items.map { item in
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
      let suffix = file.pathExtension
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
    guard let file = fileURL(for: current),
      UTType(filenameExtension: file.pathExtension.lowercased())?.conforms(to: .movie) == true
    else { throw ShelfError.staleItem }
    guard let name = ImageContentTitle.cleanVideo(proposed) else { throw ShelfError.invalidVideoTitle }
    let title = name + "." + file.pathExtension
    guard title != current.title || current.videoNamePending == true else { return }
    var renamed = current
    renamed.videoNamePending = false
    if title != current.title {
      renamed.title = title
      renamed.originalVideoTitle = current.originalVideoTitle ?? current.title
    }
    try persist(items.map { $0.id == current.id ? renamed : $0 })
  }

  private func duplicateImage(of source: URL, byteCount: Int) -> ShelfItem? {
    items.first { item in
      guard item.onlineImage == nil, let file = fileURL(for: item),
        item.imageOrigin != nil || UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true,
        (try? LocalStateIO.regularFileSize(file)) == byteCount
      else { return false }
      return FileManager.default.contentsEqual(atPath: file.path, andPath: source.path)
    }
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
    guard let filename = item.filename,
      filename == URL(fileURLWithPath: filename).lastPathComponent,
      !filename.utf8.contains(0), filename.count > 37,
      UUID(uuidString: String(filename.prefix(36))) != nil,
      filename[filename.index(filename.startIndex, offsetBy: 36)] == "-"
    else { return nil }
    return root.appendingPathComponent(filename)
  }
  public func fileURL(for item: ShelfItem) -> URL? {
    guard self.item(withID: item.id) == item, let path = ownedPath(for: item),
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
    try deleteCopies([current])
  }
  public func clear() throws {
    let old = items
    if keepsDeletedItems {
      for item in old { try prepareDeletedCopy(item, wasPinned: false) }
    }
    try persist([])
    try deleteCopies(old)
  }

  public func fileURL(forDeleted entry: ShelfDeletedItem) -> URL? {
    guard keepsDeletedItems, positions[entry.id] == nil else { return nil }
    return trash.file(for: entry)
  }

  @discardableResult public func restoreDeleted(_ id: UUID) throws -> ShelfItem {
    guard keepsDeletedItems, writeAccess() else { throw CocoaError(.fileWriteNoPermission) }
    if let active = self.item(withID: id) { return active }
    let entry = try trash.entry(id)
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
