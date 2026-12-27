import Darwin
import Foundation
import IslandCore

enum PromptArtifactDownloadError: Error {
  case untrustedSource
  case httpStatus(Int)
  case invalidFile
}

enum PromptArtifactRecovery: Equatable, Sendable {
  case waiting(attempt: Int, limit: Int)
  case resumed
  case restarted
}

/// Retry only transient connection failures in this one installation. A retry
/// starts from the trusted catalog URL and continues on the same open handle.
/// The coordinator verifies every digest before publishing the private stage.
final class PromptArtifactDownloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private let lock = NSLock()
  private var task: URLSessionDataTask?
  private var cancelled = false
  private var started = false

  // One request at a time. The async loop transfers ownership of these fields
  // to the serial delegate until didCompleteWithError resumes the continuation.
  private var continuation: CheckedContinuation<Void, Error>?
  private var failure: Error?
  private var destination: URL?
  private var output: FileHandle?
  private var received: Int64 = 0
  private var expected: Int64 = 0
  private var lastProgressUptime: TimeInterval = 0
  private var progress: (@Sendable (Int64) -> Void)?
  private var recovery: (@Sendable (PromptArtifactRecovery) -> Void)?
  private var rangeStart: Int64 = 0
  private var canResume = true
  private var retry = 0

  func download(
    from url: URL, to destination: URL, size: Int64, protocolClass: URLProtocol.Type? = nil,
    retryDelays: [Duration] = [.seconds(1), .seconds(3)],
    recovery: @escaping @Sendable (PromptArtifactRecovery) -> Void = { _ in },
    progress: @escaping @Sendable (Int64) -> Void
  ) async throws {
    try Task.checkCancellation()
    guard PromptDownloadPolicy.trusted(url) else { throw PromptArtifactDownloadError.untrustedSource }
    guard size > 0, destination.isFileURL, lock.withLock({
      guard !started else { return false }
      started = true
      return true
    }) else { throw PromptArtifactDownloadError.invalidFile }
    self.destination = destination
    self.expected = size
    self.progress = progress
    self.recovery = recovery
    defer {
      try? output?.close()
      output = nil
      self.progress = nil
      self.recovery = nil
    }
    while true {
      try Task.checkCancellation()
      rangeStart = canResume ? received : 0
      do {
        try await request(url, protocolClass: protocolClass)
        break
      } catch let error as URLError where retry < retryDelays.count && received < size
        && [.networkConnectionLost, .timedOut, .notConnectedToInternet, .cannotConnectToHost,
          .cannotFindHost, .dnsLookupFailed].contains(error.code)
      {
        try Task.checkCancellation()
        let delay = retryDelays[retry]
        retry += 1
        progress(received)
        recovery(.waiting(attempt: retry, limit: retryDelays.count))
        try await Task.sleep(for: delay)
      }
    }
    try Task.checkCancellation()
    guard let handle = output, received == size else { throw PromptArtifactDownloadError.invalidFile }
    try handle.close()
    output = nil
    guard try LocalStateIO.regularFileSize(destination).map(Int64.init) == size else {
      throw PromptArtifactDownloadError.invalidFile
    }
  }

  private func get(_ url: URL) -> URLRequest {
    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.httpShouldHandleCookies = false
    request.setValue("DesignerNotch-LocalModels/0.8", forHTTPHeaderField: "User-Agent")
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    if rangeStart > 0 { request.setValue("bytes=\(rangeStart)-", forHTTPHeaderField: "Range") }
    return request
  }

  private func request(_ url: URL, protocolClass: URLProtocol.Type?) async throws {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        self.continuation = continuation
        self.failure = nil
        let config = URLSessionConfiguration.ephemeral
        if let protocolClass { config.protocolClasses = [protocolClass] }
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 90
        config.timeoutIntervalForResource = 7200
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        let task = session.dataTask(with: get(url))
        lock.lock()
        self.task = task
        let cancelled = self.cancelled
        lock.unlock()
        if cancelled { task.cancel() } else { task.resume() }
      }
    } onCancel: {
      self.lock.lock()
      self.cancelled = true
      let task = self.task
      self.lock.unlock()
      task?.cancel()
    }
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    guard let url = request.url, PromptDownloadPolicy.trusted(url), request.httpMethod == "GET"
    else {
      failure = PromptArtifactDownloadError.untrustedSource
      completionHandler(nil)
      return
    }
    completionHandler(get(url))
  }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    do {
      if let failure { throw failure }
      guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
      guard let url = http.url, PromptDownloadPolicy.trusted(url) else {
        throw PromptArtifactDownloadError.untrustedSource
      }
      let range = http.value(forHTTPHeaderField: "Content-Range")?.lowercased()
      let encoding = http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased()
      let identity = encoding == nil || encoding == "identity"
      if http.statusCode == 206, rangeStart > 0 {
        guard identity, range == "bytes \(rangeStart)-\(expected - 1)/\(expected)",
          let output, try output.offset() == UInt64(rangeStart)
        else { throw PromptArtifactDownloadError.invalidFile }
        if let length = http.value(forHTTPHeaderField: "Content-Length"), Int64(length) != expected - rangeStart {
          throw PromptArtifactDownloadError.invalidFile
        }
        recovery?(.resumed)
        completionHandler(.allow)
        return
      }
      guard http.statusCode == 200 else { throw PromptArtifactDownloadError.httpStatus(http.statusCode) }
      guard range == nil, let destination else { throw PromptArtifactDownloadError.invalidFile }
      canResume = identity
      if let output {
        // A server that ignores Range sent a complete new body. Never append
        // it to the prefix, and never reopen or truncate an arbitrary path.
        guard retry > 0 else { throw PromptArtifactDownloadError.invalidFile }
        try output.truncate(atOffset: 0)
        try output.seek(toOffset: 0)
        received = 0
        recovery?(.restarted)
        completionHandler(.allow)
        return
      }
      try LocalStateIO.ensureDirectory(destination.deletingLastPathComponent(), create: false)
      let fd = Darwin.open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
      guard fd >= 0 else {
        switch errno {
        case EEXIST: throw CocoaError(.fileWriteFileExists)
        case ENOSPC, EDQUOT: throw CocoaError(.fileWriteOutOfSpace)
        default: throw CocoaError(.fileWriteNoPermission)
        }
      }
      output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      if retry > 0 { recovery?(.restarted) }
      completionHandler(.allow)
    } catch {
      failure = error
      completionHandler(.cancel)
    }
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    guard failure == nil else { return }
    do {
      guard let output, Int64(data.count) <= expected - received else {
        throw PromptArtifactDownloadError.invalidFile
      }
      try output.write(contentsOf: data)
      received += Int64(data.count)
      let now = ProcessInfo.processInfo.systemUptime
      if now - lastProgressUptime >= 0.1 || received == expected {
        lastProgressUptime = now
        progress?(received)
      }
    } catch {
      failure = error
      dataTask.cancel()
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    let done = continuation
    continuation = nil
    lock.lock()
    self.task = nil
    let wasCancelled = cancelled
    lock.unlock()
    session.finishTasksAndInvalidate()
    if wasCancelled {
      done?.resume(throwing: CancellationError())
    } else if let issue = failure ?? error {
      done?.resume(throwing: issue)
    } else {
      done?.resume()
    }
  }
}
