import CryptoKit
import Darwin
import Foundation

enum PackageArchiveError: LocalizedError {
  case unavailable, invalidArchive, unsafePath, unsupportedEntry, tooLarge, insufficientSpace
  case destinationExists, changed

  var errorDescription: String? {
    switch self {
    case .unavailable: "无法使用系统归档服务，请稍后重试。"
    case .invalidArchive: "文件包损坏或不是受支持的 ZIP 文件包。"
    case .unsafePath: "文件包包含不安全或重复的文件路径。"
    case .unsupportedEntry: "文件包包含链接、加密文件或其他不支持的内容。"
    case .tooLarge: "文件包的文件数量或展开大小超过安全限制。"
    case .insufficientSpace: "磁盘剩余空间不足以处理这个文件包。"
    case .destinationExists: "目标已存在，请选择新的名称。"
    case .changed: "文件在打包过程中发生变化，请重试。"
    }
  }
}

/// ZIP archives are read and written using the system libarchive. Extraction writes regular
/// files itself instead of asking an archiver to interpret destination paths or permissions.
enum SafePackageArchive {
  struct Limits: Sendable {
    var maxEntries = 200_000
    var maxFileBytes: Int64 = 4 * 1_024 * 1_024 * 1_024
    var maxTotalBytes: Int64 = 128 * 1_024 * 1_024 * 1_024
    static let standard = Limits()
  }

  private struct Paths {
    var explicit: [String: Bool] = [:]
    var parents: Set<String> = []

    mutating func add(_ raw: String, directory: Bool) throws -> String {
      let path = directory && raw.hasSuffix("/") ? String(raw.dropLast()) : raw
      let parts = path.split(separator: "/", omittingEmptySubsequences: false)
      guard !path.isEmpty, path.utf8.count <= 4_096, parts.count <= 64,
        !path.contains("\\"), !path.contains(":"), !path.utf8.contains(0),
        parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 })
      else { throw PackageArchiveError.unsafePath }
      func key(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive, .widthInsensitive],
          locale: Locale(identifier: "en_US_POSIX"))
      }
      let normalized = key(path)
      guard explicit[normalized] == nil, directory || !parents.contains(normalized) else {
        throw PackageArchiveError.unsafePath
      }
      for count in 1..<parts.count {
        let parent = key(parts.prefix(count).joined(separator: "/"))
        guard explicit[parent] != false else { throw PackageArchiveError.unsafePath }
        parents.insert(parent)
      }
      explicit[normalized] = directory
      return path
    }
  }

  static func extract(_ archive: URL, to destination: URL, limits: Limits = .standard) throws {
    try Task.checkCancellation()
    try validate(limits)
    try validateDestination(destination)
    let input = try openRegular(archive)
    defer { Darwin.close(input) }
    let manifest = try ZIPDirectory.validate(input, limits: limits)
    let api = try ArchiveAPI.get()
    guard let reader = api.readNew() else { throw PackageArchiveError.unavailable }
    defer { _ = api.readFree(reader) }
    guard api.readZIP(reader) == 0, api.readOpen(reader, input, 65_536) == 0 else {
      throw PackageArchiveError.invalidArchive
    }
    let stage = try stagingDirectory(beside: destination)
    var committed = false
    defer { if !committed { try? FileManager.default.removeItem(at: stage) } }
    var paths = Paths()
    var count = 0
    var total: Int64 = 0
    var buffer = [UInt8](repeating: 0, count: 65_536)
    while true {
      try Task.checkCancellation()
      var entry: OpaquePointer?
      let status = api.readNext(reader, &entry)
      if status == 1 { break } // ARCHIVE_EOF
      guard status == 0, let entry else { throw PackageArchiveError.invalidArchive }
      count += 1
      guard count <= limits.maxEntries else { throw PackageArchiveError.tooLarge }
      guard api.entryEncrypted(entry) == 0, api.entrySymlink(entry) == nil,
        api.entryHardlink(entry) == nil else { throw PackageArchiveError.unsupportedEntry }
      let kind = api.entryType(entry)
      guard kind == 0o100000 || kind == 0o040000 else { throw PackageArchiveError.unsupportedEntry }
      let directory = kind == 0o040000
      guard let encoded = api.entryPath(entry), let raw = String(validatingCString: encoded) else {
        throw PackageArchiveError.unsafePath
      }
      let path = try paths.add(raw, directory: directory)
      guard api.entrySizeSet(entry) != 0 else { throw PackageArchiveError.invalidArchive }
      let size = api.entrySize(entry)
      guard size >= 0, size <= limits.maxFileBytes, size <= limits.maxTotalBytes - total,
        !directory || size == 0 else { throw PackageArchiveError.tooLarge }
      total += size
      try requireSpace(size, on: stage)
      let output = stage.appendingPathComponent(path)
      if directory {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true,
          attributes: [.posixPermissions: 0o700])
        continue
      }
      try FileManager.default.createDirectory(at: output.deletingLastPathComponent(),
        withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let fd = Darwin.open(output.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
      guard fd >= 0 else { throw PackageArchiveError.unsafePath }
      do {
        defer { Darwin.close(fd) }
        var received: Int64 = 0
        while true {
          try Task.checkCancellation()
          let bytes = api.readData(reader, &buffer, buffer.count)
          guard bytes >= 0 else { throw PackageArchiveError.invalidArchive }
          if bytes == 0 { break }
          guard Int64(bytes) <= size - received else { throw PackageArchiveError.tooLarge }
          received += Int64(bytes)
          try buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset < bytes {
              let written = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), bytes - offset)
              if written < 0 && errno == EINTR { continue }
              guard written > 0 else { throw CocoaError(.fileWriteUnknown) }
              offset += written
            }
          }
        }
        guard received == size else { throw PackageArchiveError.invalidArchive }
      }
    }
    guard count == manifest.count, total == manifest.bytes, api.readClose(reader) == 0 else {
      throw PackageArchiveError.invalidArchive
    }
    try Task.checkCancellation()
    try validateDestination(destination)
    try FileManager.default.moveItem(at: stage, to: destination)
    committed = true
  }

  static func create(from root: URL, at destination: URL, limits: Limits = .standard) throws {
    let archive = try Writer(from: root, at: destination, limits: limits)
    try archive.appendContents(of: root, prefix: "")
    try archive.publish()
  }

  /// One serial writer owns the private partial ZIP until publish succeeds.
  /// A failed download, changed source or cancellation discards the partial file.
  final class Writer {
    private let api: ArchiveAPI
    private let writer: OpaquePointer
    private let fd: Int32
    private let stage: URL
    private let output: URL
    private let destination: URL
    private let root: URL
    private let limits: Limits
    private var paths = Paths()
    private var count = 0
    private var total: Int64 = 0
    private var buffer = [UInt8](repeating: 0, count: 65_536)
    private var closed = false

    init(from root: URL, at destination: URL, limits: Limits = .standard) throws {
      try Task.checkCancellation()
      try validate(limits)
      try requireDirectory(root)
      try validateDestination(destination)
      let source = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
      let target = destination.deletingLastPathComponent().resolvingSymlinksInPath()
        .appendingPathComponent(destination.lastPathComponent).standardizedFileURL.pathComponents
      guard !target.starts(with: source) else { throw PackageArchiveError.unsafePath }
      self.root = root
      self.limits = limits
      self.destination = destination
      api = try ArchiveAPI.get()
      stage = try stagingDirectory(beside: destination)
      output = stage.appendingPathComponent("archive.zip")
      fd = Darwin.open(output.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
      guard fd >= 0 else {
        try? FileManager.default.removeItem(at: stage)
        throw CocoaError(.fileWriteNoPermission)
      }
      guard let handle = api.writeNew() else {
        Darwin.close(fd)
        try? FileManager.default.removeItem(at: stage)
        throw PackageArchiveError.unavailable
      }
      writer = handle
      guard api.writeZIP(writer) == 0, api.writeOpen(writer, fd) == 0 else {
        throw PackageArchiveError.invalidArchive
      }
    }

    deinit {
      _ = api.writeFree(writer)
      Darwin.close(fd)
      try? FileManager.default.removeItem(at: stage)
    }

    fileprivate func appendContents(of folder: URL, prefix: String) throws {
      try requireDirectory(folder)
      let children = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
      for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
        try Task.checkCancellation()
        let path = prefix + child.lastPathComponent
        var info = stat()
        guard lstat(child.path, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
        switch info.st_mode & mode_t(S_IFMT) {
        case mode_t(S_IFDIR):
          try appendDirectory(path)
          try appendContents(of: child, prefix: path + "/")
        case mode_t(S_IFREG):
          try appendFile(path, size: info.st_size)
        default: throw PackageArchiveError.unsupportedEntry
        }
      }
    }

    private func header(_ path: String, directory: Bool, size: Int64) throws {
      try Task.checkCancellation()
      guard !closed else { throw PackageArchiveError.invalidArchive }
      count += 1
      guard count <= limits.maxEntries else { throw PackageArchiveError.tooLarge }
      _ = try paths.add(path, directory: directory)
      guard size >= 0, size <= limits.maxFileBytes, size <= limits.maxTotalBytes - total else {
        throw PackageArchiveError.tooLarge
      }
      total += size
      guard let entry = api.entryNew() else { throw PackageArchiveError.unavailable }
      defer { api.entryFree(entry) }
      (directory ? path + "/" : path).withCString { api.setPath(entry, $0) }
      api.setType(entry, directory ? 0o040000 : 0o100000)
      api.setPermissions(entry, directory ? 0o700 : 0o600)
      api.setSize(entry, size)
      guard api.writeHeader(writer, entry) == 0 else { throw PackageArchiveError.invalidArchive }
    }

    private func write(_ bytes: UnsafeRawBufferPointer) throws {
      var offset = 0
      while offset < bytes.count {
        try Task.checkCancellation()
        let length = min(bytes.count - offset, 65_536)
        let written = api.writeData(writer, bytes.baseAddress!.advanced(by: offset), length)
        guard written > 0, written <= length else { throw PackageArchiveError.invalidArchive }
        offset += written
      }
    }

    private func finishEntry() throws {
      guard api.writeFinish(writer) == 0 else { throw PackageArchiveError.invalidArchive }
    }

    func appendDirectory(_ path: String) throws {
      try header(path, directory: true, size: 0)
      try requireDirectory(root.appendingPathComponent(path))
      try finishEntry()
    }

    func appendData(_ data: Data, path: String) throws {
      try header(path, directory: false, size: Int64(data.count))
      try data.withUnsafeBytes(write)
      try finishEntry()
    }

    func appendFile(_ path: String, size: Int64, sha256: String? = nil, progress: (Int64) -> Void = { _ in }) throws {
      try header(path, directory: false, size: size)
      let url = root.appendingPathComponent(path)
      var before = stat()
      guard lstat(url.path, &before) == 0, before.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
        before.st_size == size else { throw PackageArchiveError.changed }
      let input = try openRegular(url)
      defer { Darwin.close(input) }
      var actual = stat()
      guard fstat(input, &actual) == 0, sameFile(before, actual) else { throw PackageArchiveError.changed }
      var hash = SHA256()
      var remaining = size
      while remaining > 0 {
        try Task.checkCancellation()
        let requested = Int(min(remaining, Int64(buffer.count)))
        let bytes = Darwin.read(input, &buffer, requested)
        if bytes < 0 && errno == EINTR { continue }
        guard bytes > 0 else { throw PackageArchiveError.changed }
        try buffer.withUnsafeBytes { raw in
          let chunk = UnsafeRawBufferPointer(rebasing: raw[..<bytes])
          if sha256 != nil { hash.update(bufferPointer: chunk) }
          try write(chunk)
        }
        remaining -= Int64(bytes)
        progress(size - remaining)
      }
      guard fstat(input, &actual) == 0, sameFile(before, actual) else { throw PackageArchiveError.changed }
      if let sha256, hash.finalize().map({ String(format: "%02x", $0) }).joined() != sha256 {
        throw PackageArchiveError.changed
      }
      try finishEntry()
    }

    func publish() throws {
      try Task.checkCancellation()
      guard !closed, count > 0 else { throw PackageArchiveError.invalidArchive }
      closed = true
      guard api.writeClose(writer) == 0 else { throw PackageArchiveError.invalidArchive }
      try Task.checkCancellation()
      try validateDestination(destination)
      try FileManager.default.moveItem(at: output, to: destination)
    }
  }

  private static func sameFile(_ before: stat, _ after: stat) -> Bool {
    before.st_dev == after.st_dev && before.st_ino == after.st_ino && before.st_size == after.st_size
      && before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec
      && before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec
      && before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec
      && before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec
  }

  private static func validate(_ limits: Limits) throws {
    guard limits.maxEntries > 0, limits.maxEntries <= 1_000_000,
      limits.maxFileBytes > 0, limits.maxTotalBytes > 0 else { throw PackageArchiveError.tooLarge }
  }

  private static func requireSpace(_ bytes: Int64, on directory: URL) throws {
    let capacity = try directory.resourceValues(forKeys: [
      .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
    ])
    let available = capacity.volumeAvailableCapacityForImportantUsage
      ?? capacity.volumeAvailableCapacity.map(Int64.init)
    if let available, bytes > available { throw PackageArchiveError.insufficientSpace }
  }

  private static func openRegular(_ file: URL) throws -> Int32 {
    guard file.isFileURL, !file.path.utf8.contains(0) else { throw PackageArchiveError.unsafePath }
    let fd = Darwin.open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw PackageArchiveError.unsafePath }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
      Darwin.close(fd)
      throw PackageArchiveError.unsupportedEntry
    }
    return fd
  }

  private static func requireDirectory(_ directory: URL) throws {
    var info = stat()
    guard directory.isFileURL, !directory.path.utf8.contains(0), lstat(directory.path, &info) == 0,
      info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { throw PackageArchiveError.unsafePath }
  }

  private static func validateDestination(_ destination: URL) throws {
    guard destination.isFileURL, !destination.path.utf8.contains(0),
      !["", ".", "..", "/"].contains(destination.lastPathComponent) else {
      throw PackageArchiveError.unsafePath
    }
    try requireDirectory(destination.deletingLastPathComponent())
    var info = stat()
    if lstat(destination.path, &info) == 0 { throw PackageArchiveError.destinationExists }
    guard errno == ENOENT else { throw PackageArchiveError.unsafePath }
  }

  private static func stagingDirectory(beside destination: URL) throws -> URL {
    let stage = destination.deletingLastPathComponent()
      .appendingPathComponent(".designer-package-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    return stage
  }

  /// Check the original ZIP names before libarchive can normalize them. Reading only bounded
  /// headers also rejects oversized directories, split archives and inconsistent local headers.
  private enum ZIPDirectory {
    struct Summary { let count: Int; let bytes: Int64 }

    static func validate(_ fd: Int32, limits: Limits) throws -> Summary {
      var info = stat()
      guard fstat(fd, &info) == 0, info.st_size >= 22 else { throw PackageArchiveError.invalidArchive }
      let length = UInt64(info.st_size)
      let tailSize = Int(min(length, 65_557))
      let tailOffset = length - UInt64(tailSize)
      let tail = try read(fd, at: tailOffset, count: tailSize, length: length)
      guard let end = (0...(tailSize - 22)).reversed().first(where: {
        u32(tail, $0) == 0x06054b50 && $0 + 22 + Int(u16(tail, $0 + 20)) == tailSize
      }), u16(tail, end + 4) == 0, u16(tail, end + 6) == 0,
        u16(tail, end + 8) == u16(tail, end + 10) else { throw PackageArchiveError.invalidArchive }
      let endOffset = tailOffset + UInt64(end)
      var entries = UInt64(u16(tail, end + 10))
      var size = UInt64(u32(tail, end + 12))
      var offset = UInt64(u32(tail, end + 16))
      if entries == 0xffff || size == 0xffffffff || offset == 0xffffffff {
        guard endOffset >= 20 else { throw PackageArchiveError.invalidArchive }
        let locator = try read(fd, at: endOffset - 20, count: 20, length: length)
        guard u32(locator, 0) == 0x07064b50, u32(locator, 4) == 0, u32(locator, 16) == 1 else {
          throw PackageArchiveError.invalidArchive
        }
        let recordOffset = u64(locator, 8)
        let record = try read(fd, at: recordOffset, count: 56, length: length)
        guard u32(record, 0) == 0x06064b50, u64(record, 4) >= 44,
          recordOffset <= endOffset - 20, endOffset - 20 - recordOffset >= 56,
          u64(record, 4) <= endOffset - 20 - recordOffset - 12,
          u32(record, 16) == 0, u32(record, 20) == 0, u64(record, 24) == u64(record, 32) else {
          throw PackageArchiveError.invalidArchive
        }
        entries = u64(record, 32)
        size = u64(record, 40)
        offset = u64(record, 48)
      }
      guard entries > 0, entries <= UInt64(limits.maxEntries), size <= 64_000_000 else {
        throw PackageArchiveError.tooLarge
      }
      guard offset <= endOffset, size <= endOffset - offset else { throw PackageArchiveError.invalidArchive }
      let centralEnd = offset + size
      var cursor = offset
      var paths = Paths()
      var total: Int64 = 0
      for _ in 0..<Int(entries) {
        try Task.checkCancellation()
        guard cursor <= centralEnd, centralEnd - cursor >= 46 else { throw PackageArchiveError.invalidArchive }
        let header = try read(fd, at: cursor, count: 46, length: length)
        guard u32(header, 0) == 0x02014b50 else { throw PackageArchiveError.invalidArchive }
        let flags = u16(header, 8)
        guard flags & 0x41 == 0 else { throw PackageArchiveError.unsupportedEntry }
        let nameSize = Int(u16(header, 28))
        let extraSize = Int(u16(header, 30))
        let commentSize = Int(u16(header, 32))
        guard nameSize > 0, nameSize <= 4_096,
          UInt64(46 + nameSize + extraSize + commentSize) <= centralEnd - cursor else {
          throw PackageArchiveError.invalidArchive
        }
        let rawName = try read(fd, at: cursor + 46, count: nameSize, length: length)
        guard let name = String(data: rawName, encoding: .utf8) else { throw PackageArchiveError.unsafePath }
        let mode = (u32(header, 38) >> 16) & 0xf000
        guard mode == 0 || mode == 0x4000 || mode == 0x8000 else { throw PackageArchiveError.unsupportedEntry }
        let directory = mode == 0x4000 || name.hasSuffix("/") || u32(header, 38) & 0x10 != 0
        _ = try paths.add(name, directory: directory)
        var uncompressed = UInt64(u32(header, 24))
        var compressed = UInt64(u32(header, 20))
        var localOffset = UInt64(u32(header, 42))
        var disk = UInt64(u16(header, 34))
        if uncompressed == 0xffffffff || compressed == 0xffffffff || localOffset == 0xffffffff || disk == 0xffff {
          let extra = try read(fd, at: cursor + 46 + UInt64(nameSize), count: extraSize, length: length)
          var field = 0
          var found = false
          while field + 4 <= extra.count {
            let tag = u16(extra, field)
            let fieldLength = Int(u16(extra, field + 2))
            guard fieldLength <= extra.count - field - 4 else { throw PackageArchiveError.invalidArchive }
            if tag == 1 {
              var position = field + 4
              func value(_ bytes: Int) throws -> UInt64 {
                guard bytes <= field + 4 + fieldLength - position else { throw PackageArchiveError.invalidArchive }
                defer { position += bytes }
                return bytes == 8 ? u64(extra, position) : UInt64(u32(extra, position))
              }
              if uncompressed == 0xffffffff { uncompressed = try value(8) }
              if compressed == 0xffffffff { compressed = try value(8) }
              if localOffset == 0xffffffff { localOffset = try value(8) }
              if disk == 0xffff { disk = try value(4) }
              found = true
              break
            }
            field += 4 + fieldLength
          }
          guard found else { throw PackageArchiveError.invalidArchive }
        }
        guard disk == 0, localOffset < offset, offset - localOffset >= 30 else {
          throw PackageArchiveError.invalidArchive
        }
        guard uncompressed <= UInt64(limits.maxFileBytes), uncompressed <= UInt64(limits.maxTotalBytes - total),
          !directory || uncompressed == 0 else { throw PackageArchiveError.tooLarge }
        total += Int64(uncompressed)
        let local = try read(fd, at: localOffset, count: 30, length: length)
        let localNameSize = Int(u16(local, 26))
        let localExtraSize = Int(u16(local, 28))
        let prefixSize = UInt64(30 + localNameSize + localExtraSize)
        guard u32(local, 0) == 0x04034b50, u16(local, 6) == flags, u16(local, 8) == u16(header, 10),
          localNameSize == nameSize, prefixSize <= offset - localOffset,
          compressed <= offset - localOffset - prefixSize,
          try read(fd, at: localOffset + 30, count: localNameSize, length: length) == rawName else {
          throw PackageArchiveError.invalidArchive
        }
        cursor += UInt64(46 + nameSize + extraSize + commentSize)
      }
      guard cursor == centralEnd else { throw PackageArchiveError.invalidArchive }
      return Summary(count: Int(entries), bytes: total)
    }

    private static func read(_ fd: Int32, at offset: UInt64, count: Int, length: UInt64) throws -> Data {
      guard offset <= length, UInt64(count) <= length - offset else { throw PackageArchiveError.invalidArchive }
      var result = Data(count: count)
      try result.withUnsafeMutableBytes { raw in
        var completed = 0
        while completed < count {
          try Task.checkCancellation()
          let bytes = pread(fd, raw.baseAddress!.advanced(by: completed), count - completed, off_t(offset) + off_t(completed))
          if bytes < 0 && errno == EINTR { continue }
          guard bytes > 0 else { throw PackageArchiveError.invalidArchive }
          completed += bytes
        }
      }
      return result
    }

    private static func u16(_ data: Data, _ at: Int) -> UInt16 {
      UInt16(data[at]) | UInt16(data[at + 1]) << 8
    }
    private static func u32(_ data: Data, _ at: Int) -> UInt32 {
      UInt32(u16(data, at)) | UInt32(u16(data, at + 2)) << 16
    }
    private static func u64(_ data: Data, _ at: Int) -> UInt64 {
      UInt64(u32(data, at)) | UInt64(u32(data, at + 4)) << 32
    }
  }
}

/// Keep the Apple supplied library loaded for the process lifetime. All archive and entry
/// handles are per operation; the immutable symbol table can be shared between background tasks.
private final class ArchiveAPI: @unchecked Sendable {
  typealias New = @convention(c) () -> OpaquePointer?
  typealias Action = @convention(c) (OpaquePointer) -> Int32
  typealias OpenRead = @convention(c) (OpaquePointer, Int32, Int) -> Int32
  typealias OpenWrite = @convention(c) (OpaquePointer, Int32) -> Int32
  typealias Next = @convention(c) (OpaquePointer, UnsafeMutablePointer<OpaquePointer?>) -> Int32
  typealias Read = @convention(c) (OpaquePointer, UnsafeMutableRawPointer, Int) -> Int
  typealias Write = @convention(c) (OpaquePointer, UnsafeRawPointer, Int) -> Int
  typealias EntryString = @convention(c) (OpaquePointer) -> UnsafePointer<CChar>?
  typealias EntryType = @convention(c) (OpaquePointer) -> UInt16
  typealias EntrySize = @convention(c) (OpaquePointer) -> Int64
  typealias EntryFree = @convention(c) (OpaquePointer) -> Void
  typealias SetString = @convention(c) (OpaquePointer, UnsafePointer<CChar>) -> Void
  typealias SetType = @convention(c) (OpaquePointer, UInt16) -> Void
  typealias SetSize = @convention(c) (OpaquePointer, Int64) -> Void
  typealias Header = @convention(c) (OpaquePointer, OpaquePointer) -> Int32

  static let shared = try? ArchiveAPI()
  static func get() throws -> ArchiveAPI {
    guard let shared else { throw PackageArchiveError.unavailable }
    return shared
  }

  let readNew: New, writeNew: New, entryNew: New
  let readZIP: Action, readFree: Action, readClose: Action
  let writeZIP: Action, writeFree: Action, writeClose: Action, writeFinish: Action
  let readOpen: OpenRead, writeOpen: OpenWrite
  let readNext: Next, readData: Read, writeData: Write
  let entryPath: EntryString, entrySymlink: EntryString, entryHardlink: EntryString
  let entryType: EntryType, entrySize: EntrySize, entrySizeSet: Action, entryEncrypted: Action
  let entryFree: EntryFree, setPath: SetString, setType: SetType, setPermissions: SetType, setSize: SetSize
  let writeHeader: Header

  private init() throws {
    guard let library = dlopen("/usr/lib/libarchive.2.dylib", RTLD_NOW | RTLD_LOCAL) else {
      throw PackageArchiveError.unavailable
    }
    func symbol<T>(_ name: String, _: T.Type) throws -> T {
      guard let pointer = dlsym(library, name) else { throw PackageArchiveError.unavailable }
      return unsafeBitCast(pointer, to: T.self)
    }
    readNew = try symbol("archive_read_new", New.self)
    readZIP = try symbol("archive_read_support_format_zip", Action.self)
    readFree = try symbol("archive_read_free", Action.self)
    readClose = try symbol("archive_read_close", Action.self)
    readOpen = try symbol("archive_read_open_fd", OpenRead.self)
    readNext = try symbol("archive_read_next_header", Next.self)
    readData = try symbol("archive_read_data", Read.self)
    entryPath = try symbol("archive_entry_pathname_utf8", EntryString.self)
    entrySymlink = try symbol("archive_entry_symlink", EntryString.self)
    entryHardlink = try symbol("archive_entry_hardlink", EntryString.self)
    entryType = try symbol("archive_entry_filetype", EntryType.self)
    entrySize = try symbol("archive_entry_size", EntrySize.self)
    entrySizeSet = try symbol("archive_entry_size_is_set", Action.self)
    entryEncrypted = try symbol("archive_entry_is_encrypted", Action.self)
    writeNew = try symbol("archive_write_new", New.self)
    writeZIP = try symbol("archive_write_set_format_zip", Action.self)
    writeFree = try symbol("archive_write_free", Action.self)
    writeClose = try symbol("archive_write_close", Action.self)
    writeFinish = try symbol("archive_write_finish_entry", Action.self)
    writeOpen = try symbol("archive_write_open_fd", OpenWrite.self)
    writeData = try symbol("archive_write_data", Write.self)
    writeHeader = try symbol("archive_write_header", Header.self)
    entryNew = try symbol("archive_entry_new", New.self)
    entryFree = try symbol("archive_entry_free", EntryFree.self)
    setPath = try symbol("archive_entry_set_pathname_utf8", SetString.self)
    setType = try symbol("archive_entry_set_filetype", SetType.self)
    setPermissions = try symbol("archive_entry_set_perm", SetType.self)
    setSize = try symbol("archive_entry_set_size", SetSize.self)
  }
}
