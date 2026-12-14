import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import IslandCore
import PromptInferenceProtocol
import UniformTypeIdentifiers

struct PromptImageSnapshot: Codable, Sendable, Identifiable {
  let id: String
  let title: String
  let path: String
  let sourceWidth: Int
  let sourceHeight: Int
  let width: Int
  let height: Int
  let sha256: String
  var input: PromptImageInput { .init(id: id, path: path, width: width, height: height) }
  static func make(id: UUID, title: String, source: URL, directory: URL) throws -> Self {
    guard let bytes = try LocalStateIO.readIfPresent(source, maxBytes: 100_000_000),
      let image = CGImageSourceCreateWithData(
        bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
      let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
      let sw = properties[kCGImagePropertyPixelWidth] as? Int,
      let sh = properties[kCGImagePropertyPixelHeight] as? Int,
      sw > 0, sh > 0, sw <= 64_000_000 / max(1, sh),
      let thumbnail = CGImageSourceCreateThumbnailAtIndex(
        image, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: 1280, kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    else { throw CocoaError(.fileReadCorruptFile) }
    return try write(thumbnail, id: id, title: title, sourceWidth: sw, sourceHeight: sh, directory: directory)
  }

  static func makeVideo(id: UUID, source: URL, directory: URL) async throws -> PromptImageInput {
    try Task.checkCancellation()
    let asset = AVURLAsset(url: source)
    let duration = try await LibraryVideo.loadDuration(of: asset)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 480, height: 480)
    let tolerance = CMTime(seconds: min(0.25, duration.seconds / 12), preferredTimescale: 600_000)
    generator.requestedTimeToleranceBefore = tolerance
    generator.requestedTimeToleranceAfter = tolerance

    let times = [0.1, 0.35, 0.65, 0.9].map {
      CMTime(seconds: duration.seconds * $0, preferredTimescale: 600_000)
    }
    var frames: [(image: CGImage, time: CMTime)] = []
    for await result in generator.images(for: times) {
      try Task.checkCancellation()
      if case .success(_, let image, let time) = result, !frames.contains(where: { $0.time == time }) {
        frames.append((image, time))
      }
    }
    try Task.checkCancellation()
    if frames.isEmpty {
      // Sparse or very short videos may have no frames near the requested times.
      generator.requestedTimeToleranceBefore = .positiveInfinity
      generator.requestedTimeToleranceAfter = .positiveInfinity
      let frame = try await generator.image(at: .zero)
      try Task.checkCancellation()
      frames.append((frame.image, frame.actualTime))
    }
    let ordered = frames.sorted { $0.time < $1.time }
    guard let first = ordered.first?.image else { throw CocoaError(.fileReadCorruptFile) }
    let paths = try ordered.enumerated().map { index, frame in
      try Task.checkCancellation()
      let output = directory.appendingPathComponent("\(id.uuidString)-\(index).png")
      try writePNG(frame.image, to: output)
      return output.path
    }
    return PromptImageInput(id: id.uuidString, path: paths[0], width: first.width, height: first.height,
      additionalVideoFramePaths: Array(paths.dropFirst()))
  }

  private static func write(
    _ image: CGImage, id: UUID, title: String, sourceWidth: Int, sourceHeight: Int, directory: URL
  ) throws -> Self {
    let output = directory.appendingPathComponent(id.uuidString + ".png")
    try writePNG(image, to: output)
    let data = try Data(contentsOf: output)
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    return Self(
      id: id.uuidString, title: title, path: output.path, sourceWidth: sourceWidth, sourceHeight: sourceHeight,
      width: image.width, height: image.height, sha256: digest)
  }

  private static func writePNG(_ image: CGImage, to output: URL) throws {
    guard !FileManager.default.fileExists(atPath: output.path),
      let destination = CGImageDestinationCreateWithURL(
        output as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteFileExists) }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: output.path)
  }
}
