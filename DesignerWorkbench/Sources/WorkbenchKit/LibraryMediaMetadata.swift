import AVFoundation
import Foundation
import IslandCore

/// Facts for the one selected asset. Video dimensions follow the playback
/// transform, never the downsampled poster or the unrotated storage frame.
struct LibraryMediaMetadata: Equatable {
  let dimensions: GalleryImageMetadata
  var duration: TimeInterval?
  var nominalFrameRate: Double?

  var sizeLabel: String {
    "\(Int(dimensions.pixelWidth)) × \(Int(dimensions.pixelHeight)) px"
  }

  var rateLabel: String? {
    guard let nominalFrameRate else { return nil }
    let number = nominalFrameRate.formatted(.number.precision(.fractionLength(0...3)))
    return number + " fps"
  }

  static func video(size: CGSize, transform: CGAffineTransform, duration: TimeInterval,
    rate: Double?) -> Self? {
    let rect = CGRect(origin: .zero, size: size).applying(transform)
    let width = rect.width.rounded(), height = rect.height.rounded()
    guard size.width > 0, size.height > 0, (1...1_000_000).contains(width),
      (1...1_000_000).contains(height), duration.isFinite, duration > 0
    else { return nil }
    let fps = rate.flatMap { $0.isFinite && $0 >= 0.001 ? $0 : nil }
    return Self(dimensions: .init(pixelWidth: width, pixelHeight: height),
      duration: duration, nominalFrameRate: fps)
  }

  static func load(_ request: ThumbnailRequest, kind: ShelfGalleryCategory) async -> Self? {
    guard !Task.isCancelled, let url = request.file, let version = request.version,
      version.matches(url) else { return nil }
    let result: Self?
    switch kind {
    case .images:
      guard let metadata = await ThumbnailPipeline.shared.metadata(url) else { return nil }
      result = Self(dimensions: metadata)
    case .videos:
      let asset = AVURLAsset(url: url)
      guard let duration = try? await LibraryVideo.loadDuration(of: asset), !Task.isCancelled,
        let track = try? await asset.loadTracks(withMediaType: .video).first,
        let (size, transform) = try? await track.load(.naturalSize, .preferredTransform), !Task.isCancelled
      else { return nil }
      let rate = try? await track.load(.nominalFrameRate)
      result = video(size: size, transform: transform, duration: duration.seconds,
        rate: rate.map(Double.init))
    default: return nil
    }
    return !Task.isCancelled && version.matches(url) ? result : nil
  }

  static func fileSize(_ bytes: Int) -> String {
    if bytes < 1_000 { return "\(bytes) B" }
    return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
  }
}
