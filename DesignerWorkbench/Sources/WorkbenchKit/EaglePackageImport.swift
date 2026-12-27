import CoreFoundation
import Foundation
import IslandCore
import UniformTypeIdentifiers

// Eagle names may already include an extension. Keep copied reports on
// one line per asset and never substitute the temporary extraction path.
private func reportName(_ name: String, suffix: String) -> String {
  let text = name.components(separatedBy: CharacterSet.controlCharacters.union(.newlines))
    .joined(separator: " ").trimmingCharacters(in: .whitespaces)
  let title = text.isEmpty ? "未命名素材" : text
  guard !suffix.isEmpty, suffix.utf8.count <= 16,
    suffix.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) }),
    !title.lowercased().hasSuffix("." + suffix)
  else { return title }
  return title + "." + suffix
}

struct EagleImportAsset: Sendable {
  enum Kind: Sendable { case image, video }

  let id: String
  let fileURL: URL
  let name: String
  let kind: Kind
  let tags: [String]
  let description: String
  let sourceURL: URL?
  let folderIDs: [String]
  let created: Date?
  let modified: Date?
  let byteCount: Int64
  /// Retain unknown Eagle fields, including dimensions, colors, and non-web URLs.
  var originalMetadata: Data? = nil
  var displayName: String { reportName(name, suffix: fileURL.pathExtension.lowercased()) }

  var previewDetail: String {
    let format = fileURL.pathExtension.uppercased()
    var parts = [format.isEmpty ? (kind == .video ? "视频" : "图片") : format]
    for value in tags.prefix(12) {
      let short = value.prefix(41).split(whereSeparator: \.isWhitespace).joined(separator: " ")
      guard !short.isEmpty else { continue }
      parts.append(short.count > 40 ? String(short.prefix(40)) + "…" : short)
    }
    if tags.count > 12 { parts.append("另有 \(tags.count - 12) 个标签") }
    return parts.joined(separator: " · ")
  }
}

struct EagleImportFolder: Sendable {
  let id: String
  let name: String
  /// Eagle has nested folders; retain the complete path for the receiving library to map.
  let path: [String]
  let description: String
}

struct EagleImportSkippedItem: Sendable {
  enum Reason: Sendable {
    case unsupported, missing, deleted, tooLarge

    var explanation: String {
      switch self {
      case .unsupported: "暂不支持此格式"
      case .missing: "文件包中缺少原文件，或原文件为空"
      case .deleted: "已在 Eagle 中删除"
      case .tooLarge: "单个文件超过 2 GB"
      }
    }
  }
  let id: String
  let name: String
  let reason: Reason
  var suffix: String = ""

  var displayName: String { reportName(name, suffix: suffix) }
}

struct EagleImportPlan: Sendable {
  /// URLs in this plan remain valid only while the caller retains the extracted package.
  let root: URL
  let assets: [EagleImportAsset]
  let folders: [EagleImportFolder]
  let skipped: [EagleImportSkippedItem]

  let imageCount: Int
  var videoCount: Int { assets.count - imageCount }
  let unsupportedCount: Int
  let missingCount: Int
  let deletedCount: Int
  let tooLargeCount: Int
  let totalBytes: Int64

  var mediaSummary: String {
    var parts: [String] = []
    if imageCount > 0 { parts.append("\(imageCount) 张图片") }
    if videoCount > 0 { parts.append("\(videoCount) 个视频") }
    return parts.joined(separator: " · ")
  }

  var skippedSummary: String {
    [(unsupportedCount, "格式不支持"), (missingCount, "缺少原文件"),
      (deletedCount, "已删除"), (tooLargeCount, "超过 2 GB")]
      .compactMap { count, reason in count > 0 ? "\(reason) \(count) 项" : nil }
      .joined(separator: " · ")
  }

  var skippedList: String {
    skipped.map { "\($0.displayName) · \($0.reason.explanation)" }.joined(separator: "\n")
  }

  init(root: URL, assets: [EagleImportAsset], folders: [EagleImportFolder], skipped: [EagleImportSkippedItem]) {
    self.root = root
    self.assets = assets
    self.folders = folders
    self.skipped = skipped
    // The plan is immutable. Compute the header once during package inspection.
    imageCount = assets.lazy.filter { $0.kind == .image }.count
    totalBytes = assets.reduce(0) { $0 + $1.byteCount }
    unsupportedCount = skipped.lazy.filter { $0.reason == .unsupported }.count
    missingCount = skipped.lazy.filter { $0.reason == .missing }.count
    deletedCount = skipped.lazy.filter { $0.reason == .deleted }.count
    tooLargeCount = skipped.lazy.filter { $0.reason == .tooLarge }.count
  }

  func selectedBytes(for ids: Set<String>) -> Int64 {
    guard !ids.isEmpty else { return 0 }
    return assets.reduce(into: 0) { bytes, asset in
      if ids.contains(asset.id) { bytes += asset.byteCount }
    }
  }
}

/// A search only changes the preview. Keep the original plan and the
/// explicit selection separate so a search cannot select files on its own.
struct EaglePreviewMatches: Sendable {
  let query: String
  let rows: [EagleImportAsset]
  let ids: Set<String>
  private let folders: [String: String]

  init(plan: EagleImportPlan, query: String) throws {
    self.query = query
    let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
    var folders: [String: String] = [:]
    for folder in plan.folders {
      try Task.checkCancellation()
      folders[folder.id] = folder.path.joined(separator: " / ")
    }
    var matches: [EagleImportAsset] = []
    for asset in plan.assets {
      try Task.checkCancellation()
      if words.allSatisfy({ term in
        asset.name.localizedStandardContains(term)
          || asset.fileURL.pathExtension.localizedStandardContains(term)
          || asset.tags.contains(where: { $0.localizedStandardContains(term) })
          || asset.folderIDs.contains(where: { folders[$0]?.localizedStandardContains(term) == true })
          || asset.description.localizedStandardContains(term)
      }) { matches.append(asset) }
    }
    self.folders = folders
    rows = matches
    ids = Set(matches.map(\.id))
  }

  /// Show the matching note, folder or overflow tag in the existing detail
  /// line when neither the name nor the visible tags explain a result.
  func context(for asset: EagleImportAsset) -> String? {
    let detail = asset.previewDetail
    for word in query.split(whereSeparator: \.isWhitespace) {
      let term = String(word)
      if asset.name.localizedStandardContains(term) || detail.localizedStandardContains(term) { continue }
      func excerpt(_ text: String) -> String? {
        guard let range = text.localizedStandardRange(of: term) else { return nil }
        let start = text.index(range.lowerBound, offsetBy: -10, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(start, offsetBy: 42, limitedBy: text.endIndex) ?? text.endIndex
        let part = text[start..<end].split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (start == text.startIndex ? "" : "…") + part + (end == text.endIndex ? "" : "…")
      }
      for tag in asset.tags {
        if let match = excerpt(tag) { return "标签 · \(match)" }
      }
      for id in asset.folderIDs {
        if let match = folders[id].flatMap(excerpt) { return "文件夹 · \(match)" }
      }
      if let match = excerpt(asset.description) { return "备注 · \(match)" }
    }
    return nil
  }

  func hiddenCount(in selection: Set<String>) -> Int {
    selection.reduce(into: 0) { if !ids.contains($1) { $0 += 1 } }
  }
}

struct EagleImportSelection: Sendable {
  private(set) var ids = Set<String>()
  private(set) var bytes: Int64 = 0

  init() {}

  init(_ plan: EagleImportPlan, including include: (EagleImportAsset) -> Bool) {
    ids.reserveCapacity(plan.assets.count)
    for asset in plan.assets where include(asset) { set(asset, selected: true) }
  }

  mutating func set(_ asset: EagleImportAsset, selected: Bool) {
    if selected {
      if ids.insert(asset.id).inserted { bytes += asset.byteCount }
    } else if ids.remove(asset.id) != nil {
      bytes -= asset.byteCount
    }
  }
}

enum EaglePackageImportError: LocalizedError {
  case invalidPackage, unsafePath, tooManyItems, ambiguousAsset(String)

  var errorDescription: String? {
    switch self {
    case .invalidPackage: "无法读取 Eagle 文件包，请选择完整的 .eaglepack 文件。"
    case .unsafePath: "Eagle 文件包包含无法安全读取的路径。"
    case .tooManyItems: "Eagle 文件包内容过多，请分批导入。"
    case .ambiguousAsset(let name): "Eagle 素材“\(name)”包含多个原文件，无法确定要导入的内容。"
    }
  }
}

/// Reads an already extracted Eagle package without modifying it or the active library.
/// Eagle packs use pack.json + ID.info/{metadata.json,original}; an archived .library
/// uses metadata.json + images/ID.info. Both layouts may have an enclosing directory.
enum EaglePackageImport {
  private static let metadataLimit = 32_000_000
  private static let itemLimit = 10_000
  private static let fileLimit = 100_000

  static func inspect(extractedAt extractedRoot: URL) throws -> EagleImportPlan {
    let extractedRoot = extractedRoot.standardizedFileURL
    try validateTree(extractedRoot)
    let root = try packageRoot(in: extractedRoot)
    let packURL = root.appendingPathComponent("pack.json")
    let pack = try dictionary(at: packURL, optional: true)
    let library = try dictionary(at: root.appendingPathComponent("metadata.json"), optional: true)
    let imageRoot = pack == nil ? root.appendingPathComponent("images", isDirectory: true) : root

    var metadata: [[String: Any]]
    if let pack {
      guard let images = pack["images"] as? [[String: Any]] else {
        throw EaglePackageImportError.invalidPackage
      }
      guard images.count <= itemLimit else { throw EaglePackageImportError.tooManyItems }
      metadata = images
    } else {
      guard library != nil, FileManager.default.fileExists(atPath: imageRoot.path) else {
        throw EaglePackageImportError.invalidPackage
      }
      let itemDirectories = try children(of: imageRoot).filter { $0.pathExtension == "info" }
      guard itemDirectories.count <= itemLimit else { throw EaglePackageImportError.tooManyItems }
      metadata = try itemDirectories.map { directory in
        guard var entry = try dictionary(at: directory.appendingPathComponent("metadata.json"), optional: false) else {
          throw EaglePackageImportError.invalidPackage
        }
        let directoryID = directory.deletingPathExtension().lastPathComponent
        guard entry["id"] == nil || entry["id"] as? String == directoryID else {
          throw EaglePackageImportError.invalidPackage
        }
        entry["id"] = directoryID
        return entry
      }
    }

    var assets: [EagleImportAsset] = []
    var skipped: [EagleImportSkippedItem] = []
    var ids = Set<String>()
    var assignedFolderIDs: [String] = []
    var seenFolderIDs = Set<String>()
    for var entry in metadata {
      try Task.checkCancellation()
      guard let id = entry["id"] as? String, safeComponent(id), ids.insert(id).inserted else {
        throw EaglePackageImportError.invalidPackage
      }
      let directory = imageRoot.appendingPathComponent(id + ".info", isDirectory: true)
      if let itemMetadata = try dictionary(at: directory.appendingPathComponent("metadata.json"), optional: true) {
        guard itemMetadata["id"] == nil || itemMetadata["id"] as? String == id else {
          throw EaglePackageImportError.invalidPackage
        }
        entry.merge(itemMetadata) { _, itemValue in itemValue }
      }
      let name = cleanText(entry["name"] as? String) ?? id
      let folders = try stringArray(entry["folders"])
      for folder in folders where seenFolderIDs.insert(folder).inserted { assignedFolderIDs.append(folder) }
      let suffix = (entry["ext"] as? String ?? "").lowercased()
      if entry["isDeleted"] as? Bool == true {
        skipped.append(.init(id: id, name: name, reason: .deleted, suffix: suffix))
        continue
      }
      let kind: EagleImportAsset.Kind
      if ThumbnailLoader.supportedExtensions.contains(suffix) {
        kind = .image
      } else if ["mp4", "mov", "m4v"].contains(suffix)
        || (!suffix.isEmpty && UTType(filenameExtension: suffix)?.conforms(to: .movie) == true) {
        kind = .video
      } else {
        skipped.append(.init(id: id, name: name, reason: .unsupported, suffix: suffix))
        continue
      }
      guard let file = try original(in: directory, name: name, id: id, suffix: suffix) else {
        skipped.append(.init(id: id, name: name, reason: .missing, suffix: suffix))
        continue
      }
      guard let bytes = try LocalStateIO.regularFileSize(file), bytes > 0 else {
        skipped.append(.init(id: id, name: name, reason: .missing, suffix: suffix))
        continue
      }
      guard bytes <= ShelfLimits.library.maxFileBytes else {
        skipped.append(.init(id: id, name: name, reason: .tooLarge, suffix: suffix))
        continue
      }
      let source = (entry["url"] as? String).flatMap(URL.init(string:)).flatMap(ShelfImageOrigin.webURL)
      assets.append(EagleImportAsset(id: id, fileURL: file, name: name, kind: kind,
        tags: try stringArray(entry["tags"]), description: entry["annotation"] as? String ?? "",
        sourceURL: source, folderIDs: folders, created: date(entry["btime"]),
        modified: date(entry["mtime"] ?? entry["lastModified"]), byteCount: Int64(bytes),
        originalMetadata: try JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys])))
    }

    // Native Eagle packs use a singular folder tree; complete libraries use folders.
    let folderMetadata: Any?
    if let rawFolder = pack?["folder"], !(rawFolder is NSNull) {
      guard let folder = rawFolder as? [String: Any] else { throw EaglePackageImportError.invalidPackage }
      folderMetadata = [folder]
    } else {
      folderMetadata = pack?["folders"] ?? library?["folders"]
    }
    var folders = try readFolders(folderMetadata)
    let known = Set(folders.map(\.id))
    for id in assignedFolderIDs where !known.contains(id) {
      let name = "Eagle 文件夹 \(id)"
      folders.append(.init(id: id, name: name, path: [name], description: ""))
    }
    return EagleImportPlan(root: root, assets: assets, folders: folders, skipped: skipped)
  }

  private static func readFolders(_ raw: Any?) throws -> [EagleImportFolder] {
    guard let raw, !(raw is NSNull) else { return [] }
    guard let top = raw as? [[String: Any]] else { throw EaglePackageImportError.invalidPackage }
    var pending = top.reversed().map { ($0, [String]()) }
    var result: [EagleImportFolder] = []
    var ids = Set<String>()
    while let (entry, parent) = pending.popLast() {
      try Task.checkCancellation()
      guard result.count < itemLimit, parent.count < 64,
        let id = entry["id"] as? String, safeComponent(id), ids.insert(id).inserted,
        let name = cleanText(entry["name"] as? String)
      else { throw EaglePackageImportError.invalidPackage }
      let path = parent + [name]
      result.append(.init(id: id, name: name, path: path,
        description: entry["description"] as? String ?? entry["annotation"] as? String ?? ""))
      if let rawChildren = entry["children"] {
        guard let children = rawChildren as? [[String: Any]] else { throw EaglePackageImportError.invalidPackage }
        pending.append(contentsOf: children.reversed().map { ($0, path) })
      }
    }
    return result
  }

  private static func original(in directory: URL, name: String, id: String, suffix: String) throws -> URL? {
    guard try LocalStateIO.itemExists(directory) else { return nil }
    guard LocalStateIO.isPlainDirectoryOrMissing(directory) else { throw EaglePackageImportError.unsafePath }
    let files = try children(of: directory).filter { $0.pathExtension.lowercased() == suffix }
    if safeComponent(name), let exact = files.first(where: { $0.lastPathComponent == "\(name).\(suffix)" }) {
      return exact
    }
    if let exact = files.first(where: { $0.lastPathComponent == "\(id).\(suffix)" }) { return exact }
    let originals = files.filter { !isThumbnail($0.deletingPathExtension().lastPathComponent) }
    guard originals.count <= 1 else { throw EaglePackageImportError.ambiguousAsset(name) }
    return originals.first
  }

  private static func isThumbnail(_ basename: String) -> Bool {
    let name = basename.lowercased()
    return name == "thumbnail" || name.hasSuffix("_thumbnail") || name.hasSuffix("_thumb")
  }

  private static func packageRoot(in extractedRoot: URL) throws -> URL {
    var current = extractedRoot
    // An exported ZIP can enclose the package, but never search through asset folders.
    for _ in 0..<4 {
      if try LocalStateIO.itemExists(current.appendingPathComponent("pack.json")) { return current }
      if try LocalStateIO.itemExists(current.appendingPathComponent("metadata.json")),
        try LocalStateIO.itemExists(current.appendingPathComponent("images")) { return current }
      let contents = try children(of: current).filter {
        !$0.lastPathComponent.hasPrefix(".") && $0.lastPathComponent != "__MACOSX"
      }
      guard contents.count == 1, LocalStateIO.isPlainDirectoryOrMissing(contents[0]) else {
        throw EaglePackageImportError.invalidPackage
      }
      current = contents[0]
    }
    throw EaglePackageImportError.invalidPackage
  }

  private static func dictionary(at url: URL, optional: Bool) throws -> [String: Any]? {
    guard let data = try LocalStateIO.readIfPresent(url, maxBytes: metadataLimit) else {
      if optional { return nil }
      throw EaglePackageImportError.invalidPackage
    }
    guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw EaglePackageImportError.invalidPackage
    }
    return result
  }

  private static func stringArray(_ raw: Any?) throws -> [String] {
    guard let raw, !(raw is NSNull) else { return [] }
    guard let values = raw as? [String], values.count <= itemLimit,
      values.allSatisfy({ $0.utf8.count <= 16_384 && !$0.contains("\0") })
    else { throw EaglePackageImportError.invalidPackage }
    var seen = Set<String>()
    return values.filter { seen.insert($0).inserted }
  }

  private static func cleanText(_ text: String?) -> String? {
    guard let text else { return nil }
    let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return cleaned.isEmpty ? nil : cleaned
  }

  private static func date(_ raw: Any?) -> Date? {
    guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
      value.doubleValue.isFinite else { return nil }
    return Date(timeIntervalSince1970: value.doubleValue / 1000)
  }

  private static func safeComponent(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= 1024 && value != "." && value != ".."
      && !value.contains("/") && !value.contains("\\") && !value.contains("\0")
  }

  private static func children(of root: URL) throws -> [URL] {
    try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  private static func validateTree(_ root: URL) throws {
    guard root.isFileURL, try LocalStateIO.itemExists(root), LocalStateIO.isPlainDirectoryOrMissing(root) else {
      throw EaglePackageImportError.unsafePath
    }
    var pending = [(root, 0)]
    var count = 0
    while let (directory, depth) = pending.popLast() {
      try Task.checkCancellation()
      guard depth <= 128 else { throw EaglePackageImportError.unsafePath }
      for child in try children(of: directory) {
        count += 1
        guard count <= fileLimit else { throw EaglePackageImportError.tooManyItems }
        if LocalStateIO.isPlainDirectoryOrMissing(child) {
          pending.append((child, depth + 1))
        } else {
          do { _ = try LocalStateIO.regularFileSize(child) }
          catch { throw EaglePackageImportError.unsafePath }
        }
      }
    }
  }
}
