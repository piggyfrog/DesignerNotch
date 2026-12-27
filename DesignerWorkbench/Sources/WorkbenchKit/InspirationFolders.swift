import Combine
import Foundation
import IslandCore
import UniformTypeIdentifiers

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
    case .changed: "素材或文件夹已变更，请重试。"
    }
  }
}

@MainActor final class InspirationFolders: ObservableObject {
  // A dynamic data type is also recognized by SwiftUI in the package's
  // unbundled previews, where there is no Info.plist type declaration.
  static let dragType = UTType(tag: "application/x-designer-notch-library-media",
    tagClass: .mimeType, conformingTo: .data)?.identifier ?? "io.github.piggyfrog.designernotch.library-media"

  struct Move: Identifiable, Equatable {
    let id = UUID()
    let itemID: UUID
    let title: String
    let source: InspirationFolder?
    let destination: InspirationFolder?

    var summary: String {
      if let destination { return "已移入「\(destination.name)」" }
      return "已移出「\(source?.name ?? "")」"
    }
  }

  private struct Drag {
    let itemID: UUID
    let sourceID: UUID?
    let ticket = Data(UUID().uuidString.utf8)
  }

  private struct State: Codable, Equatable {
    var folders: [InspirationFolder] = []
    var assignment: [UUID: UUID] = [:]
  }

  private static let limit = 2_000_000
  private let model: WorkbenchModel
  private let file: URL
  private var savedData: Data?
  @Published private var state = State()
  @Published private(set) var lastMove: Move?
  private var drag: Drag?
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
    var updated = state
    let folder = try prepareFolder(name: name, description: description, replacing: previous, in: &updated)
    try persist(updated)
    return folder
  }

  /// Create an import destination together with its first assignment. A
  /// stopped import or a duplicate already filed elsewhere leaves no empty folder.
  func fileImportedItem(_ id: UUID, inFolderNamed name: String, description: String) throws {
    guard folderID(for: id) == nil else { return }
    guard let item = model.store?.item(withID: id), ShelfGalleryCategory.kind(of: item).supportsTags
    else { throw InspirationFolderError.changed }
    var updated = state
    let key = Self.nameKey(name)
    let destination = try folders.first(where: { Self.nameKey($0.name) == key })
      ?? prepareFolder(name: name, description: description, replacing: nil, in: &updated)
    updated.assignment[id] = destination.id
    try persist(updated)
  }

  private func prepareFolder(name: String, description: String, replacing previous: InspirationFolder?,
    in updated: inout State) throws -> InspirationFolder {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let description = description.trimmingCharacters(in: .whitespacesAndNewlines)
    guard Self.validName(name) else { throw InspirationFolderError.invalidName }
    guard description.count <= 200 else { throw InspirationFolderError.invalidDescription }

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

  /// A single manual filing action is reversible. Automatic classification
  /// and bulk changes continue through move(_:into:) without a new receipt.
  func file(_ item: ShelfItem, into destination: InspirationFolder?) throws {
    let source = folderID(for: item.id).flatMap(folder)
    guard source?.id != destination?.id else { return }
    try move([item.id], into: destination)
    lastMove = Move(itemID: item.id, title: item.title, source: source, destination: destination)
  }

  func undo(_ receipt: Move) throws {
    guard receipt == lastMove, folderID(for: receipt.itemID) == receipt.destination?.id
    else { throw InspirationFolderError.changed }
    try move([receipt.itemID], into: receipt.source)
  }

  /// Keep the normal file-copy representation for Finder. The additional
  /// in-process representation never includes a shelf path or a material ID.
  func dragProvider(for item: ShelfItem, file: URL) -> NSItemProvider {
    let provider = ShelfDragProvider.make(item: item, file: file, pipeline: model.onlineImages)
    drag = nil
    model.libraryDragSource = nil
    guard canEdit, ShelfGalleryCategory.kind(of: item).supportsTags else { return provider }
    let next = Drag(itemID: item.id, sourceID: folderID(for: item.id))
    drag = next
    model.libraryDragSource = self
    provider.registerDataRepresentation(forTypeIdentifier: Self.dragType, visibility: .ownProcess) {
      [ticket = next.ticket] completion in
      completion(ticket, nil)
      return nil
    }
    return provider
  }

  func acceptsDrag(into target: InspirationFolder) -> Bool {
    guard model.libraryDragSource === self, let drag, drag.sourceID != target.id else { return false }
    return canEdit && folder(target.id) == target && folderID(for: drag.itemID) == drag.sourceID
  }

  private func consume(_ ticket: Data) -> Drag? {
    guard model.libraryDragSource === self, let transfer = drag, transfer.ticket == ticket else { return nil }
    model.libraryDragSource = nil
    drag = nil
    return transfer
  }

  private var pinnableDrag: ShelfItem? {
    guard model.libraryDragSource === self, let drag, folderID(for: drag.itemID) == drag.sourceID,
      let item = model.store?.item(withID: drag.itemID), ShelfGalleryCategory.kind(of: item) == .images,
      !model.downloadingOriginals.contains(item.id), model.pinActionUnavailableReason(for: item.id) == nil
    else { return nil }
    return item
  }

  var canPinDrag: Bool { pinnableDrag != nil }

  /// Resolve the existing item at release. Never request a file representation
  /// (which can export an online original or a transcoded duplicate) for a pin.
  func pinDrag(_ ticket: Data) -> Bool {
    guard let item = pinnableDrag, consume(ticket) != nil else { return false }
    if model.isPinned(item.id) {
      model.requestPinStrip(showing: item.id)
      return true
    }
    return model.pin(item) || model.downloadingOriginals.contains(item.id)
  }

  func pinDrag(_ provider: NSItemProvider) -> Bool {
    guard canPinDrag, let ticket = drag?.ticket else { return false }
    provider.loadDataRepresentation(forTypeIdentifier: Self.dragType) { [weak self] data, error in
      guard error == nil, data == ticket else { return }
      Task { @MainActor in _ = self?.pinDrag(ticket) }
    }
    return true
  }

  func accept(_ providers: [NSItemProvider], into target: InspirationFolder) -> Bool {
    guard providers.count == 1, let provider = providers.first,
      provider.hasItemConformingToTypeIdentifier(Self.dragType),
      acceptsDrag(into: target), let transfer = drag
    else { return false }
    provider.loadDataRepresentation(forTypeIdentifier: Self.dragType) { [weak self] data, error in
      guard error == nil, data == transfer.ticket else { return }
      Task { @MainActor in
        guard let self, self.consume(transfer.ticket) != nil else { return }
        guard self.folderID(for: transfer.itemID) == transfer.sourceID,
          let item = self.model.store?.item(withID: transfer.itemID),
          self.model.displayURL(for: item) != nil
        else { self.model.error = "素材已变更，无法移入文件夹。"; return }
        do { try self.file(item, into: target) }
        catch { self.model.error = error.localizedDescription }
      }
    }
    return true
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
    if let lastMove,
      updated.assignment[lastMove.itemID] != lastMove.destination?.id
        || lastMove.source.map({ !updated.folders.contains($0) }) == true
        || lastMove.destination.map({ !updated.folders.contains($0) }) == true
    {
      self.lastMove = nil
    }
  }

  private static func validName(_ name: String) -> Bool {
    !name.isEmpty && name.count <= 48 && !name.contains(where: \.isNewline)
  }

  private static func nameKey(_ name: String) -> String {
    name.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
  }
}
