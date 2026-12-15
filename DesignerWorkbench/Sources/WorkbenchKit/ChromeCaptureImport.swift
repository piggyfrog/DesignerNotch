import Foundation
import IslandCore

@MainActor final class ChromeCaptureImport {
  private let model: WorkbenchModel
  private let inbox: ChromeCaptureInbox
  private let folders: InspirationFolders?
  private let prompts: ImagePromptCoordinator?
  private var observer: (any NSObjectProtocol)?
  private var task: Task<Void, Never>?

  init(model: WorkbenchModel, folders: InspirationFolders? = nil, prompts: ImagePromptCoordinator? = nil) {
    self.model = model
    self.folders = folders
    self.prompts = prompts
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
            try job.complete(.init(ok: true, title: saved.item.title, warning: saved.warning))
          } catch {
            try? job.complete(.failure(error))
          }
          if Task.isCancelled { return }
        }
        if !handledRequest { return }
      }
    }
  }

  private func save(_ request: ChromeCaptureRequest, job: ChromeCaptureJob)
    async throws -> (item: ShelfItem, warning: String?)
  {
    guard model.mayWrite else { throw CocoaError(.fileWriteNoPermission) }
    let destination: InspirationFolder?
    if request.kind == .image, let id = request.folderID {
      guard let folders, folders.canEdit, let selected = folders.folder(id) else {
        throw ChromeCaptureSaveFailure(message: "文件夹已变更。请重新选择图片文件夹。")
      }
      destination = selected
    } else { destination = nil }
    let tags = request.kind == .image ? try checkedTags(request.tags ?? []) : []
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
          origin: .web, sourceURL: request.sourceURL, originalImageURL: request.kind == .image ? request.source : nil)?.item
        if result == nil {
          failure = ChromeCaptureSaveFailure(message: model.error ?? "无法保存到灵感库。")
        }
      }
      try? FileManager.default.removeItem(at: file)
    } catch {
      model.completeImport(generation) {}
      throw error
    }
    if let result {
      let organizingWarning = applyOrganizing(to: result, destination: destination, tags: tags)
      guard request.kind == .image, request.pinAfterNotchDrop == true else {
        return (result, organizingWarning)
      }
      let previous = model.error
      defer { model.error = previous }
      guard model.pin(result) else {
        return (result, [organizingWarning, "图片已保存，固定失败。"].compactMap { $0 }.joined(separator: " "))
      }
      return (result, organizingWarning)
    }
    throw failure ?? ChromeCaptureError.stale
  }

  private func checkedTags(_ tags: [String]) throws -> [String] {
    guard tags.count <= 12,
      tags.allSatisfy({ PinnedImageDescriptionStore.manualTag($0) != nil }),
      tags.isEmpty || prompts?.mayEditTags == true
    else { throw ChromeCaptureSaveFailure(message: "请填写可用的简短图片标签。") }
    return tags.compactMap(PinnedImageDescriptionStore.manualTag)
  }

  private func applyOrganizing(to item: ShelfItem, destination: InspirationFolder?, tags: [String]) -> String? {
    var notSaved: [String] = []
    if let destination {
      do { try folders?.move([item.id], into: destination) }
      catch { notSaved.append("文件夹") }
    }
    if !tags.isEmpty, let prompts {
      let previous = prompts.imageTags[item.id]
      var combined = previous ?? []
      for tag in tags where !combined.contains(where: {
        $0.compare(tag, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
      }) { combined.append(tag) }
      do {
        guard combined.count <= PinnedImageDescriptionStore.maximumTags else {
          throw ChromeCaptureSaveFailure(message: "标签数量已达上限。")
        }
        if combined != previous { try prompts.saveEditedTags(combined, for: item.id, expected: previous) }
      } catch { notSaved.append("标签") }
    }
    return notSaved.isEmpty ? nil : "素材已保存，未能更新" + notSaved.joined(separator: "和") + "。"
  }

  private func preparedFile(_ request: ChromeCaptureRequest, job: ChromeCaptureJob) async throws -> URL {
    if let declared = request.byteCount {
      guard declared > 0, declared <= ChromeCaptureInbox.maximumBytes,
        try LocalStateIO.regularFileSize(job.payload) == declared
      else { throw ChromeCaptureError.protocolError }
      if let audioSize = request.audioByteCount {
        guard request.kind == .video, audioSize > 0, audioSize < declared
        else { throw ChromeCaptureError.protocolError }
        return try await ChromeCaptureTracks.assemble(job, videoBytes: declared - audioSize, audioBytes: audioSize)
      }
      switch request.kind {
      case .image:
        return try WebImageDownload.validate(job.payload, in: job.directory)
      case .video:
        let name = (request.title ?? "") as NSString
        return try await WebVideoDownload.validate(job.payload, in: job.directory,
          mime: request.mime, extensionHint: name.pathExtension)
      }
    }
    guard request.audioByteCount == nil, let direct = request.source.flatMap(ShelfImageOrigin.webURL)
    else { throw ChromeCaptureError.unsupported }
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
