import Darwin
import Foundation

public struct ShelfDeletedItem: Codable, Identifiable, Equatable, Sendable {
  public let item: ShelfItem
  public let deletedAt: Date
  public let wasPinned: Bool
  public var id: UUID { item.id }

  public init(item: ShelfItem, deletedAt: Date, wasPinned: Bool = false) {
    self.item = item
    self.deletedAt = deletedAt
    self.wasPinned = wasPinned
  }

  private enum CodingKeys: String, CodingKey { case item, deletedAt, wasPinned }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    item = try values.decode(ShelfItem.self, forKey: .item)
    deletedAt = try values.decode(Date.self, forKey: .deletedAt)
    wasPinned = try values.decodeIfPresent(Bool.self, forKey: .wasPinned) ?? false
  }
}

/// Snapshots are written before the active manifest is changed. Its active IDs decide
/// whether a snapshot is pending removal or belongs in Recently Deleted.
final class ShelfTrashStore {
  private struct Record: Codable {
    let entry: ShelfDeletedItem
    let payload: String?
  }

  private let root: URL
  private let writeAccess: () -> Bool
  private let noteLimit: Int
  private let recordLimit = 32_000_000

  init(root: URL, noteLimit: Int = 100_000, writeAccess: @escaping () -> Bool) {
    self.root = root
    self.noteLimit = noteLimit
    self.writeAccess = writeAccess
  }

  func entries(excluding activeIDs: Set<UUID>) -> [ShelfDeletedItem] {
    guard LocalStateIO.isPlainDirectoryOrMissing(root),
      let folders = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    else { return [] }
    return folders.compactMap { folder in
      guard let id = UUID(uuidString: folder.lastPathComponent), !activeIDs.contains(id),
        let record = try? read(id), record.entry.id == id
      else { return nil }
      return record.entry
    }.sorted { $0.deletedAt > $1.deletedAt }
  }

  func file(for entry: ShelfDeletedItem) -> URL? {
    payload(for: entry)?.url
  }

  func byteCount(for entry: ShelfDeletedItem) -> Int {
    entry.item.text?.utf8.count ?? payload(for: entry)?.size ?? 0
  }

  private func payload(for entry: ShelfDeletedItem) -> (url: URL, size: Int)? {
    guard let record = try? read(entry.id), record.entry == entry, let payload = record.payload else {
      return nil
    }
    let file = directory(entry.id).appendingPathComponent(payload)
    guard let size = try? LocalStateIO.regularFileSize(file) else { return nil }
    return (file, size)
  }

  func prepare(_ item: ShelfItem, source: URL?, wasPinned: Bool = false) throws {
    try requireWriteAccess()
    try LocalStateIO.ensureDirectory(root, create: true)
    let folder = directory(item.id)
    try LocalStateIO.ensureDirectory(folder, create: true)
    let previous = try read(item.id)
    if let previous, previous.entry.item == item, previous.entry.wasPinned == wasPinned {
      if source == nil && previous.payload == nil { return }
      if let source, let saved = file(for: previous.entry),
        FileManager.default.contentsEqual(atPath: source.path, andPath: saved.path)
      { return }
    }

    let payload = source.map { _ in UUID().uuidString + ".data" }
    let target = payload.map { folder.appendingPathComponent($0) }
    do {
      if let source, let target {
        guard let size = try LocalStateIO.regularFileSize(source) else {
          throw CocoaError(.fileNoSuchFile)
        }
        try FileManager.default.copyItem(at: source, to: target)
        guard try LocalStateIO.regularFileSize(target) == size else {
          throw CocoaError(.fileReadCorruptFile)
        }
      }
      try requireWriteAccess()
      let record = Record(entry: ShelfDeletedItem(item: item, deletedAt: Date(), wasPinned: wasPinned), payload: payload)
      try LocalStateIO.writeAtomic(JSONEncoder().encode(record), to: metadata(item.id), maxBytes: recordLimit)
    } catch {
      if let target { try? FileManager.default.removeItem(at: target) }
      throw error
    }
    // The new record is durable before the previous snapshot's bytes are discarded.
    if let old = previous?.payload, old != payload {
      let oldFile = folder.appendingPathComponent(old)
      if (try? LocalStateIO.regularFileSize(oldFile)) != nil {
        try? FileManager.default.removeItem(at: oldFile)
      }
    }
  }

  func entry(_ id: UUID) throws -> ShelfDeletedItem {
    guard let record = try read(id) else { throw ShelfError.staleItem }
    return record.entry
  }

  func discard(_ id: UUID) throws {
    try requireWriteAccess()
    guard let record = try read(id) else { return }
    // Restore has already committed the active manifest. An interrupted cleanup may
    // leave a hidden snapshot, which is safe to replace on the next removal.
    try FileManager.default.removeItem(at: metadata(id))
    if let payload = record.payload {
      let file = directory(id).appendingPathComponent(payload)
      if (try? LocalStateIO.regularFileSize(file)) != nil {
        try FileManager.default.removeItem(at: file)
      }
    }
    _ = directory(id).path.withCString { Darwin.rmdir($0) }
  }

  private func read(_ id: UUID) throws -> Record? {
    guard LocalStateIO.isPlainDirectoryOrMissing(root),
      LocalStateIO.isPlainDirectoryOrMissing(directory(id))
    else { throw CocoaError(.fileReadNoPermission) }
    guard let data = try LocalStateIO.readIfPresent(metadata(id), maxBytes: recordLimit) else { return nil }
    let record = try JSONDecoder().decode(Record.self, from: data)
    let item = record.entry.item
    guard item.id == id, !item.title.isEmpty, item.title.count <= 160,
      (item.filename == nil) != (item.text == nil),
      (item.filename == nil) == (record.payload == nil),
      item.text.map({ $0.utf8.count <= noteLimit }) ?? true,
      item.imageOrigin == nil || item.filename != nil, item.validImageStorage,
      item.sourceURL.map({ ShelfImageOrigin.webURL($0) != nil && item.filename != nil }) ?? true
    else { throw ShelfError.invalidMetadata }
    if let filename = item.filename {
      guard filename == URL(fileURLWithPath: filename).lastPathComponent,
        !filename.utf8.contains(0), filename.count > 37,
        UUID(uuidString: String(filename.prefix(36))) != nil,
        filename[filename.index(filename.startIndex, offsetBy: 36)] == "-"
      else { throw ShelfError.invalidMetadata }
    }
    if let payload = record.payload {
      guard payload.count == 41, payload.hasSuffix(".data"),
        UUID(uuidString: String(payload.prefix(36))) != nil
      else { throw ShelfError.invalidMetadata }
    }
    return record
  }

  private func directory(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
  private func metadata(_ id: UUID) -> URL { directory(id).appendingPathComponent("record.json") }
  private func requireWriteAccess() throws {
    guard writeAccess() else { throw CocoaError(.fileWriteNoPermission) }
  }
}
