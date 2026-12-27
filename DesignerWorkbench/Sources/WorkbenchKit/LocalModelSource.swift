import Darwin
import Foundation
import IslandCore

/// A user-picked directory is a source of bytes only. Ignore every file not
/// named by the app's pinned manifest, including the source's own receipts.
/// The installer verifies each staged file before publishing a fresh receipt.
struct LocalModelSource: Sendable {
  enum Failure: LocalizedError {
    case notFound, currentLibrary, changed

    var errorDescription: String? {
      switch self {
      case .notFound: "未找到本版本需要的完整 Qwen 文件。请选择已安装该模型的设计岛资料库或模型文件夹。"
      case .currentLibrary: "请选择当前资料库以外的模型文件夹。"
      case .changed: "所选模型文件已更改或磁盘已断开，请重新选择。"
      }
    }
  }

  let selection: URL
  let directory: URL
  private let versions: [String: LocalFileVersion]
  private let folders: [URL]

  static func inspect(_ folder: URL, manifest: PromptModelManifest, destination: URL) throws -> Self {
    try Task.checkCancellation()
    guard folder.isFileURL, manifest.valid else { throw Failure.notFound }
    let selected = folder.standardizedFileURL
    let parts = ["LocalModels", manifest.model.rawValue, manifest.model.revision]
    // The selection can be a library, LocalModels, a model or the revision
    // folder itself. Do not enumerate sibling libraries or user assets.
    for offset in 0...parts.count {
      var folders = [selected]
      var path = selected
      for child in parts.dropFirst(offset) {
        path.appendPathComponent(child, isDirectory: true)
        folders.append(path)
      }
      guard folders.allSatisfy(Self.isDirectory) else { continue }
      if path.resolvingSymlinksInPath().standardizedFileURL.path ==
        destination.resolvingSymlinksInPath().standardizedFileURL.path {
        throw Failure.currentLibrary
      }
      var versions: [String: LocalFileVersion] = [:]
      for file in manifest.files {
        try Task.checkCancellation()
        guard let version = LocalFileVersion.read(path.appendingPathComponent(file.name), byteLimit: file.size),
          version.bytes == file.size else { break }
        versions[file.name] = version
      }
      if versions.count == manifest.files.count {
        return Self(selection: selected, directory: path, versions: versions, folders: folders)
      }
    }
    throw Failure.notFound
  }

  private static func isDirectory(_ url: URL) -> Bool {
    LocalStateIO.isPlainDirectoryOrMissing(url) && (try? LocalStateIO.itemExists(url)) == true
  }

  func copy(_ file: PromptModelFile, to target: URL, progress: @Sendable (Int64) -> Void) throws {
    try Task.checkCancellation()
    let source = directory.appendingPathComponent(file.name)
    guard file.valid, target.isFileURL, target.lastPathComponent == file.name,
      let version = versions[file.name], version.bytes == file.size,
      folders.allSatisfy(Self.isDirectory), version.matches(source) else { throw Failure.changed }
    let input = Darwin.open(source.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard input >= 0 else { throw Failure.changed }
    defer { Darwin.close(input) }
    var attributes = stat()
    guard fstat(input, &attributes) == 0, attributes.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
      attributes.st_size == file.size else { throw Failure.changed }
    let parent = Darwin.open(target.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard parent >= 0 else { throw CocoaError(.fileWriteNoPermission) }
    defer { Darwin.close(parent) }

    // Prefer an independent copy-on-write file. Never hard-link the two
    // libraries. On a different volume use bounded, cancellable streaming.
    if fclonefileat(input, parent, file.name, UInt32(CLONE_NOOWNERCOPY | CLONE_NOFOLLOW)) == 0 {
      progress(file.size)
    } else {
      if errno == ENOSPC { throw CocoaError(.fileWriteOutOfSpace) }
      let output = openat(parent, file.name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
      guard output >= 0 else {
        if errno == ENOSPC { throw CocoaError(.fileWriteOutOfSpace) }
        throw CocoaError(.fileWriteNoPermission)
      }
      let writer = FileHandle(fileDescriptor: output, closeOnDealloc: true)
      defer { try? writer.close() }
      try Self.stream(from: FileHandle(fileDescriptor: input, closeOnDealloc: false),
        to: writer, expected: file.size, progress: progress)
      try writer.close()
    }
    try Task.checkCancellation()
    guard version.matches(source) else { throw Failure.changed }
  }

  static func stream(from input: FileHandle, to output: FileHandle, expected: Int64,
    progress: @Sendable (Int64) -> Void) throws {
    var bytes: Int64 = 0
    while bytes < expected {
      try Task.checkCancellation()
      let limit = Int(min(1_048_576, expected - bytes))
      guard let chunk = try input.read(upToCount: limit), !chunk.isEmpty else { throw Failure.changed }
      try output.write(contentsOf: chunk)
      bytes += Int64(chunk.count)
      progress(bytes)
    }
    guard try input.read(upToCount: 1)?.isEmpty != false else { throw Failure.changed }
  }
}
