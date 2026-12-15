import CryptoKit
import Foundation
import IslandCore

/// Original Eagle fields survive editor limits and the single-folder mapping. These
/// records travel with normal library backups and portable exports.
struct EagleImportReceipt: Codable {
  let eagleID: String
  let itemID: UUID
  let name: String
  let tags: [String]
  let annotation: String
  let sourceURL: URL?
  let folders: [[String]]
  let created: Date?
  let modified: Date?
  let imported: Date
  let originalMetadata: Data?
}

@MainActor struct EagleEditableMetadata {
  let tags: [String]
  let description: String?
  let adjusted: Bool

  init(asset: EagleImportAsset) {
    var seen = Set<String>()
    let tags = Array(asset.tags.compactMap(PinnedImageDescriptionStore.importedTag)
      .filter { seen.insert($0).inserted }.prefix(PinnedImageDescriptionStore.maximumTags))
    self.tags = tags
    let overflow = asset.tags.filter { !tags.contains($0) }
    var text = asset.description.replacingOccurrences(of: "\r\n", with: "\n")
      .unicodeScalars.filter { $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control }
      .map(String.init).joined().trimmingCharacters(in: .whitespacesAndNewlines)
    if !overflow.isEmpty {
      text += (text.isEmpty ? "" : "\n\n") + "Eagle 标签：" + overflow.joined(separator: "、")
    }
    let full = text
    while text.utf8.count > PinnedImageDescriptionStore.maximumDescriptionBytes { text.removeLast() }
    description = PinnedImageDescriptionStore.cleanDescription(text)
    adjusted = !overflow.isEmpty || full != text || asset.name.count > 150
  }
}

struct EagleAssetImportResult {
  let item: ShelfItem
  let wasDuplicate: Bool
}

struct EagleImportAssetFailure: LocalizedError {
  let savedItem: ShelfItem
  let wasNew: Bool
  let underlying: Error
  var errorDescription: String? {
    "素材文件已保存，整理信息未完成：\(underlying.localizedDescription)"
  }
}

@MainActor enum EagleLibraryImport {
  /// Resolve every selected destination before copying the first asset. Nested Eagle
  /// paths become flat names; the receipt retains every original membership.
  static func folderNames(for assets: [EagleImportAsset], plan: EagleImportPlan,
    existing: [InspirationFolder]) throws -> [String: String] {
    let wanted = Set(assets.compactMap { $0.folderIDs.first })
    var names = Set(existing.map { key($0.name) })
    var resolved: [String: String] = [:]
    for folder in plan.folders where wanted.contains(folder.id) {
      let path = folder.path.map { $0.split(whereSeparator: \.isNewline).joined(separator: " ") }
        .joined(separator: " / ").trimmingCharacters(in: .whitespacesAndNewlines)
      let base = path.isEmpty ? "Eagle 文件夹" : path
      let short = String(base.prefix(48))
      // Reuse a current folder only for an exact complete path. A shortened name must
      // not accidentally merge different long Eagle paths.
      var name = short
      if base.count > 48 || resolved.values.contains(where: { key($0) == key(name) }) {
        let hash = SHA256.hash(data: Data(folder.id.utf8)).prefix(4)
          .map { String(format: "%02x", $0) }.joined()
        let ending = "… " + hash
        name = String(base.prefix(48 - ending.count)) + ending
      }
      names.insert(key(name))
      resolved[folder.id] = name
    }
    guard names.count <= 64 else { throw InspirationFolderError.limit }
    return resolved
  }

  static func createFolders(names: [String: String], plan: EagleImportPlan,
    folders: InspirationFolders) throws -> [String: InspirationFolder] {
    var result: [String: InspirationFolder] = [:]
    for source in plan.folders {
      guard let name = names[source.id] else { continue }
      if let existing = folders.folders.first(where: { key($0.name) == key(name) }) {
        result[source.id] = existing
      } else {
        result[source.id] = try folders.save(name: name,
          description: String(source.description.prefix(200)))
      }
    }
    return result
  }

  static func importAsset(_ asset: EagleImportAsset, plan: EagleImportPlan,
    into model: WorkbenchModel, prompts: ImagePromptCoordinator,
    folders: InspirationFolders, destinations: [String: InspirationFolder],
    previous: [UUID] = []) throws -> EagleAssetImportResult {
    guard model.mayWrite, let store = model.store else { throw CocoaError(.fileWriteNoPermission) }
    let ext = asset.fileURL.pathExtension
    let base = String(asset.name.prefix(150))
    let title = base.lowercased().hasSuffix("." + ext.lowercased()) ? base : base + "." + ext
    let result: EagleAssetImportResult
    if let match = previous.compactMap({ id in model.items.first { $0.id == id } }).first(where: { item in
      guard let file = model.url(for: item), file.pathExtension.lowercased() == ext.lowercased(),
        (try? LocalStateIO.regularFileSize(file)) == Int(asset.byteCount) else { return false }
      return FileManager.default.contentsEqual(atPath: file.path, andPath: asset.fileURL.path)
    }) {
      result = EagleAssetImportResult(item: match, wasDuplicate: true)
    } else {
      let saved = try store.importCopy(from: asset.fileURL, title: title,
        imageOrigin: asset.kind == .image ? .file : nil, sourceURL: asset.sourceURL,
        preservingMetadata: true, created: asset.created)
      result = EagleAssetImportResult(item: saved.item, wasDuplicate: saved.wasDuplicate)
    }
    model.items = store.items
    model.deletedItems = store.deletedItems
    do {
    let sourceFolders = asset.folderIDs.compactMap { id in plan.folders.first { $0.id == id }?.path }
    let receipt = EagleImportReceipt(eagleID: asset.id, itemID: result.item.id, name: asset.name,
      tags: asset.tags, annotation: asset.description, sourceURL: asset.sourceURL,
      folders: sourceFolders, created: asset.created, modified: asset.modified, imported: Date(),
      originalMetadata: asset.originalMetadata)
    let directory = model.root.appendingPathComponent("EagleImports", isDirectory: true)
      .appendingPathComponent(result.item.id.uuidString, isDirectory: true)
    try LocalStateIO.ensureDirectory(directory, create: true)
    let key = SHA256.hash(data: Data(asset.id.utf8)).map { String(format: "%02x", $0) }.joined()
    try LocalStateIO.writeAtomic(JSONEncoder().encode(receipt),
      to: directory.appendingPathComponent(key + ".json"), maxBytes: 32_000_000)
    let metadata = EagleEditableMetadata(asset: asset)
    try prompts.importMetadata(tags: metadata.tags, description: metadata.description, for: result.item.id)
    if folders.folderID(for: result.item.id) == nil,
      let id = asset.folderIDs.first, let destination = destinations[id] {
      try folders.move([result.item.id], into: destination)
    }
    return result
    } catch {
      throw EagleImportAssetFailure(savedItem: result.item, wasNew: !result.wasDuplicate, underlying: error)
    }
  }

  static func previousImports(in model: WorkbenchModel) throws -> [String: [UUID]] {
    let directory = model.root.appendingPathComponent("EagleImports", isDirectory: true)
    guard try LocalStateIO.itemExists(directory) else { return [:] }
    try LocalStateIO.ensureDirectory(directory, create: false)
    let current = Set(model.items.map(\.id))
    var result: [String: [UUID]] = [:]
    for child in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
      guard let id = UUID(uuidString: child.lastPathComponent), current.contains(id) else { continue }
      try LocalStateIO.ensureDirectory(child, create: false)
      for file in try FileManager.default.contentsOfDirectory(at: child, includingPropertiesForKeys: nil)
      where file.pathExtension == "json" {
        guard let data = try LocalStateIO.readIfPresent(file, maxBytes: 32_000_000),
          let record = try? JSONDecoder().decode(EagleImportReceipt.self, from: data), record.itemID == id
        else { throw CocoaError(.fileReadCorruptFile) }
        result[record.eagleID, default: []].append(id)
      }
    }
    return result
  }

  private static func key(_ name: String) -> String {
    name.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
  }
}
