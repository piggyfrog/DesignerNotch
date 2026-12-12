import Foundation
import IslandCore

/// One GET download to a staging file. No credentials, cookies, request body, or image data.
final class PromptArtifactDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
  private let lock = NSLock()
  private var task: URLSessionDownloadTask?
  private var cancelled = false
  private var session: URLSession?
  private var continuation: CheckedContinuation<Void, Error>?
  private var failure: Error?
  private var destination: URL?
  private var expected: Int64 = 0
  private var lastProgressUptime: TimeInterval = 0
  private var progress: (@Sendable (Int64) -> Void)?
  func download(
    from url: URL, to destination: URL, size: Int64, progress: @escaping @Sendable (Int64) -> Void
  ) async throws {
    guard PromptDownloadPolicy.trusted(url) else { throw CocoaError(.fileReadUnsupportedScheme) }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        self.continuation = continuation
        self.destination = destination
        self.expected = size
        self.progress = progress
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 90
        config.timeoutIntervalForResource = 1800
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        self.session = session
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("DesignerNotch-LocalModels/0.8", forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: request)
        lock.lock()
        self.task = task
        let cancelled = self.cancelled
        lock.unlock()
        task.resume()
        if cancelled { task.cancel() }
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
      failure = CocoaError(.fileReadUnsupportedScheme)
      completionHandler(nil)
      return
    }
    completionHandler(request)
  }
  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
  ) {
    if totalBytesWritten > expected {
      failure = CocoaError(.fileReadTooLarge)
      downloadTask.cancel()
      return
    }
    let now = ProcessInfo.processInfo.systemUptime
    if now - lastProgressUptime >= 0.1 || totalBytesWritten == expected {
      lastProgressUptime = now
      progress?(totalBytesWritten)
    }
  }
  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo location: URL
  ) {
    do {
      guard failure == nil, (downloadTask.response as? HTTPURLResponse)?.statusCode == 200,
        let destination,
        try LocalStateIO.regularFileSize(location).map(Int64.init) == expected
      else { throw failure ?? CocoaError(.fileReadCorruptFile) }
      guard try !LocalStateIO.itemExists(destination) else {
        throw CocoaError(.fileWriteFileExists)
      }
      try FileManager.default.moveItem(at: location, to: destination)
    } catch { failure = error }
  }
  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    let done = continuation
    continuation = nil
    lock.lock()
    self.task = nil
    let wasCancelled = cancelled
    lock.unlock()
    self.session = nil
    progress = nil
    session.finishTasksAndInvalidate()
    if wasCancelled {
      done?.resume(throwing: CancellationError())
    } else if let error = failure ?? error {
      done?.resume(throwing: error)
    } else {
      done?.resume()
    }
  }
}
