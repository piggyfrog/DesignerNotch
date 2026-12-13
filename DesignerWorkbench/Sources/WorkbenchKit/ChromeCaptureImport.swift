import Foundation
import IslandCore

@MainActor final class ChromeCaptureImport {
  private let model: WorkbenchModel
  private let inbox: ChromeCaptureInbox
  private var observer: (any NSObjectProtocol)?
  private var task: Task<Void, Never>?

  init(model: WorkbenchModel) {
    self.model = model
    inbox = ChromeCaptureInbox(root: model.root)
  }

  func start() {
    guard observer == nil, model.mayWrite else { return }
    observer = DistributedNotificationCenter.default().addObserver(
      forName: ChromeCaptureInbox.notification, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in self?.drain() }
    }
    drain()
  }

  func stop() {
    if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
    observer = nil
    task?.cancel()
  }

  private func drain() {
    guard task == nil else { return }
    task = Task { @MainActor in
      defer { task = nil }
      while !Task.isCancelled {
        var handledRequest = false
        for job in inbox.jobs() {
          do {
            guard let request = try job.nextRequest() else { continue }
            handledRequest = true
            let saved = try await save(request, job: job)
            try job.complete(.init(ok: true, title: saved.title))
          } catch {
            try? job.complete(.failure(error))
          }
          if Task.isCancelled { return }
        }
        if !handledRequest { return }
      }
    }
  }

  private func save(_ request: ChromeCaptureRequest, job: ChromeCaptureJob) async throws -> ShelfItem {
    guard model.mayWrite else { throw CocoaError(.fileWriteNoPermission) }
    guard model.canBeginImports(count: 1) else { throw ChromeCaptureError.busy }
    let generation = model.beginImports(count: 1)
    let cancellation = model.importCancellation
    var result: ShelfItem?
    var failure: (any Error)?
    defer { try? FileManager.default.removeItem(at: job.payload) }
    do {
      let file = try await preparedFile(request, job: job)
      try Task.checkCancellation()
      guard !cancellation.isCancelled else { throw ChromeCaptureError.stale }
      model.completeImport(generation) {
        let previous = model.error
        defer { model.error = previous }
        let title = displayName(request, as: file.pathExtension)
        result = model.saveImportedFile(file, title: title, revealShelf: false,
          origin: .web, sourceURL: request.sourceURL)?.item
        if result == nil {
          failure = ChromeCaptureSaveFailure(message: model.error ?? "无法保存到灵感库。")
        }
      }
      try? FileManager.default.removeItem(at: file)
    } catch {
      model.completeImport(generation) {}
      throw error
    }
    if let result { return result }
    throw failure ?? ChromeCaptureError.stale
  }

  private func preparedFile(_ request: ChromeCaptureRequest, job: ChromeCaptureJob) async throws -> URL {
    if let declared = request.byteCount {
      guard declared > 0, declared <= ChromeCaptureInbox.maximumBytes,
        try LocalStateIO.regularFileSize(job.payload) == declared
      else { throw ChromeCaptureError.protocolError }
      switch request.kind {
      case .image:
        return try WebImageDownload.validate(job.payload, in: job.directory)
      case .video:
        let name = (request.title ?? "") as NSString
        return try await WebVideoDownload.validate(job.payload, in: job.directory,
          mime: request.mime, extensionHint: name.pathExtension)
      }
    }
    guard let direct = request.source.flatMap(ShelfImageOrigin.webURL) else { throw ChromeCaptureError.unsupported }
    switch request.kind {
    case .image: return try await WebImageDownload.save(direct, in: job.directory)
    case .video: return try await WebVideoDownload.save(direct, in: job.directory)
    }
  }

  private func displayName(_ request: ChromeCaptureRequest, as suffix: String) -> String {
    let title = (request.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: "/", with: "-")
    let urlName = request.source?.lastPathComponent ?? ""
    let original = title.isEmpty ? urlName : title
    let path = original as NSString
    let extensionName = path.pathExtension.lowercased()
    let known = ThumbnailLoader.supportedExtensions.contains(extensionName) || ["mp4", "mov", "m4v"].contains(extensionName)
    let stem = known ? path.deletingPathExtension : original
    let fallback = request.kind == .image ? "网页图片" : "网页视频"
    return String((stem.isEmpty ? fallback : stem).prefix(144)) + "." + suffix
  }
}

private struct ChromeCaptureSaveFailure: LocalizedError {
  let message: String
  var errorDescription: String? { message }
}
