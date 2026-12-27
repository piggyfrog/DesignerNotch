import Foundation
import ImageIO
import IslandCore
import UniformTypeIdentifiers

enum ImageStorageMode: String, Codable, CaseIterable {
  case local, smart, online

  var title: String {
    switch self {
    case .local: "本地保存"
    case .smart: "智能收藏"
    case .online: "优先在线"
    }
  }

  func accepts(_ original: OnlineImage, thumbnailBytes: Int) -> Bool {
    guard original.valid, thumbnailBytes > 0, thumbnailBytes < original.bytes else { return false }
    switch self {
    case .local: return false
    case .smart: return original.bytes - thumbnailBytes >= 256_000 && thumbnailBytes <= original.bytes / 2
    case .online: return true
    }
  }
}

enum OnlineImageFailure: LocalizedError {
  case changed, unavailable, invalid
  var errorDescription: String? {
    switch self {
    case .changed: "原图内容已变化，已保留收藏时的缩略图。"
    case .unavailable: "无法取回原图，请检查网络或打开来源网页。"
    case .invalid: "图片不适合在线收藏，已保留本地原图。"
    }
  }
}

/// This cache owns only derived previews. The catalog thumbnail is never evicted.
actor OnlineImagePipeline {
  typealias Fetch = @Sendable (URL, Int) async throws -> Data
  struct Prepared: Sendable {
    let original: OnlineImage
    let thumbnail: Data
    let suffix: String
  }
  static let cacheFolder = "OnlineImagePreviews"
  private let cache: URL
  private let budget: Int
  private let fetch: Fetch
  private var lastSweep: Date?

  init(root: URL, budget: Int = 2_000_000_000, fetch: @escaping Fetch = download) {
    cache = root.appendingPathComponent(Self.cacheFolder, isDirectory: true)
    self.budget = max(0, budget)
    self.fetch = fetch
  }

  static func download(_ url: URL, maximumBytes: Int) async throws -> Data {
    guard OnlineImage.reusableURL(url) != nil else { throw OnlineImageFailure.invalid }
    let directory = try workspace()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("response")
    let response = try await WebMediaDownload.save(url, accepting: "image/*", to: file,
      maximumBytes: maximumBytes, allowRedirects: false)
    guard isPublicResponse(response, expectedURL: url),
      let data = try LocalStateIO.readIfPresent(file, maxBytes: maximumBytes)
    else { throw OnlineImageFailure.unavailable }
    return data
  }

  static func isPublicResponse(_ response: HTTPURLResponse, expectedURL: URL) -> Bool {
    guard response.statusCode == 200, response.url == expectedURL,
      response.mimeType?.lowercased().hasPrefix("image/") == true else { return false }
    let directives = response.value(forHTTPHeaderField: "Cache-Control")?.lowercased() ?? ""
    let vary = response.value(forHTTPHeaderField: "Vary")?.lowercased() ?? ""
    return !directives.contains("private") && !directives.contains("no-store")
      && !vary.contains("cookie") && !vary.contains("authorization")
  }

  static func workspace() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("notch-image-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    return dir
  }

  func originalData(_ original: OnlineImage, at url: URL) async throws -> Data {
    guard original.valid, OnlineImage.reusableURL(url) != nil else { throw OnlineImageFailure.invalid }
    try Task.checkCancellation()
    let data: Data
    do { data = try await fetch(url, original.bytes) }
    catch { try Task.checkCancellation(); throw OnlineImageFailure.unavailable }
    try Task.checkCancellation()
    guard original.matches(data) else { throw OnlineImageFailure.changed }
    return data
  }

  func prepare(_ file: URL, url: URL, mode: ImageStorageMode) async throws -> Prepared {
    guard mode != .local, OnlineImage.reusableURL(url) != nil,
      let size = try LocalStateIO.regularFileSize(file), size <= 100_000_000,
      mode != .smart || size >= 256_000,
      let metadata = ThumbnailLoader.metadata(file),
      let bytes = try LocalStateIO.readIfPresent(file, maxBytes: size),
      let source = CGImageSourceCreateWithData(bytes as CFData, nil), CGImageSourceGetCount(source) == 1,
      CGImageSourceGetStatus(source) == .statusComplete,
      let type = CGImageSourceGetType(source), let ext = UTType(type as String)?.preferredFilenameExtension,
      UTType(filenameExtension: file.pathExtension) == UTType(filenameExtension: ext)
    else { throw OnlineImageFailure.invalid }
    let original = OnlineImage(data: bytes, width: Int(metadata.pixelWidth), height: Int(metadata.pixelHeight),
      fileExtension: file.pathExtension)
    let (thumbnail, suffix) = try Self.render(source, pixels: 400)
    guard mode.accepts(original, thumbnailBytes: thumbnail.count) else { throw OnlineImageFailure.invalid }
    _ = try await originalData(original, at: url)
    return Prepared(original: original, thumbnail: thumbnail, suffix: suffix)
  }

  private static func render(_ source: CGImageSource, pixels: Int) throws -> (Data, String) {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: pixels, kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { throw OnlineImageFailure.invalid }
    let opaque = [CGImageAlphaInfo.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
    let buffer = NSMutableData()
    let type: UTType = opaque ? .jpeg : .png
    guard let writer = CGImageDestinationCreateWithData(buffer, type.identifier as CFString, 1, nil)
    else { throw OnlineImageFailure.invalid }
    CGImageDestinationAddImage(writer, image,
      [kCGImageDestinationLossyCompressionQuality: pixels == 400 ? 0.78 : 0.88] as CFDictionary)
    guard CGImageDestinationFinalize(writer),
      let check = CGImageSourceCreateWithData(buffer, nil),
      CGImageSourceGetStatus(check) == .statusComplete,
      CGImageSourceCreateImageAtIndex(check, 0, nil) != nil else { throw OnlineImageFailure.invalid }
    return (buffer as Data, opaque ? "jpg" : "png")
  }

  func preview(_ item: ShelfItem) async throws -> CGImage {
    guard let original = item.onlineImage, original.valid, let url = item.originalImageURL
    else { throw OnlineImageFailure.invalid }
    let file = cache.appendingPathComponent(original.sha256 + ".preview")
    if LocalStateIO.isPlainDirectoryOrMissing(cache) {
      if lastSweep.map({ Date().timeIntervalSince($0) > 86400 }) ?? true { try? trim(reserving: 0) }
      if let data = try? LocalStateIO.readIfPresent(file, maxBytes: 10_000_000),
        let image = Self.decodePreview(data) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return image
      }
    }
    let bytes = try await originalData(original, at: url)
    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { throw OnlineImageFailure.invalid }
    let (data, _) = try Self.render(source, pixels: 1280)
    guard let image = Self.decodePreview(data) else { throw OnlineImageFailure.invalid }
    try Task.checkCancellation()
    if data.count <= min(budget, 10_000_000) {
      do {
        try LocalStateIO.ensureDirectory(cache, create: true)
        try trim(reserving: data.count)
        try LocalStateIO.writeAtomic(data, to: file, maxBytes: data.count)
      } catch { /* A full cache must not block viewing a verified image. */ }
    }
    return image
  }

  private static func decodePreview(_ data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      CGImageSourceGetStatus(source) == .statusComplete else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(source, 0, [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1280
    ] as CFDictionary)
  }

  private static func isPreview(_ file: URL) -> Bool {
    let name = file.lastPathComponent
    return name.utf8.count == 72 && name.hasSuffix(".preview")
      && name.utf8.prefix(64).allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  static func cachedBytes(in root: URL) throws -> Int64 {
    let directory = root.appendingPathComponent(cacheFolder, isDirectory: true)
    guard try LocalStateIO.itemExists(directory) else { return 0 }
    guard LocalStateIO.isPlainDirectoryOrMissing(directory) else { throw OnlineImageFailure.invalid }
    let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    var total: Int64 = 0
    for file in files where isPreview(file) {
      try Task.checkCancellation()
      if let size = try LocalStateIO.regularFileSize(file) { total += Int64(size) }
    }
    return total
  }

  private func trim(reserving: Int) throws {
    guard LocalStateIO.isPlainDirectoryOrMissing(cache) else { throw OnlineImageFailure.invalid }
    let files = try FileManager.default.contentsOfDirectory(at: cache,
      includingPropertiesForKeys: [.contentModificationDateKey])
    var records: [(URL, Date, Int)] = []
    var total = reserving
    for file in files where Self.isPreview(file) {
      guard let size = try LocalStateIO.regularFileSize(file),
        let date = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
      else { continue }
      total += size
      records.append((file, date, size))
    }
    let cutoff = Date().addingTimeInterval(-30 * 86400)
    for (file, date, size) in records.sorted(by: { $0.1 < $1.1 }) where date < cutoff || total > budget {
      try FileManager.default.removeItem(at: file)
      total -= size
    }
    lastSweep = Date()
  }
}
