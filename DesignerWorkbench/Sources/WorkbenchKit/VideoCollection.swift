import AVFoundation
import Foundation
import ImageIO
import IslandCore
import UniformTypeIdentifiers

enum LibraryVideoError: LocalizedError {
  case unplayable, invalidRange, cannotExport, cannotCaptureFrame, notVideoFile, tooLarge, missingSource

  var errorDescription: String? {
    switch self {
    case .unplayable: "无法播放此视频。请检查文件或转换为 MP4。"
    case .invalidRange: "请选择有效的裁剪范围。"
    case .cannotExport: "无法生成视频片段。"
    case .cannotCaptureFrame: "无法提取当前视频帧。"
    case .notVideoFile: "此网址未返回 MP4、MOV 或 M4V 视频文件。"
    case .tooLarge: "视频超过 100 MB。"
    case .missingSource: "原视频已不在灵感库中。"
    }
  }
}

enum LibraryVideo {
  enum FrameStepTarget: Equatable {
    case time(CMTime)
    case boundary
    case unsupported
  }

  static func loadDuration(of asset: AVURLAsset) async throws -> CMTime {
    let (playable, duration) = try await asset.load(.isPlayable, .duration)
    guard playable, duration.seconds.isFinite, duration.seconds > 0,
      duration.seconds < Double(Int.max) / 100,
      try await !asset.loadTracks(withMediaType: .video).isEmpty
    else { throw LibraryVideoError.unplayable }
    return duration
  }

  static func frameStepTarget(from time: CMTime, count: Int, in asset: AVURLAsset) async throws
    -> FrameStepTarget
  {
    guard time.isNumeric, count != 0 else { return .boundary }
    guard let track = try await asset.loadTracks(withMediaType: .video).first else { return .unsupported }
    let mappings = try await track.load(.segments).filter { !$0.isEmpty }.map(\.timeMapping)
      .filter {
        $0.source.start.isNumeric && $0.source.duration.isNumeric && $0.source.duration > .zero
          && $0.target.start.isNumeric && $0.target.duration.isNumeric && $0.target.duration > .zero
      }
      .sorted { $0.target.start < $1.target.start }
    guard !mappings.isEmpty else { return .unsupported }

    var position = time
    var result = FrameStepTarget.boundary
    for _ in 0..<count.magnitude {
      try Task.checkCancellation()
      let next = adjacentFrame(from: position, forward: count > 0, track: track, mappings: mappings)
      switch next {
      case let .time(target):
        position = target
        result = next
      case .boundary:
        return result
      case .unsupported:
        return next
      }
    }
    return result
  }

  private static func adjacentFrame(
    from time: CMTime, forward: Bool, track: AVAssetTrack, mappings: [CMTimeMapping]
  ) -> FrameStepTarget {
    let index: Int
    let position: CMTime
    if let active = mappings.firstIndex(where: { CMTimeRangeContainsTime($0.target, time: time) }) {
      index = active
      position = time
    } else if let next = mappings.firstIndex(where: { $0.target.start > time }) {
      if forward { return .time(mappings[next].target.start) }
      guard next > 0 else { return .boundary }
      return lastFrame(in: mappings[next - 1], track: track)
    } else {
      guard !forward else { return .boundary }
      index = mappings.count - 1
      position = justBeforeEnd(of: mappings[index].target)
    }

    // Sample cursors use media time, which can differ from the playhead after a trim.
    let mapping = mappings[index]
    let sourceTime = CMTimeMapTimeFromRangeToRange(position, fromRange: mapping.target, toRange: mapping.source)
    guard let cursor = track.makeSampleCursor(presentationTimeStamp: sourceTime),
      cursor.presentationTimeStamp.isNumeric else { return .unsupported }
    let currentSample = cursor.presentationTimeStamp
    while cursor.stepInPresentationOrder(byCount: forward ? 1 : -1) != 0 {
      let sample = cursor.presentationTimeStamp
      guard sample.isNumeric else { return .unsupported }
      if sample == currentSample { continue }
      if CMTimeRangeContainsTime(mapping.source, time: sample) {
        return .time(CMTimeMapTimeFromRangeToRange(sample, fromRange: mapping.source, toRange: mapping.target))
      }
      if !forward && currentSample > mapping.source.start && sample < mapping.source.start {
        // A trim can begin within a frame, so its first visible instant is the edit boundary.
        return .time(mapping.target.start)
      }
      break
    }

    let next = index + (forward ? 1 : -1)
    guard mappings.indices.contains(next) else { return .boundary }
    return forward ? .time(mappings[next].target.start) : lastFrame(in: mappings[next], track: track)
  }

  private static func lastFrame(in mapping: CMTimeMapping, track: AVAssetTrack) -> FrameStepTarget {
    guard let cursor = track.makeSampleCursor(presentationTimeStamp: justBeforeEnd(of: mapping.source)),
      cursor.presentationTimeStamp.isNumeric else { return .unsupported }
    let source = CMTimeMaximum(cursor.presentationTimeStamp, mapping.source.start)
    return .time(CMTimeMapTimeFromRangeToRange(source, fromRange: mapping.source, toRange: mapping.target))
  }

  private static func justBeforeEnd(of range: CMTimeRange) -> CMTime {
    let end = CMTimeRangeGetEnd(range)
    let tick = CMTime(value: 1, timescale: max(600_000, end.timescale))
    return CMTimeMaximum(range.start, CMTimeSubtract(end, tick))
  }

  static func framePNG(at time: CMTime, in asset: AVURLAsset) async throws -> Data {
    let (frame, _) = try await frameImage(at: time, in: asset)
    let data = NSMutableData()
    guard let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
    else { throw LibraryVideoError.cannotCaptureFrame }
    CGImageDestinationAddImage(output, frame, nil)
    guard CGImageDestinationFinalize(output) else { throw LibraryVideoError.cannotCaptureFrame }
    return data as Data
  }

  static func timelinePreview(at time: CMTime, in asset: AVURLAsset) async throws
    -> (image: CGImage, time: CMTime)
  {
    try await frameImage(at: time, in: asset, maximumSize: CGSize(width: 256, height: 144))
  }

  private static func frameImage(at time: CMTime, in asset: AVURLAsset, maximumSize: CGSize = .zero) async throws
    -> (image: CGImage, time: CMTime)
  {
    try Task.checkCancellation()
    guard time.isNumeric, let track = try await asset.loadTracks(withMediaType: .video).first
    else { throw LibraryVideoError.cannotCaptureFrame }
    let range = try await track.load(.timeRange)
    let end = CMTimeRangeGetEnd(range)
    guard range.start.isNumeric, end.isNumeric, end > range.start
    else { throw LibraryVideoError.cannotCaptureFrame }

    // At the end of playback, the playhead can sit just beyond the last displayed frame.
    let lastTime = justBeforeEnd(of: range)
    let position = time < end ? CMTimeMaximum(time, range.start) : lastTime
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = maximumSize
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    try Task.checkCancellation()
    var frames = generator.images(for: [position]).makeAsyncIterator()
    let frame = await frames.next()
    try Task.checkCancellation()
    guard let frame else { throw LibraryVideoError.cannotCaptureFrame }
    if case let .failure(_, error) = frame { throw error }
    guard case let .success(_, image, frameTime) = frame else { throw LibraryVideoError.cannotCaptureFrame }
    let actualTime = frameTime.isNumeric ? CMTimeMinimum(CMTimeMaximum(frameTime, range.start), lastTime) : position
    return (image, actualTime)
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
