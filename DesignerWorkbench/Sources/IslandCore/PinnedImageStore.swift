import Foundation

public struct PinnedImage: Codable, Identifiable, Equatable, Sendable {
  public let id: UUID
  public let title: String
  public init(id: UUID, title: String) {
    self.id = id
    self.title = title
  }
}

public enum PinnedImageError: LocalizedError {
  case limit
  public var errorDescription: String? { "最多固定 \(PinnedImageStore.maximumCount) 张图片。" }
}

public final class PinnedImageStore {
  public static let maximumCount = 24
  public private(set) var items: [PinnedImage] = []
  private let file: URL
  private let writeAccess: () -> Bool
  public init(file: URL, writeAccess: @escaping () -> Bool = { true }) throws {
    self.file = file
    self.writeAccess = writeAccess
    try LocalStateIO.ensureDirectory(file.deletingLastPathComponent(), create: false)
    if let data = try LocalStateIO.readIfPresent(file, maxBytes: 32_000) {
      items = try JSONDecoder().decode([PinnedImage].self, from: data)
    }
    guard items.count <= Self.maximumCount, Set(items.map(\.id)).count == items.count,
      items.allSatisfy({ !$0.title.isEmpty && $0.title.utf8.count <= 1024 })
    else { throw CocoaError(.fileReadCorruptFile) }
  }
  private func save(_ updated: [PinnedImage]) throws {
    guard writeAccess() else { throw CocoaError(.fileWriteNoPermission) }
    try LocalStateIO.ensureDirectory(file.deletingLastPathComponent(), create: true)
    try LocalStateIO.writeAtomic(JSONEncoder().encode(updated), to: file, maxBytes: 32_000)
    items = updated
  }
  public func add(id: UUID, title: String) throws {
    guard !items.contains(where: { $0.id == id }) else { return }
    guard items.count < Self.maximumCount else { throw PinnedImageError.limit }
    var title = String(title.prefix(160))
    while title.utf8.count > 1024 { title.removeLast() }
    if title.isEmpty { title = "固定图片" }
    try save(items + [PinnedImage(id: id, title: title)])
  }
  public func clear() throws { try save([]) }
  public func remove(_ id: UUID) throws { try save(items.filter { $0.id != id }) }
  public func move(_ id: UUID, by offset: Int) throws {
    guard let index = items.firstIndex(where: { $0.id == id }) else { return }
    let (target, overflow) = index.addingReportingOverflow(offset)
    guard !overflow, items.indices.contains(target) else { return }
    var updated = items
    updated.swapAt(index, target)
    try save(updated)
  }
  public func move(_ id: UUID, to targetID: UUID) throws {
    guard id != targetID, let source = items.firstIndex(where: { $0.id == id }),
      let target = items.firstIndex(where: { $0.id == targetID })
    else { return }
    var updated = items
    let record = updated.remove(at: source)
    updated.insert(record, at: target)
    try save(updated)
  }
}
