import AVFoundation
import Foundation
import IslandCore

enum LibraryVideoError: LocalizedError {
  case unplayable, invalidRange, cannotExport, notVideoFile, tooLarge, missingSource

  var errorDescription: String? {
    switch self {
    case .unplayable: "无法播放此视频。请检查文件或转换为 MP4。"
    case .invalidRange: "请选择有效的裁剪范围。"
    case .cannotExport: "无法生成视频片段。"
    case .notVideoFile: "此网址未返回 MP4、MOV 或 M4V 视频文件。"
    case .tooLarge: "视频超过 100 MB。"
    case .missingSource: "原视频已不在灵感库中。"
    }
  }
}

enum LibraryVideo {
  static func loadDuration(of asset: AVURLAsset) async throws -> CMTime {
    let (playable, duration) = try await asset.load(.isPlayable, .duration)
    guard playable, duration.seconds.isFinite, duration.seconds > 0,
      duration.seconds < Double(Int.max) / 100,
      try await !asset.loadTracks(withMediaType: .video).isEmpty
    else { throw LibraryVideoError.unplayable }
    return duration
  }

  static func trimRange(start: Double, end: Double, duration: CMTime) throws -> CMTimeRange {
    guard start.isFinite, end.isFinite, duration.seconds.isFinite,
      start >= 0, end <= duration.seconds, start < end
    else { throw LibraryVideoError.invalidRange }
    let first = CMTime(seconds: start, preferredTimescale: 600_000)
    let last = CMTimeMinimum(CMTime(seconds: end, preferredTimescale: 600_000), duration)
    guard last > first else { throw LibraryVideoError.invalidRange }
    return CMTimeRange(start: first, end: last)
  }

  @MainActor static func export(_ asset: AVURLAsset, range: CMTimeRange, to destination: URL) async throws {
    guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality),
      exporter.supportedFileTypes.contains(.mp4)
    else { throw LibraryVideoError.cannotExport }
    exporter.timeRange = range
    try await write(exporter, as: .mp4, to: destination)
  }

  @MainActor static func write(
    _ exporter: AVAssetExportSession, as fileType: AVFileType, to destination: URL
  ) async throws {
    exporter.shouldOptimizeForNetworkUse = true
    if #available(macOS 15, *) {
      try await exporter.export(to: destination, as: fileType)
    } else {
      try await LegacyVideoExport(exporter).run(to: destination, as: fileType)
    }
  }

  static func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("designer-notch-video-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    return folder
  }

  static func timeLabel(_ seconds: Double, precise: Bool = false) -> String {
    let centiseconds = max(0, Int((seconds * 100).rounded(.down)))
    let whole = centiseconds / 100
    let clock = whole >= 3600
      ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
      : String(format: "%d:%02d", whole / 60, whole % 60)
    return precise ? clock + String(format: ".%02d", centiseconds % 100) : clock
  }
}

@MainActor private final class LegacyVideoExport {
  private let session: AVAssetExportSession

  init(_ session: AVAssetExportSession) {
    self.session = session
  }

  func run(to destination: URL, as fileType: AVFileType) async throws {
    session.outputURL = destination
    session.outputFileType = fileType
    try await withTaskCancellationHandler {
      try Task.checkCancellation()
      await session.export()
      try Task.checkCancellation()
      guard session.status == .completed else {
        throw session.error ?? LibraryVideoError.cannotExport
      }
    } onCancel: {
      Task { @MainActor in self.session.cancelExport() }
    }
  }
}

extension WorkbenchModel {
  func saveWebVideo(_ address: URL) {
    guard mayWrite, webVideoImports.isEmpty, canBeginImports(count: 1) else { return }
    guard let url = ShelfImageOrigin.webURL(address) else {
      error = "请输入有效的 HTTP 或 HTTPS 视频网址。"
      return
    }

    let generation = beginImports(count: 1)
    let id = UUID()
    webVideoImports[id] = Task { @MainActor [weak self] in
      guard let self else { return }
      defer { self.webVideoImports[id] = nil }
      do {
        try Task.checkCancellation()
        let folder = try LibraryVideo.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try await WebVideoDownload.save(url, in: folder)
        try Task.checkCancellation()
        self.completeImport(generation) {
          let name = url.pathExtension.lowercased() == file.pathExtension
            ? url.lastPathComponent : "网页视频." + file.pathExtension
          _ = self.saveImportedFile(file, title: name, origin: .web, sourceURL: url)
        }
      } catch {
        self.completeImport(generation) {
          guard !Task.isCancelled else { return }
          if case WebMediaDownload.Failure.tooLarge = error {
            self.error = LibraryVideoError.tooLarge.localizedDescription
          } else if case WebMediaDownload.Failure.invalidResponse = error {
            self.error = "视频下载失败。请检查网址。"
          } else {
            self.error = error.localizedDescription
          }
        }
      }
    }
  }
}

enum WebVideoDownload {
  static func save(_ url: URL, in folder: URL) async throws -> URL {
    let partial = folder.appendingPathComponent("download")
    let response = try await WebMediaDownload.save(
      url, accepting: "video/mp4, video/quicktime, video/x-m4v, application/octet-stream",
      to: partial, maximumBytes: ShelfLimits().maxFileBytes)
    return try await validate(partial, in: folder, mime: response.mimeType,
      extensionHint: response.url?.pathExtension)
  }

  static func validate(_ partial: URL, in folder: URL, mime: String?, extensionHint: String?) async throws -> URL {
    let handle = try FileHandle(forReadingFrom: partial)
    defer { try? handle.close() }
    let header = try handle.read(upToCount: 16) ?? Data()
    guard header.count >= 8,
      let box = String(data: header[4..<8], encoding: .ascii),
      ["ftyp", "moov", "mdat", "free", "wide", "skip"].contains(box)
    else { throw LibraryVideoError.notVideoFile }

    let suffix: String
    switch mime?.lowercased() {
    case "video/quicktime": suffix = "mov"
    case "video/x-m4v": suffix = "m4v"
    default:
      let ext = extensionHint?.lowercased() ?? ""
      suffix = ["mov", "m4v"].contains(ext) ? ext : "mp4"
    }
    let file = folder.appendingPathComponent("Video." + suffix)
    try FileManager.default.moveItem(at: partial, to: file)
    _ = try await LibraryVideo.loadDuration(of: AVURLAsset(url: file))
    return file
  }
}
