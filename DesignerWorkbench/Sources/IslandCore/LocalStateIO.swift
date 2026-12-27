import Darwin
import Foundation

/// Shared by thumbnail requests and staged image writes. A replacement at the
/// same path, or a same-size edit, must invalidate an outstanding operation.
package struct LocalFileVersion: Hashable, Sendable {
  private let device: UInt64
  private let inode: UInt64
  package let bytes: Int64
  private let seconds: Int
  private let nanoseconds: Int
  private let changedSeconds: Int
  private let changedNanoseconds: Int

  package func matches(_ file: URL) -> Bool {
    Self.read(file, byteLimit: bytes) == self
  }

  package static func read(_ file: URL, byteLimit: Int64) -> Self? {
    guard file.isFileURL, !file.path.utf8.contains(0) else { return nil }
    var info = stat()
    guard lstat(file.path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
      info.st_size >= 0, info.st_size <= byteLimit
    else { return nil }
    return Self(
      device: UInt64(truncatingIfNeeded: info.st_dev), inode: info.st_ino, bytes: info.st_size,
      seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec,
      changedSeconds: info.st_ctimespec.tv_sec, changedNanoseconds: info.st_ctimespec.tv_nsec)
  }
}

/// Bounded reads for this application's own metadata. Refuses links and special files;
/// unlike Data(contentsOf:), a mistaken FIFO path cannot block the app indefinitely.
public enum LocalStateIO {
  private static func path(_ url: URL) throws -> String {
    guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
    var path = url.standardizedFileURL.path
    while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
    guard !path.utf8.contains(0) else { throw CocoaError(.fileReadInvalidFileName) }
    return path
  }
  private static func attributes(_ url: URL) throws -> stat? {
    var value = stat()
    if lstat(try path(url), &value) == 0 { return value }
    if errno == ENOENT { return nil }
    throw CocoaError(.fileReadNoPermission)
  }
  public static func isPlainDirectoryOrMissing(_ url: URL) -> Bool {
    do {
      guard let value = try attributes(url) else { return true }
      return value.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
    } catch { return false }
  }
  public static func ensureDirectory(_ url: URL, create: Bool) throws {
    if let value = try attributes(url) {
      guard value.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else {
        throw CocoaError(.fileReadUnsupportedScheme)
      }
      return
    }
    guard create else { return }
    try FileManager.default.createDirectory(
      at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard let value = try attributes(url), value.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
    else { throw CocoaError(.fileReadNoPermission) }
  }
  public static func itemExists(_ url: URL) throws -> Bool { try attributes(url) != nil }
  public static func regularFileSize(_ url: URL) throws -> Int? {
    guard let info = try attributes(url) else { return nil }
    guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_size >= 0,
      info.st_size <= Int64(Int.max)
    else { throw CocoaError(.fileReadUnsupportedScheme) }
    return Int(info.st_size)
  }
  public static func readIfPresent(_ url: URL, maxBytes: Int) throws -> Data? {
    guard maxBytes >= 0 else { throw CocoaError(.fileReadTooLarge) }
    let fd = Darwin.open(try path(url), O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    if fd < 0 {
      if errno == ENOENT { return nil }
      throw CocoaError(.fileReadNoPermission)
    }
    defer { Darwin.close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
      throw CocoaError(.fileReadUnsupportedScheme)
    }
    guard info.st_size >= 0, info.st_size <= Int64(maxBytes) else {
      throw CocoaError(.fileReadTooLarge)
    }
    var result = Data()
    result.reserveCapacity(Int(info.st_size))
    var buffer = [UInt8](repeating: 0, count: 16_384)
    while true {
      let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
      if count < 0 && errno == EINTR { continue }
      guard count >= 0 else { throw CocoaError(.fileReadUnknown) }
      if count == 0 { return result }
      guard count <= maxBytes - result.count else { throw CocoaError(.fileReadTooLarge) }
      result.append(contentsOf: buffer.prefix(count))
    }
  }
  public static func writeAtomic(_ data: Data, to url: URL, maxBytes: Int) throws {
    guard data.count <= maxBytes else { throw CocoaError(.fileWriteOutOfSpace) }
    try ensureDirectory(url.deletingLastPathComponent(), create: false)
    if let value = try attributes(url), value.st_mode & mode_t(S_IFMT) != mode_t(S_IFREG) {
      throw CocoaError(.fileWriteNoPermission)
    }
    try data.write(to: url, options: .atomic)
  }
}
