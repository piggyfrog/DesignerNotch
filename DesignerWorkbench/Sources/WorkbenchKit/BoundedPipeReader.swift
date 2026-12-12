import Darwin
import Foundation

/// One bounded chunk may await the main actor at a time. Pausing the dispatch source applies
/// backpressure instead of queuing unbounded Data objects while the UI is busy importing a file.
final class BoundedPipeReader: @unchecked Sendable {
  typealias Acknowledge = @Sendable () -> Void
  typealias Handler = @Sendable (Data, @escaping Acknowledge) -> Void
  private let queue = DispatchQueue(label: "designer-island.worker-pipe")
  private let source: DispatchSourceRead
  private let descriptor: Int32
  private let handler: Handler
  private var paused = false
  private var cancelled = false

  init(file: FileHandle, handler: @escaping Handler) throws {
    let fd = fcntl(file.fileDescriptor, F_DUPFD_CLOEXEC, 0)
    guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
    let flags = fcntl(fd, F_GETFL)
    guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else {
      Darwin.close(fd)
      throw CocoaError(.fileReadUnknown)
    }
    descriptor = fd
    self.handler = handler
    source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    source.setCancelHandler { Darwin.close(fd) }
    source.setEventHandler { [weak self] in self?.readOneChunk() }
    source.activate()
  }
  func cancel() {
    queue.async { [self] in cancelOnQueue() }
  }
  private func cancelOnQueue() {
    guard !cancelled else { return }
    cancelled = true
    if paused {
      paused = false
      source.resume()
    }
    source.cancel()
  }
  private func readOneChunk() {
    guard !cancelled, !paused else { return }
    var buffer = [UInt8](repeating: 0, count: 32_768)
    let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
    if count < 0 && (errno == EAGAIN || errno == EINTR) { return }
    paused = true
    source.suspend()
    let data = count > 0 ? Data(buffer.prefix(count)) : Data()
    handler(data) { [weak self] in
      guard let self else { return }
      queue.async { [self] in
        guard !cancelled, paused else { return }
        paused = false
        source.resume()
      }
    }
  }
  deinit {
    // Normal teardown calls cancel(), which retains self until the balanced cancel is queued.
    // This fallback also balances a paused source if an initializer's owner drops it early.
    if !cancelled {
      if paused { source.resume() }
      source.cancel()
    }
  }
}
