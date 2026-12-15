import Combine
import Foundation
import IslandCore

struct InspirationFolder: Codable, Equatable, Identifiable {
  let id: UUID
  let name: String
  let description: String
}

enum InspirationFolderError: LocalizedError {
  case unavailable, invalidName, invalidDescription, duplicateName, limit, changed

  var errorDescription: String? {
    switch self {
    case .unavailable: "无法写入灵感库文件夹。"
    case .invalidName: "请输入 1–48 字的文件夹名称。"
    case .invalidDescription: "文件夹描述最多 200 字。"
    case .duplicateName: "已有同名文件夹。"
    case .limit: "最多创建 64 个文件夹。"
    case .changed: "素材或文件夹已变更。请重新走查。"
    }
  }
}

@MainActor final class InspirationFolders: ObservableObject {
  private struct State: Codable, Equatable {
    var folders: [InspirationFolder] = []
    var assignment: [UUID: UUID] = [:]
  }

  private static let limit = 2_000_000
  private let model: WorkbenchModel
  private let file: URL
  private var savedData: Data?
  @Published private var state = State()
  private(set) var readable = true

  var folders: [InspirationFolder] { state.folders }
  var assignments: [UUID: UUID] { state.assignment }
  var canEdit: Bool { readable && model.mayWrite && model.store != nil }

  private static func fileURL(root: URL) -> URL {
    root.appendingPathComponent("inspiration-folders.json")
  }

  static func chromeChoices(root: URL) throws -> [ChromeFolderChoice] {
    guard LocalStateIO.isPlainDirectoryOrMissing(root) else { throw InspirationFolderError.unavailable }
    guard let data = try LocalStateIO.readIfPresent(fileURL(root: root), maxBytes: limit) else { return [] }
    let state = try JSONDecoder().decode(State.self, from: data)
    guard state.folders.count <= 64 else { throw InspirationFolderError.limit }
    return state.folders.map { ChromeFolderChoice(id: $0.id, name: String($0.name.prefix(48))) }
  }

  init(model: WorkbenchModel) {
    self.model = model
    file = Self.fileURL(root: model.root)
    do {
      try LocalStateIO.ensureDirectory(model.root, create: false)
      guard let data = try LocalStateIO.readIfPresent(file, maxBytes: Self.limit) else { return }
      let stored = try JSONDecoder().decode(State.self, from: data)
      let folderIDs = Set(stored.folders.map(\.id))
      guard stored.folders.count <= 64, folderIDs.count == stored.folders.count,
        stored.assignment.count <= 2 * ShelfLimits.library.maxItems, stored.assignment.values.allSatisfy(folderIDs.contains),
        stored.folders.allSatisfy({
          Self.validName($0.name) && $0.description.count <= 200
        }),
        Set(stored.folders.map { Self.nameKey($0.name) }).count == stored.folders.count
      else { throw CocoaError(.fileReadCorruptFile) }
      savedData = data
      state = stored
    } catch {
      readable = false
    }
  }

  func folder(_ id: UUID) -> InspirationFolder? { folders.first { $0.id == id } }
  func folderID(for item: UUID) -> UUID? { state.assignment[item] }

  @discardableResult func save(
    name: String, description: String, replacing previous: InspirationFolder? = nil
  ) throws -> InspirationFolder {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let description = description.trimmingCharacters(in: .whitespacesAndNewlines)
    guard Self.validName(name) else { throw InspirationFolderError.invalidName }
    guard description.count <= 200 else { throw InspirationFolderError.invalidDescription }

    var updated = state
    let key = Self.nameKey(name)
    guard !folders.contains(where: { $0.id != previous?.id && Self.nameKey($0.name) == key })
    else { throw InspirationFolderError.duplicateName }
    let folder = InspirationFolder(id: previous?.id ?? UUID(), name: name, description: description)
    if let previous {
      guard let index = folders.firstIndex(of: previous) else { throw InspirationFolderError.changed }
      updated.folders[index] = folder
    } else {
      guard folders.count < 64 else { throw InspirationFolderError.limit }
      updated.folders.append(folder)
    }
    try persist(updated)
    return folder
  }

  func remove(_ folder: InspirationFolder) throws {
    guard self.folder(folder.id) == folder else { throw InspirationFolderError.changed }
    var updated = state
    updated.folders.removeAll { $0.id == folder.id }
    updated.assignment = updated.assignment.filter { $0.value != folder.id }
    try persist(updated)
  }

  func move(_ ids: Set<UUID>, into destination: InspirationFolder?) throws {
    if let destination, folder(destination.id) != destination { throw InspirationFolderError.changed }
    let images = model.items.filter { ids.contains($0.id) && ShelfGalleryCategory.kind(of: $0).supportsTags }
    guard images.count == ids.count else { throw InspirationFolderError.changed }
    var updated = state
    for id in ids { updated.assignment[id] = destination?.id }
    try persist(updated)
  }

  private func persist(_ proposed: State) throws {
    guard canEdit else { throw InspirationFolderError.unavailable }
    var updated = proposed
    let currentIDs = Set(model.items.map(\.id)).union(model.deletedItems.map(\.id))
    updated.assignment = updated.assignment.filter { currentIDs.contains($0.key) }
    guard updated != state else { return }
    try LocalStateIO.ensureDirectory(model.root, create: false)
    guard try LocalStateIO.readIfPresent(file, maxBytes: Self.limit) == savedData
    else { throw InspirationFolderError.changed }
    let data = try JSONEncoder().encode(updated)
    try LocalStateIO.writeAtomic(data, to: file, maxBytes: Self.limit)
    savedData = data
    state = updated
  }

  private static func validName(_ name: String) -> Bool {
    !name.isEmpty && name.count <= 48 && !name.contains(where: \.isNewline)
  }

  private static func nameKey(_ name: String) -> String {
    name.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
  }
}
