import Foundation

enum PackageProgress: Equatable, Sendable {
  case checking
  case writing(bytes: Int64, total: Int64)
  case downloading(index: Int, total: Int, title: String)
  case verifying

  var title: String {
    switch self {
    case .checking: "正在检查资料库"
    case .writing: "正在打包本地文件"
    case .downloading(let index, let total, let title): "正在取回在线原图  \(index)/\(total) · \(title)"
    case .verifying: "正在核对文件清单"
    }
  }
}

struct PackageOriginalFailure: LocalizedError {
  let id: UUID
  let title: String
  let reason: OnlineImageFailure

  var errorDescription: String? {
    let reasonText = reason == .changed ? "在线原图已变化" : "无法取回在线原图"
    return "「\(title)」\(reasonText)，未导出文件包。再次导出时可取消勾选「包含在线原图」。"
  }
}

/// Portable ZIP form of the existing verified directory backup. It intentionally excludes
/// model downloads and does not merge or overwrite an existing library.
enum LibraryPackage {
  static let pathExtension = "designerpack"

  static func create(from root: URL, at destination: URL) throws -> LibrarySummary {
    try LibraryArchive.packageSnapshot(from: root, at: destination)
  }

  /// Inspection includes the receipt and SHA-256 checks performed by a normal restore.
  static func inspect(_ package: URL) throws -> LibrarySummary {
    let workspace = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: workspace) }
    let backup = try unpack(package, in: workspace)
    return relocate(try LibraryArchive.inspectExtraction(backup).summary, to: package)
  }

  static func restore(from package: URL, at destination: URL) throws -> LibrarySummary {
    try LibraryArchive.validateDestination(destination, outside: package)
    let workspace = try temporaryDirectory(in: destination.deletingLastPathComponent())
    defer { try? FileManager.default.removeItem(at: workspace) }
    let backup = try unpack(package, in: workspace)
    let checked = try LibraryArchive.inspectExtraction(backup)
    if checked.needsCopy {
      return try LibraryArchive.restore(from: backup, at: destination)
    }
    // This is our private extraction, never a user's directory backup. Keep
    // the receipt in the source ZIP and publish just the verified library.
    try Task.checkCancellation()
    try FileManager.default.removeItem(at: backup.appendingPathComponent(LibraryArchive.receiptName))
    try LibraryArchive.validateDestination(destination, outside: workspace)
    try Task.checkCancellation()
    try FileManager.default.moveItem(at: backup, to: destination)
    return relocate(checked.summary, to: destination)
  }

  private static func unpack(_ package: URL, in workspace: URL) throws -> URL {
    let extracted = workspace.appendingPathComponent("unpacked")
    try SafePackageArchive.extract(package, to: extracted)
    if LibraryArchive.isBackup(extracted) { return extracted }
    // Also accept a Finder-compressed .designerlibrary folder with one enclosing directory.
    let children = try FileManager.default.contentsOfDirectory(at: extracted,
      includingPropertiesForKeys: nil).filter { ![".DS_Store", "__MACOSX"].contains($0.lastPathComponent) }
    if children.count == 1, LibraryArchive.isBackup(children[0]) { return children[0] }
    throw LibraryManagementError.invalidBackup
  }

  private static func temporaryDirectory(in parent: URL = FileManager.default.temporaryDirectory) throws -> URL {
    try Task.checkCancellation()
    let root = parent.appendingPathComponent(".designer-library-package-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    return root
  }

  private static func relocate(_ summary: LibrarySummary, to root: URL) -> LibrarySummary {
    LibrarySummary(root: root, itemCount: summary.itemCount, hiddenLinkCount: summary.hiddenLinkCount,
      assetBytes: summary.assetBytes,
      deletedBytes: summary.deletedBytes, modelBytes: summary.modelBytes, freeBytes: summary.freeBytes,
      online: summary.online, indexVersion: summary.indexVersion)
  }
}
