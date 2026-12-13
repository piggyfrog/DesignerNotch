import AVFoundation
import SwiftUI

@MainActor private enum VideoPosters {
  final class Frame {
    let image: CGImage?
    let duration: Double

    init(image: CGImage?, duration: Double) {
      self.image = image
      self.duration = duration
    }
  }

  private static let cache: NSCache<NSString, Frame> = {
    let cache = NSCache<NSString, Frame>()
    cache.countLimit = 64
    cache.totalCostLimit = 32_000_000
    return cache
  }()

  static func frame(for file: URL, revision: UInt64) async -> Frame? {
    let key = "\(revision):\(file.absoluteString)" as NSString
    if let cached = cache.object(forKey: key) { return cached }

    let asset = AVURLAsset(url: file)
    guard let duration = try? await LibraryVideo.loadDuration(of: asset), !Task.isCancelled else { return nil }
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 480, height: 360)
    let time = CMTime(seconds: min(0.25, duration.seconds / 5), preferredTimescale: 600)
    let image = try? await generator.image(at: time).image
    guard !Task.isCancelled else { return nil }

    let result = Frame(image: image, duration: duration.seconds)
    cache.setObject(result, forKey: key, cost: image.map { $0.bytesPerRow * $0.height } ?? 1)
    return result
  }
}

struct LibraryVideoPoster: View {
  let file: URL?
  let revision: UInt64
  var cropsToFill = false
  @State private var loaded: VideoPosters.Frame?

  private struct Request: Hashable {
    let file: URL?
    let revision: UInt64
  }

  var body: some View {
    GeometryReader { geometry in
      ZStack {
        LibraryStyle.well
        if let image = loaded?.image {
          Image(decorative: image, scale: 1).resizable()
            .aspectRatio(contentMode: cropsToFill ? .fill : .fit)
        }
      }
      .frame(width: geometry.size.width, height: geometry.size.height)
      .clipped()
      .overlay {
        Image(systemName: "play.fill")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.white)
          .frame(width: 32, height: 32)
          .background(.black.opacity(0.65), in: Circle())
      }
      .overlay(alignment: .topTrailing) {
        if let duration = loaded?.duration {
          Text(LibraryVideo.timeLabel(duration))
            .font(.caption2.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 5).padding(.vertical, 3)
            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4))
            .padding(7)
        }
      }
    }
    .accessibilityHidden(true)
    .task(id: Request(file: file, revision: revision)) {
      loaded = nil
      guard let file else { return }
      let frame = await VideoPosters.frame(for: file, revision: revision)
      if !Task.isCancelled { loaded = frame }
    }
  }
}
