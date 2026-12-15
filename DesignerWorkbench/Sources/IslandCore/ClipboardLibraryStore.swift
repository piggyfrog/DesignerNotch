import CryptoKit
import Darwin
import Foundation

public struct ClipboardPinIntent: Codable, Identifiable, Equatable, Sendable {
  public enum Phase: String, Codable, Sendable { case pending, committing }
  public let id: UUID
  public let clipboardID: UUID
  public var deadline: Date
  public var phase: Phase

  public func secondsRemaining(at date: Date) -> Int {
    let seconds = deadline.timeIntervalSince(date)
    return seconds.isFinite ? Int(min(6, max(0, ceil(seconds)))) : 0
  }
}

/// Separate owned copies and a durable promotion journal. No access to the system pasteboard.
public final class ClipboardLibraryStore {
  public let shelf: ShelfStore
  public private(set) var intents: [ClipboardPinIntent]
  private let journal: URL
  private let mayWrite: () -> Bool
  private var journalBytes: Data?
  public init(root: URL, create: Bool = true, mayWrite: @escaping () -> Bool = { true }) throws {
    let itemsRoot = root.appendingPathComponent("Items")
    let validator = {
      mayWrite() && LocalStateIO.isPlainDirectoryOrMissing(root)
        && LocalStateIO.isPlainDirectoryOrMissing(itemsRoot)
    }
    self.mayWrite = validator
    guard LocalStateIO.isPlainDirectoryOrMissing(root),
      LocalStateIO.isPlainDirectoryOrMissing(itemsRoot)
    else { throw ShelfError.invalidMetadata }
    try LocalStateIO.ensureDirectory(root, create: create && mayWrite())
    shelf = try ShelfStore(
      root: root.appendingPathComponent("Items"),
      createIfMissing: create && validator(), writeAccess: validator)
    journal = root.appendingPathComponent("pin-intents.json")
    journalBytes = try LocalStateIO.readIfPresent(journal, maxBytes: 32_000)
    intents =
      try journalBytes.map { try JSONDecoder().decode([ClipboardPinIntent].self, from: $0) } ?? []
    guard intents.count <= PinnedImageStore.maximumCount, Set(intents.map(\.id)).count == intents.count,
      Set(intents.map(\.clipboardID)).count == intents.count,
      intents.allSatisfy({ $0.deadline.timeIntervalSince1970.isFinite })
    else { throw ShelfError.invalidMetadata }
  }
  private func save(_ updated: [ClipboardPinIntent]) throws {
    guard mayWrite(), try LocalStateIO.readIfPresent(journal, maxBytes: 32_000) == journalBytes
    else {
      throw CocoaError(.fileWriteNoPermission)
    }
    let bytes = try JSONEncoder().encode(updated)
    try LocalStateIO.writeAtomic(bytes, to: journal, maxBytes: 32_000)
    journalBytes = bytes
    intents = updated
  }
  public func addText(_ text: String) throws -> ShelfItem {
    guard mayWrite() else { throw CocoaError(.fileWriteNoPermission) }
    if let existing = shelf.items.first(where: { $0.text == text }) { return existing }
    try shelf.add(text: text, preservingWhitespace: true)
    guard let saved = shelf.items.first(where: { $0.text == text }) else {
      throw ShelfError.invalidFile
    }
    return saved
  }
  public func addImage(_ png: Data) throws -> ShelfItem {
    guard mayWrite(), !png.isEmpty, png.count <= 100_000_000 else { throw ShelfError.fileTooLarge }
    let hash = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
    let hex = String(hash.prefix(32))
    let characters = Array(hex)
    let uuidText = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32]
      .map { String(characters[$0]) }.joined(separator: "-")
    guard let key = UUID(uuidString: uuidText) else { throw ShelfError.invalidMetadata }
    if let existing = shelf.items.first(where: { $0.recoveryID == key }) {
      guard let url = shelf.fileURL(for: existing),
        try LocalStateIO.readIfPresent(url, maxBytes: 100_000_000) == png
      else { throw ShelfError.invalidMetadata }
      return existing
    }
    let stage = FileManager.default.temporaryDirectory.appendingPathComponent(
      "designer-clipboard-" + UUID().uuidString + ".png")
    let descriptor = Darwin.open(
      stage.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
      S_IRUSR | S_IWUSR)
    guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission) }
    defer {
      Darwin.close(descriptor)
      try? FileManager.default.removeItem(at: stage)
    }
    try FileHandle(fileDescriptor: descriptor, closeOnDealloc: false).write(contentsOf: png)
    try shelf.importCopy(from: stage, title: "剪贴板图片.png", recoveryID: key)
    guard let saved = shelf.items.first(where: { $0.recoveryID == key }) else {
      throw ShelfError.invalidMetadata
    }
    return saved
  }
  public func fileURL(for item: ShelfItem) -> URL? {
    guard LocalStateIO.isPlainDirectoryOrMissing(shelf.root.deletingLastPathComponent()),
      LocalStateIO.isPlainDirectoryOrMissing(shelf.root)
    else { return nil }
    return shelf.fileURL(for: item)
  }
  public func beginPin(_ item: ShelfItem, now: Date) throws -> ClipboardPinIntent {
    guard mayWrite(), shelf.items.contains(item), item.filename != nil,
      shelf.fileURL(for: item) != nil
    else {
      throw ShelfError.staleItem
    }
    if let existing = intents.first(where: { $0.clipboardID == item.id }) { return existing }
    guard intents.count < PinnedImageStore.maximumCount else { throw PinnedImageError.limit }
    let value = ClipboardPinIntent(
      id: UUID(), clipboardID: item.id,
      deadline: now.addingTimeInterval(6), phase: .pending)
    try save(intents + [value])
    return value
  }
  public func cancel(_ id: UUID, includingCommitting: Bool = false) throws {
    guard let intent = intents.first(where: { $0.id == id }) else { return }
    guard intent.phase == .pending || includingCommitting else { throw ShelfError.staleItem }
    try save(intents.filter { $0.id != id })
  }
  /// Restart gives pending images a fresh visible six seconds. Interrupted commits remain retryable.
  public func rearmPending(now: Date, excluding failed: Set<UUID> = []) throws {
    guard intents.contains(where: { $0.phase == .pending && !failed.contains($0.id) }) else { return }
    try save(
      intents.map { original in
        var value = original
        if value.phase == .pending && !failed.contains(value.id) { value.deadline = now.addingTimeInterval(6) }
        return value
      })
  }
  public func beginCommit(_ id: UUID, now: Date) throws -> ClipboardPinIntent {
    guard let index = intents.firstIndex(where: { $0.id == id }),
      intents[index].phase == .committing || intents[index].deadline <= now
    else { throw ShelfError.staleItem }
    var values = intents
    values[index].phase = .committing
    try save(values)
    return values[index]
  }
  public func finishCommit(_ id: UUID) throws { try cancel(id, includingCommitting: true) }
  public func cancelAll() throws { try save([]) }
  public func remove(_ item: ShelfItem) throws {
    if let intent = intents.first(where: { $0.clipboardID == item.id }) {
      try cancel(intent.id)
    }
    try shelf.remove(item)
  }
}
