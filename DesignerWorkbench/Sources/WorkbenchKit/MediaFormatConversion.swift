import AVFoundation
import Foundation
import ImageIO
import IslandCore

enum LibraryVideoFormat: String, CaseIterable {
  case mp4 = "MP4", mov = "MOV", m4v = "M4V"

  var fileType: AVFileType {
    switch self {
    case .mp4: .mp4
    case .mov: .mov
    case .m4v: .m4v
    }
  }
}

enum MediaConversionFormat: Hashable, Identifiable {
  case image(LibraryImageFormat), video(LibraryVideoFormat)

  var id: Self { self }
  var label: String {
    switch self {
    case .image(let format): format.rawValue
    case .video(let format): format.rawValue
    }
  }
  var suffix: String {
    switch self {
    case .image(let format): format.suffix
    case .video(let format): format.rawValue.lowercased()
    }
  }
}

enum MediaConversionDestination: String, CaseIterable, Identifiable {
  case replace = "替换原素材", copy = "另存为副本"
  var id: Self { self }

  func actionTitle(for format: MediaConversionFormat) -> String {
    self == .replace ? "替换为 \(format.label)" : "保存 \(format.label) 副本"
  }

  var actionHelp: String {
    self == .replace ? "转换后替换灵感库中的原素材" : "将转换结果加入灵感库，保留原素材"
  }
}

enum MediaConversionFailure: LocalizedError {
  case sourceChanged, unreadable, unsupported, invalidOutput

  var errorDescription: String? {
    switch self {
    case .sourceChanged: "原素材已变动，请重新选择。"
    case .unreadable: "无法读取原素材。"
    case .unsupported: "当前素材没有可用的转换格式。"
    case .invalidOutput: "无法验证转换后的文件完整性。"
    }
  }
}

struct MediaConversionPlan {
  let version: ThumbnailFileVersion
  let formats: [MediaConversionFormat]
  var frameCount = 1
  var hasAlpha = false

  func warnings(for format: MediaConversionFormat, destination: MediaConversionDestination) -> [String] {
    var messages: [String] = []
    if frameCount > 1 {
      messages.append(destination == .replace ? "替换后仅保留首帧" : "副本仅包含首帧")
    }
    if hasAlpha && format == .image(.jpeg) { messages.append("透明区域将填充为白色") }
    return messages
  }
}

@MainActor enum MediaFormatConverter {
  private static let imageRenderer = PhotoStudioRenderer()
  private static let exportPresets = [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality]

  static func prepare(file: URL, kind: ShelfGalleryCategory) async throws -> MediaConversionPlan {
    guard let version = ThumbnailFileVersion.read(file, for: kind) else { throw MediaConversionFailure.unreadable }
    var plan: MediaConversionPlan
    switch kind {
    case .images:
      guard ThumbnailLoader.metadata(file) != nil,
        let image = CGImageSourceCreateWithURL(
          file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
        let type = CGImageSourceGetType(image) as String?
      else { throw MediaConversionFailure.unreadable }
      let encoders = Set(CGImageDestinationCopyTypeIdentifiers() as? [String] ?? [])
      let formats = LibraryImageFormat.allCases.filter {
        $0.contentType.identifier != type && encoders.contains($0.contentType.identifier)
      }
      let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any]
      plan = MediaConversionPlan(version: version, formats: formats.map(MediaConversionFormat.image))
      plan.frameCount = CGImageSourceGetCount(image)
      plan.hasAlpha = properties?[kCGImagePropertyHasAlpha] as? Bool ?? false
    case .videos:
      let asset = videoAsset(file)
      _ = try await LibraryVideo.loadDuration(of: asset)
      let supported = Set(exportPresets.compactMap {
        AVAssetExportSession(asset: asset, presetName: $0)
      }.flatMap(\.supportedFileTypes))
      let current = file.pathExtension.lowercased()
      let formats = LibraryVideoFormat.allCases.filter {
        supported.contains($0.fileType) && $0.rawValue.lowercased() != current
      }
      plan = MediaConversionPlan(version: version, formats: formats.map(MediaConversionFormat.video))
    default:
      throw MediaConversionFailure.unsupported
    }
    guard !plan.formats.isEmpty else { throw MediaConversionFailure.unsupported }
    guard version.matches(file) else { throw MediaConversionFailure.sourceChanged }
    return plan
  }

  static func convert(
    file: URL, version: ThumbnailFileVersion, to format: MediaConversionFormat, output: URL
  ) async throws {
    guard version.matches(file) else { throw MediaConversionFailure.sourceChanged }
    switch format {
    case .image(let format):
      try await imageRenderer.save(file, version: version, edits: PhotoStudioEdits(), format: format, to: output)
      guard let encoded = CGImageSourceCreateWithURL(output as CFURL, nil),
        CGImageSourceGetType(encoded) as String? == format.contentType.identifier,
        let original = ThumbnailLoader.metadata(file), original == ThumbnailLoader.metadata(output),
        ThumbnailLoader.load(output, maxPixelSize: 96) != nil
      else { throw MediaConversionFailure.invalidOutput }
    case .video(let format):
      try await convertVideo(file, to: format, output: output)
    }
    try Task.checkCancellation()
    guard version.matches(file) else { throw MediaConversionFailure.sourceChanged }
  }

  private static func videoAsset(_ file: URL) -> AVURLAsset {
    AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
  }

  private static func convertVideo(_ file: URL, to format: LibraryVideoFormat, output: URL) async throws {
    let asset = videoAsset(file)
    let duration = try await LibraryVideo.loadDuration(of: asset)
    let audioTracks = try await asset.loadTracks(withMediaType: .audio).count
    let videoTracks = try await asset.loadTracks(withMediaType: .video).count
    var failure: (any Error)?
    for preset in exportPresets {
      try Task.checkCancellation()
      guard let exporter = AVAssetExportSession(asset: asset, presetName: preset),
        exporter.supportedFileTypes.contains(format.fileType)
      else { continue }
      do {
        try await LibraryVideo.write(exporter, as: format.fileType, to: output)
        let converted = videoAsset(output)
        let convertedDuration = try await LibraryVideo.loadDuration(of: converted)
        guard abs(convertedDuration.seconds - duration.seconds) <= 0.10,
          try await converted.loadTracks(withMediaType: .audio).count == audioTracks,
          try await converted.loadTracks(withMediaType: .video).count == videoTracks
        else { throw MediaConversionFailure.invalidOutput }
        guard let size = try LocalStateIO.regularFileSize(output), size <= ShelfLimits.library.maxFileBytes
        else { throw ShelfError.fileTooLarge }
        return
      } catch {
        try Task.checkCancellation()
        if try LocalStateIO.itemExists(output) { try FileManager.default.removeItem(at: output) }
        failure = error
      }
    }
    throw failure ?? MediaConversionFailure.unsupported
  }
}
