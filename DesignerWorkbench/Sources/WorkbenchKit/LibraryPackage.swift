import Foundation

/// Portable ZIP form of the existing verified directory backup. It intentionally excludes
/// model downloads and does not merge or overwrite an existing library.
enum LibraryPackage {
  static let pathExtension = "designerpack"

  static func create(from root: URL, at destination: URL) throws -> LibrarySummary {
    try Task.checkCancellation()
    guard destination.isFileURL, !destination.path.utf8.contains(0) else {
      throw LibraryManagementError.unsafePath
    }
    let source = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
    let target = destination.deletingLastPathComponent().resolvingSymlinksInPath()
      .appendingPathComponent(destination.lastPathComponent).standardizedFileURL.pathComponents
    guard !target.starts(with: source), !source.starts(with: target) else {
      throw LibraryManagementError.unsafePath
    }
    let workspace = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: workspace) }
    let snapshot = workspace.appendingPathComponent("contents.designerlibrary")
    let summary = try LibraryArchive.create(from: root, at: snapshot)
    try SafePackageArchive.create(from: snapshot, at: destination)
    return relocate(summary, to: destination)
  }

  /// Inspection includes the receipt and SHA-256 checks performed by a normal restore.
  static func inspect(_ package: URL) throws -> LibrarySummary {
    let workspace = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: workspace) }
    let backup = try unpack(package, in: workspace)
    let verified = workspace.appendingPathComponent("verified-library")
    return relocate(try LibraryArchive.restore(from: backup, at: verified), to: package)
  }

  static func restore(from package: URL, at destination: URL) throws -> LibrarySummary {
    let workspace = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: workspace) }
    let backup = try unpack(package, in: workspace)
    return try LibraryArchive.restore(from: backup, at: destination)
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

  private static func temporaryDirectory() throws -> URL {
    try Task.checkCancellation()
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("designer-library-package-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    return root
  }

  private static func relocate(_ summary: LibrarySummary, to root: URL) -> LibrarySummary {
    LibrarySummary(root: root, itemCount: summary.itemCount, assetBytes: summary.assetBytes,
      deletedBytes: summary.deletedBytes, modelBytes: summary.modelBytes, freeBytes: summary.freeBytes)
  }
}
