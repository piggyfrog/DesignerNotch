import AppKit
import ImageIO
import IslandCore
import UniformTypeIdentifiers

struct ImageSaveReceipt: Identifiable {
  let id = UUID()
  let itemID: UUID
  let wasDuplicate: Bool

  init(result: ShelfImportResult) {
    itemID = result.item.id
    wasDuplicate = result.wasDuplicate
  }
}

private enum ImageCollectionError: LocalizedError {
  case noImage, invalidURL, couldNotDownload, tooLarge

  var errorDescription: String? {
    switch self {
    case .noImage: "无法读取图片。"
    case .invalidURL: "请输入有效的 http 或 https 图片网址。"
    case .couldNotDownload: "图片下载失败。请检查网址。"
    case .tooLarge: "图片超过 100 MB。"
    }
  }
}

extension WorkbenchModel {
  func pasteIntoInspiration(from board: NSPasteboard = .general) {
    do {
      guard mayWrite else { throw CocoaError(.fileWriteNoPermission) }
      switch try ClipboardReader.read(board) {
      case .files(let files):
        let images = files.filter { ThumbnailLoader.supportedExtensions.contains($0.pathExtension.lowercased()) }
        guard !images.isEmpty else { throw ImageCollectionError.noImage }
        for image in images { _ = saveImportedFile(image, origin: .clipboard) }
      case .image(let data):
        let folder = try Self.createImageImportFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Clipboard.png")
        try data.write(to: file)
        let title = "剪贴板图片 " + Self.imageImportTimestamp() + ".png"
        _ = saveImportedFile(file, title: title, origin: .clipboard)
      case .text(let text):
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          ShelfImageOrigin.webURL(url) != nil
        else { throw ImageCollectionError.noImage }
        saveWebImage(url)
      }
    } catch {
      self.error = error.localizedDescription
    }
  }

  func saveWebImage(_ address: URL) {
    guard mayWrite, webImageImports.isEmpty, canBeginImports(count: 1) else { return }
    guard let url = ShelfImageOrigin.webURL(address) else {
      error = ImageCollectionError.invalidURL.localizedDescription
      return
    }
    let generation = beginImports(count: 1)
    scheduleWebImage(url, generation: generation)
  }

  func saveDroppedWebImage(
    _ source: URL, fallback: URL?, pinImages: Bool, generation: UUID
  ) {
    scheduleWebImage(source, generation: generation, pinImages: pinImages,
      fromDrop: true, fallback: fallback)
  }

  private func scheduleWebImage(
    _ url: URL, generation: UUID, pinImages: Bool = false, fromDrop: Bool = false,
    fallback: URL? = nil
  ) {
    let predecessor = latestWebImageImport.flatMap { webImageImports[$0] }
    let id = UUID()
    latestWebImageImport = id
    webImageImports[id] = Task { @MainActor [weak self] in
      await predecessor?.value
      guard let self else { return }
      defer {
        self.webImageImports[id] = nil
        if self.latestWebImageImport == id { self.latestWebImageImport = nil }
      }
      do {
        try Task.checkCancellation()
        guard self.mayWrite else { throw CocoaError(.fileWriteNoPermission) }
        let folder = try Self.createImageImportFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try await WebImageDownload.save(url, in: folder)
        try Task.checkCancellation()
        self.completeImport(generation) {
          let name = url.lastPathComponent
          let title = ThumbnailLoader.supportedExtensions.contains(url.pathExtension.lowercased())
            ? name : "网页图片 " + Self.imageImportTimestamp() + "." + file.pathExtension
          if fromDrop {
            if !self.importDroppedFile(file, title: title, pinImage: pinImages, sourceURL: url) {
              _ = self.retainFailedTransfer(file, title: title)
            }
          } else {
            _ = self.saveImportedFile(file, title: title, origin: .web, sourceURL: url)
          }
        }
      } catch {
        self.completeImport(generation) {
          guard !Task.isCancelled else { return }
          if let fallback, self.addText(fallback.absoluteString) {
            self.shelfNotice = "图片下载失败。已保存链接。"
          } else {
            self.error = error.localizedDescription
          }
        }
      }
    }
  }

  private static func createImageImportFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("designer-notch-collect-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    return folder
  }

  private static func imageImportTimestamp() -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
    return formatter.string(from: Date())
  }
}

private enum WebImageDownload {
  private static let maximumBytes = 100_000_000

  static func save(_ url: URL, in folder: URL) async throws -> URL {
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.httpShouldSetCookies = false
    config.urlCredentialStorage = nil
    config.urlCache = nil
    config.timeoutIntervalForRequest = 20
    config.timeoutIntervalForResource = 90
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: url)
    request.setValue("image/*", forHTTPHeaderField: "Accept")
    let (bytes, response) = try await session.bytes(for: request, delegate: ImageRedirectPolicy())
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
      http.url.flatMap(ShelfImageOrigin.webURL) != nil
    else { throw ImageCollectionError.couldNotDownload }
    guard response.expectedContentLength <= maximumBytes else { throw ImageCollectionError.tooLarge }

    let partial = folder.appendingPathComponent("download")
    guard FileManager.default.createFile(atPath: partial.path, contents: nil)
    else { throw CocoaError(.fileWriteUnknown) }
    try await write(bytes, to: partial)
    try Task.checkCancellation()

    guard let source = CGImageSourceCreateWithURL(
      partial as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
      CGImageSourceGetStatus(source) == .statusComplete,
      let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
      let suffix = type.preferredFilenameExtension,
      ThumbnailLoader.supportedExtensions.contains(suffix.lowercased())
    else { throw ImageCollectionError.noImage }
    let image = folder.appendingPathComponent("WebImage." + suffix)
    try FileManager.default.moveItem(at: partial, to: image)
    guard ThumbnailLoader.metadata(image) != nil else { throw ImageCollectionError.noImage }
    return image
  }

  private static func write(_ bytes: URLSession.AsyncBytes, to partial: URL) async throws {
    let file = try FileHandle(forWritingTo: partial)
    defer { try? file.close() }
    var chunk = Data()
    chunk.reserveCapacity(65_536)
    var count = 0
    for try await byte in bytes {
      count += 1
      guard count <= maximumBytes else { throw ImageCollectionError.tooLarge }
      chunk.append(byte)
      if chunk.count == 65_536 {
        try Task.checkCancellation()
        try file.write(contentsOf: chunk)
        chunk.removeAll(keepingCapacity: true)
      }
    }
    try file.write(contentsOf: chunk)
  }
}

private final class ImageRedirectPolicy: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    guard let url = request.url.flatMap(ShelfImageOrigin.webURL), request.httpMethod == "GET",
      response.url?.scheme?.lowercased() != "https" || url.scheme?.lowercased() == "https"
    else { completionHandler(nil); return }
    completionHandler(request)
  }
}
