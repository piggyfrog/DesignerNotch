import AppKit
import IslandCore
import UniformTypeIdentifiers

@MainActor enum WorkbenchDropReceiver {
  /// Request all explicit URLs during the drop callback, then preserve the
  /// source's order even when the last provider replies first. A missing URL
  /// is settled by its own error or browser fallback, outside this batch.
  @MainActor private final class OrderedFileURLs {
    private var remaining: Int
    private var files: [URL?]

    init(count: Int) {
      remaining = count
      files = Array(repeating: nil, count: count)
    }

    func received(_ url: URL?, at index: Int) -> [URL]? {
      files[index] = url
      remaining -= 1
      return remaining == 0 ? files.compactMap { $0 } : nil
    }
  }

  static let types = [
    UTType.fileURL.identifier, UTType.image.identifier, UTType.url.identifier,
    UTType.html.identifier, UTType.utf8PlainText.identifier, InspirationFolders.dragType,
  ]
  static func accept(
    _ providers: [NSItemProvider], model: WorkbenchModel, pinImages: Bool = false, imagesOnly: Bool = false
  ) -> Bool {
    guard model.mayWrite else {
      model.error = "灵感库为只读。"
      return false
    }
    if let library = providers.first(where: { $0.hasItemConformingToTypeIdentifier(InspirationFolders.dragType) }) {
      guard pinImages, providers.count == 1,
        !library.hasItemConformingToTypeIdentifier(PinnedImageDrag.typeIdentifier) else { return false }
      return model.libraryDragSource?.pinDrag(library) == true
    }
    let accepted = providers.filter { provider in
      !provider.hasItemConformingToTypeIdentifier(PinnedImageDrag.typeIdentifier)
        && types.contains { provider.hasItemConformingToTypeIdentifier($0) }
    }
    guard !accepted.isEmpty else { return false }
    if let reason = model.importLimitReason(count: accepted.count) {
      model.error = reason
      return false
    }
    let generation = model.beginImports(count: accepted.count)
    let cancellation = model.importCancellation
    let files = accepted.allSatisfy {
      $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        && !$0.hasItemConformingToTypeIdentifier(UTType.html.identifier)
    } ? OrderedFileURLs(count: accepted.count) : nil
    for (index, provider) in accepted.enumerated() {
      if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
        let browserFallback: @MainActor @Sendable () -> Void = {
          if provider.hasItemConformingToTypeIdentifier(UTType.html.identifier)
            || provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            receiveBrowserDrop(provider, model: model, generation: generation,
              cancellation: cancellation, pinImages: pinImages, imagesOnly: imagesOnly, imageFailed: true)
          } else {
            model.completeImport(generation) { model.error = "无法读取拖入的文件。" }
          }
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { value, _ in
          let url = decodedURL(value)
          Task { @MainActor in
            guard !cancellation.isCancelled else { return }
            var local: URL?
            defer {
              if let batch = files?.received(local, at: index), !cancellation.isCancelled {
                model.selectedFiles.enqueueReservedDrop(batch, model: model, pinImages: pinImages, generation: generation)
              }
            }
            guard let url, url.isFileURL else {
              browserFallback()
              return
            }
            if imagesOnly && !ThumbnailLoader.supportedExtensions.contains(url.pathExtension.lowercased()) {
              model.completeImport(generation) { model.error = "图钉栏仅支持图片。" }
            } else if files != nil && (url.host?.isEmpty != false || url.host == "localhost") {
              local = url
            } else {
              model.completeImport(generation) { model.importDroppedFile(url, pinImage: pinImages) }
            }
          }
        }
      } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
        let imageTypes = provider.registeredTypeIdentifiers.compactMap { UTType($0) }.filter {
          $0.conforms(to: .image)
        }
        let type =
          imageTypes.first(where: { $0.preferredFilenameExtension != nil }) ?? imageTypes.first
          ?? .image
        let proposedSuffix = type.preferredFilenameExtension ?? "png"
        let suffix =
          proposedSuffix.range(of: "^[A-Za-z0-9]{1,16}$", options: .regularExpression) != nil
          ? proposedSuffix : "img"
        var basename =
          provider.suggestedName.map {
            String($0.prefix(120)).replacingOccurrences(of: "/", with: "-")
          } ?? "拖入图片"
        if UTType(filenameExtension: (basename as NSString).pathExtension)?.conforms(to: .image)
          == true
        {
          basename = (basename as NSString).deletingPathExtension
        }
        let title = basename + "." + suffix
        // Keep the AppKit provider on the main actor; background staging captures only this closure.
        let fallback: @MainActor @Sendable () -> Void = {
          receiveBrowserDrop(provider, model: model, generation: generation,
            cancellation: cancellation, pinImages: pinImages, imagesOnly: imagesOnly, imageFailed: true)
        }
        let completeImage: @MainActor @Sendable (URL) -> Void = { transfer in
          finishImageTransfer(transfer, title: title, pinImages: pinImages,
            provider: provider, model: model, generation: generation)
        }
        provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
          // The provider's temporary file disappears after this callback. Stage a COPY first.
          guard !cancellation.isCancelled else { return }
          guard ImageTransferStage.acquire(cancellation) else { return }
          defer { ImageTransferStage.slots.signal() }
          guard !cancellation.isCancelled else { return }
          guard let url, error == nil else {
            Task { @MainActor in fallback() }
            return
          }
          let transfer = FileManager.default.temporaryDirectory.appendingPathComponent(
            "designer-island-drop-\(UUID().uuidString).\(suffix)")
          do {
            let properties = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard properties.isRegularFile == true, let size = properties.fileSize,
              size <= 100_000_000
            else { throw CocoaError(.fileReadTooLarge) }
            try FileManager.default.copyItem(at: url, to: transfer)
            guard !cancellation.isCancelled else {
              try? FileManager.default.removeItem(at: transfer)
              return
            }
            Task { @MainActor in completeImage(transfer) }
          } catch {
            try? FileManager.default.removeItem(at: transfer)
            Task { @MainActor in fallback() }
          }
        }
      } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier)
        || provider.hasItemConformingToTypeIdentifier(UTType.html.identifier) {
        receiveBrowserDrop(provider, model: model, generation: generation,
          cancellation: cancellation, pinImages: pinImages, imagesOnly: imagesOnly)
      } else {
        receiveText(provider, model: model, generation: generation, imagesOnly: imagesOnly)
      }
    }
    return !accepted.isEmpty
  }

  private static func finishImageTransfer(
    _ transfer: URL, title: String, pinImages: Bool, provider: NSItemProvider,
    model: WorkbenchModel, generation: UUID
  ) {
    readBrowserMetadata(provider) { metadata in
      defer { try? FileManager.default.removeItem(at: transfer) }
      model.completeImport(generation) {
        let sourceURL = metadata.link ?? metadata.image
        if !model.importDroppedFile(transfer, title: title, pinImage: pinImages, sourceURL: sourceURL, originalImageURL: metadata.image) {
          _ = model.retainFailedTransfer(transfer, title: title)
        }
      }
    }
  }

  private static func receiveBrowserDrop(
    _ provider: NSItemProvider, model: WorkbenchModel, generation: UUID,
    cancellation: ImportCancellation, pinImages: Bool, imagesOnly: Bool, imageFailed: Bool = false
  ) {
    let hasText = provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier)
    let textFallback: @MainActor @Sendable () -> Void = {
      receiveText(provider, model: model, generation: generation, imagesOnly: imagesOnly)
    }
    readBrowserMetadata(provider) { metadata in
      guard !cancellation.isCancelled else { return }
      if let image = metadata.downloadableImage {
        model.saveDroppedWebImage(image, fallback: imagesOnly ? nil : metadata.link,
          pinImages: pinImages, generation: generation)
      } else if !imagesOnly, let link = metadata.link {
        model.completeImport(generation) {
          if model.addText(link.absoluteString) {
            model.shelfNotice = imageFailed
              ? "图片读取失败。已保存链接。"
              : "已保存网页链接。"
          }
        }
      } else if !imagesOnly, !imageFailed, hasText {
        textFallback()
      } else {
        model.completeImport(generation) {
          model.error = "拖入内容未包含可保存的图片。"
        }
      }
    }
  }

  private static func receiveText(
    _ provider: NSItemProvider, model: WorkbenchModel, generation: UUID, imagesOnly: Bool
  ) {
    guard !imagesOnly else {
      model.completeImport(generation) { model.error = "图钉栏仅支持图片。" }
      return
    }
    provider.loadItem(forTypeIdentifier: UTType.utf8PlainText.identifier, options: nil) { value, _ in
      let oversized = (value as? Data).map { $0.count > 100_000 }
        ?? (value as? String).map { $0.utf8.count > 100_000 } ?? false
      let text = oversized ? nil : (value as? String) ?? (value as? Data).flatMap {
        String(data: $0, encoding: .utf8)
      }
      Task { @MainActor in
        model.completeImport(generation) {
          if let text {
            model.addText(text)
            model.selectedTab = 1
          } else {
            model.error = oversized ? "文字超过 100 KB。" : "无法读取拖入的文字。"
          }
        }
      }
    }
  }

  private static func readBrowserMetadata(
    _ provider: NSItemProvider, completion: @escaping @MainActor @Sendable (BrowserDropMetadata) -> Void
  ) {
    let hasLink = provider.hasItemConformingToTypeIdentifier(UTType.url.identifier)
    let hasHTML = provider.hasItemConformingToTypeIdentifier(UTType.html.identifier)
    var remaining = (hasLink ? 1 : 0) + (hasHTML ? 1 : 0)
    guard remaining > 0 else { completion(BrowserDropMetadata()); return }
    var result = BrowserDropMetadata()
    var finished = false
    let finish: @MainActor @Sendable () -> Void = {
      guard !finished else { return }
      finished = true
      completion(result)
    }
    let timeout = Task { @MainActor in
      do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
      finish()
    }
    let received: @MainActor @Sendable (URL?, Bool) -> Void = { value, isImage in
      guard !finished else { return }
      if isImage { result.image = value } else { result.link = value }
      remaining -= 1
      if remaining == 0 {
        timeout.cancel()
        finish()
      }
    }
    if hasLink {
      provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { value, error in
        let link = error == nil ? decodedURL(value).flatMap(ShelfImageOrigin.webURL) : nil
        Task { @MainActor in received(link, false) }
      }
    }
    if hasHTML {
      provider.loadDataRepresentation(forTypeIdentifier: UTType.html.identifier) { data, error in
        let image = error == nil ? data.flatMap(BrowserImageDrop.source) : nil
        Task { @MainActor in received(image, true) }
      }
    }
  }

  /// Metadata only: never fetches the advertised remote URL.
  nonisolated static func decodedURL(_ value: NSSecureCoding?) -> URL? {
    if let url = value as? URL { return url.absoluteString.utf8.count <= 16_384 ? url : nil }
    if let data = value as? Data, data.count <= 16_384 {
      return URL(dataRepresentation: data, relativeTo: nil)
    }
    if let text = value as? String, text.utf8.count <= 16_384 { return URL(string: text) }
    return nil
  }
}
