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

struct EagleEditableMetadata: Sendable {
  let tags: [String]
  let description: String?
  let adjusted: Bool

  init(asset: EagleImportAsset) {
    var seen = Set<String>()
    let tags = Array(asset.tags.compactMap(PinnedImageDescriptionStore.importedTag)
      .filter { seen.insert($0).inserted }.prefix(PinnedImageDescriptionStore.maximumTags))
    self.tags = tags
    let overflow = asset.tags.filter { !tags.contains($0) }
    let scalars = asset.description.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars
      .filter { $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control }
    var text = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
    if !overflow.isEmpty {
      text += (text.isEmpty ? "" : "\n\n") + "Eagle 标签：" + overflow.joined(separator: "、")
    }
    let limit = PinnedImageDescriptionStore.maximumDescriptionBytes
    let truncated = text.utf8.count > limit
    if truncated {
      var remaining = limit
      text = String(text.prefix { character in
        remaining -= character.utf8.count
        return remaining >= 0
      })
    }
    description = PinnedImageDescriptionStore.cleanDescription(text)
    adjusted = !overflow.isEmpty || truncated || asset.name.count > 150
  }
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
  nonisolated static func folderNames(for assets: [EagleImportAsset], plan: EagleImportPlan,
    existing: [InspirationFolder]) throws -> [String: String] {
    let wanted = Set(assets.compactMap { $0.folderIDs.first })
    guard !wanted.isEmpty else { return [:] }
    var names = Set(existing.map { key($0.name) })
    var packageNames = Set<String>()
    var resolved: [String: String] = [:]
    // Resolve collisions in package order even if the user first picked only
    // one folder or resumed with just the second of two same-named folders.
    for folder in plan.folders {
      try Task.checkCancellation()
      let path = folder.path.map { $0.split(whereSeparator: \.isNewline).joined(separator: " ") }
        .joined(separator: " / ").trimmingCharacters(in: .whitespacesAndNewlines)
      let base = path.isEmpty ? "Eagle 文件夹" : path
      let short = String(base.prefix(48))
      // Reuse a current folder only for an exact complete path. A shortened name must
      // not accidentally merge different long Eagle paths.
      var name = short
      if base.count > 48 || packageNames.contains(key(short)) {
        let hash = SHA256.hash(data: Data(folder.id.utf8)).prefix(4)
          .map { String(format: "%02x", $0) }.joined()
        var attempt = 0
        repeat {
          let ending = "… " + hash + (attempt == 0 ? "" : "-\(attempt)")
          name = String(base.prefix(48 - ending.count)) + ending
          attempt += 1
        } while packageNames.contains(key(name))
      }
      packageNames.insert(key(name))
      guard wanted.contains(folder.id) else { continue }
      names.insert(key(name))
      resolved[folder.id] = name
      if resolved.count == wanted.count { break }
    }
    guard names.count <= 64 else { throw InspirationFolderError.limit }
    return resolved
  }

  static func transfer(_ asset: EagleImportAsset, into store: ShelfStore,
    previous: [UUID]) async throws -> ShelfImportResult {
    let ext = asset.fileURL.pathExtension
    let base = String(asset.name.prefix(150))
    let title = base.lowercased().hasSuffix("." + ext.lowercased()) ? base : base + "." + ext
    return try await store.importPackageFile(from: asset.fileURL, isImage: asset.kind == .image,
      title: title, sourceURL: asset.sourceURL, created: asset.created, previous: previous)
  }

  /// Finish a committed transfer without a suspension point, even if the user
  /// requests a stop. A failed receipt can be retried against the saved file.
  static func record(_ result: ShelfImportResult, for asset: EagleImportAsset, plan: EagleImportPlan,
    into model: WorkbenchModel, prompts: ImagePromptCoordinator,
    folders: InspirationFolders, folderNames: [String: String]) throws {
    do {
      guard let store = model.store else { throw CocoaError(.fileWriteNoPermission) }
      if model.items != store.items { model.items = store.items }
      if model.deletedItems != store.deletionListing { model.deletedItems = store.deletionListing }
      guard model.mayWrite else { throw CocoaError(.fileWriteNoPermission) }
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
      if let id = asset.folderIDs.first, let name = folderNames[id],
        let folder = plan.folders.first(where: { $0.id == id }) {
        try folders.fileImportedItem(result.item.id, inFolderNamed: name,
          description: String(folder.description.prefix(200)))
      }
    } catch {
      throw EagleImportAssetFailure(savedItem: result.item, wasNew: !result.wasDuplicate, underlying: error)
    }
  }

  static func previousImports(in model: WorkbenchModel) throws -> [String: [UUID]] {
    try previousImports(root: model.root, items: model.items)
  }

  nonisolated static func previousImports(root: URL, items: [ShelfItem]) throws -> [String: [UUID]] {
    try Task.checkCancellation()
    let directory = root.appendingPathComponent("EagleImports", isDirectory: true)
    guard try LocalStateIO.itemExists(directory) else { return [:] }
    try LocalStateIO.ensureDirectory(directory, create: false)
    let current = Set(items.map(\.id))
    var result: [String: [UUID]] = [:]
    for child in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
      try Task.checkCancellation()
      guard let id = UUID(uuidString: child.lastPathComponent), current.contains(id) else { continue }
      try LocalStateIO.ensureDirectory(child, create: false)
      for file in try FileManager.default.contentsOfDirectory(at: child, includingPropertiesForKeys: nil)
      where file.pathExtension == "json" {
        try Task.checkCancellation()
        guard let data = try LocalStateIO.readIfPresent(file, maxBytes: 32_000_000),
          let record = try? JSONDecoder().decode(EagleImportReceipt.self, from: data), record.itemID == id
        else { throw CocoaError(.fileReadCorruptFile) }
        result[record.eagleID, default: []].append(id)
      }
    }
    return result
  }

  nonisolated private static func key(_ name: String) -> String {
    name.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
  }
}
