import Darwin
import Foundation

/// Prevents two prototype/fork instances from concurrently overwriting the same local store.
public final class DirectoryLease: @unchecked Sendable {
  private let mutex = NSLock()
  private var descriptor: Int32?
  private let lockFile: URL
  private let root: URL
  public init(root: URL) throws {
    self.root = root
    try LocalStateIO.ensureDirectory(root, create: true)
    let file = root.appendingPathComponent(".writer-lock")
    lockFile = file
    let fd = Darwin.open(
      file.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, S_IRUSR | S_IWUSR)
    guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
      info.st_nlink == 1
    else {
      Darwin.close(fd)
      throw CocoaError(.fileWriteNoPermission)
    }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      Darwin.close(fd)
      throw CocoaError(.fileLocking)
    }
    descriptor = fd
  }
  public var isValid: Bool {
    mutex.lock()
    defer { mutex.unlock() }
    guard let descriptor else { return false }
    guard LocalStateIO.isPlainDirectoryOrMissing(root) else { return false }
    var held = stat()
    var current = stat()
    guard fstat(descriptor, &held) == 0, lstat(lockFile.path, &current) == 0,
      held.st_nlink == 1, current.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
      held.st_dev == current.st_dev, held.st_ino == current.st_ino
    else { return false }
    return true
  }
  public func release() {
    mutex.lock()
    defer { mutex.unlock() }
    guard let descriptor else { return }
    self.descriptor = nil
    _ = flock(descriptor, LOCK_UN)
    Darwin.close(descriptor)
  }
  deinit { release() }
}
