import AVFoundation
import Foundation
import IslandCore

@MainActor enum ChromeCaptureTracks {
  private enum Failure: LocalizedError {
    case unsupported, protectedContent, exportFailed

    var errorDescription: String? {
      switch self {
      case .unsupported: "无法读取完整的视频与音频轨道。"
      case .protectedContent: "这个视频受 DRM 保护，请使用内容平台的官方下载入口。"
      case .exportFailed: "无法将视频和音频合并为可播放的 MP4。"
      }
    }
  }

  static func assemble(_ job: ChromeCaptureJob, videoBytes: Int, audioBytes: Int) async throws -> URL {
    let workspace = try LibraryVideo.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: workspace) }
    let videoURL = workspace.appendingPathComponent("video.mp4")
    let audioURL = workspace.appendingPathComponent("audio.m4a")
    let input = try FileHandle(forReadingFrom: job.payload)
    defer { try? input.close() }
    try copy(videoBytes, from: input, to: videoURL)
    try copy(audioBytes, from: input, to: audioURL)

    let videoAsset = asset(at: videoURL)
    let audioAsset = asset(at: audioURL)
    let video = try await singleTrack(.video, in: videoAsset)
    let audio = try await singleTrack(.audio, in: audioAsset)
    let videoRange = try await video.load(.timeRange)
    let audioRange = try await audio.load(.timeRange)
    guard [videoRange, audioRange].allSatisfy({
      $0.start.seconds.isFinite && $0.end.seconds.isFinite && $0.duration.seconds > 0
    }), CMTimeMaximum(videoRange.start, audioRange.start) < CMTimeMinimum(videoRange.end, audioRange.end)
    else { throw Failure.unsupported }

    let origin = CMTimeMinimum(videoRange.start, audioRange.start)
    let expectedDuration = CMTimeSubtract(CMTimeMaximum(videoRange.end, audioRange.end), origin)
    let composition = AVMutableComposition()
    guard let videoOutput = composition.addMutableTrack(
      withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
      let audioOutput = composition.addMutableTrack(
        withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
    else { throw Failure.exportFailed }
    try videoOutput.insertTimeRange(videoRange, of: video, at: CMTimeSubtract(videoRange.start, origin))
    try audioOutput.insertTimeRange(audioRange, of: audio, at: CMTimeSubtract(audioRange.start, origin))
    videoOutput.preferredTransform = try await video.load(.preferredTransform)

    let output = workspace.appendingPathComponent("combined.mp4")
    let target = job.directory.appendingPathComponent("Video.mp4")
    let presets = [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality]
    for preset in presets {
      try Task.checkCancellation()
      guard let session = AVAssetExportSession(asset: composition, presetName: preset),
        session.supportedFileTypes.contains(.mp4)
      else { continue }
      do {
        try await LibraryVideo.write(session, as: .mp4, to: output)
        let result = asset(at: output)
        let resultVideo = try await singleTrack(.video, in: result)
        let resultAudio = try await singleTrack(.audio, in: result)
        let duration = try await LibraryVideo.loadDuration(of: result)
        let videoDuration = try await resultVideo.load(.timeRange).duration.seconds
        let audioDuration = try await resultAudio.load(.timeRange).duration.seconds
        // Audio priming and the output timescale can shift edit boundaries by a few samples.
        guard abs(duration.seconds - expectedDuration.seconds) < 0.25,
          abs(videoDuration - videoRange.duration.seconds) < 0.25,
          abs(audioDuration - audioRange.duration.seconds) < 0.25
        else { throw Failure.exportFailed }
        guard let size = try LocalStateIO.regularFileSize(output), size > 0, size <= ChromeCaptureInbox.maximumBytes
        else { throw ChromeCaptureError.tooLarge }
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: output, to: target)
        return target
      } catch ChromeCaptureError.tooLarge {
        throw ChromeCaptureError.tooLarge
      } catch {
        try Task.checkCancellation()
        if try LocalStateIO.itemExists(output) { try FileManager.default.removeItem(at: output) }
      }
    }
    throw Failure.exportFailed
  }

  private static func asset(at url: URL) -> AVURLAsset {
    AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
  }

  private static func singleTrack(_ type: AVMediaType, in asset: AVURLAsset) async throws -> AVAssetTrack {
    let (playable, protected) = try await asset.load(.isPlayable, .hasProtectedContent)
    guard !protected else { throw Failure.protectedContent }
    let tracks = try await asset.loadTracks(withMediaType: type)
    guard playable, tracks.count == 1, let track = tracks.first else { throw Failure.unsupported }
    return track
  }

  private static func copy(_ count: Int, from input: FileHandle, to url: URL) throws {
    guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
    else { throw CocoaError(.fileWriteUnknown) }
    let output = try FileHandle(forWritingTo: url)
    defer { try? output.close() }
    var remaining = count
    while remaining > 0 {
      try Task.checkCancellation()
      guard let bytes = try input.read(upToCount: min(remaining, 512 * 1024)), !bytes.isEmpty
      else { throw ChromeCaptureError.protocolError }
      try output.write(contentsOf: bytes)
      remaining -= bytes.count
    }
  }
}
