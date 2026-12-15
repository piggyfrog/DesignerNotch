import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor enum VideoPosters {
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

  static func frame(for file: URL, revision: UInt64, originalExtension: String? = nil) async -> Frame? {
    let key = "\(revision):\(originalExtension ?? ""):\(file.absoluteString)" as NSString
    if let cached = cache.object(forKey: key) { return cached }

    // A deleted movie retains its bytes under a .data name. Use its recorded format
    // for this preview without renaming, copying or restoring the original.
    var options: [String: Any] = [:]
    if file.isFileURL, file.pathExtension == "data", let originalExtension,
      let type = UTType(filenameExtension: originalExtension), type.conforms(to: .movie),
      let mime = type.preferredMIMEType {
      options[AVURLAssetOverrideMIMETypeKey] = mime
    }
    let asset = AVURLAsset(url: file, options: options)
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
  var originalExtension: String? = nil
  @State private var loaded: VideoPosters.Frame?

  private struct Request: Hashable {
    let file: URL?
    let revision: UInt64
    let originalExtension: String?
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
        if geometry.size.width < 84 || geometry.size.height < 68 {
          compactBadge
        } else {
          // Leave room for the time label above the play symbol on shorter cards.
          let diameter = min(32, geometry.size.height - 52)
          Image(systemName: "play.fill")
            .font(.system(size: diameter * 0.4, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: diameter, height: diameter)
            .background(.black.opacity(0.65), in: Circle())
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topTrailing) {
              if let duration = loaded?.duration {
                Text(LibraryVideo.timeLabel(duration))
                  .font(.caption2.weight(.semibold).monospacedDigit())
                  .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.8)
                  .padding(.horizontal, 5).padding(.vertical, 3)
                  .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4))
                  .padding(6)
              }
            }
            .allowsHitTesting(false)
        }
      }
    }
    .accessibilityHidden(true)
    .task(id: Request(file: file, revision: revision, originalExtension: originalExtension)) {
      loaded = nil
      guard let file else { return }
      let frame = await VideoPosters.frame(for: file, revision: revision, originalExtension: originalExtension)
      if !Task.isCancelled { loaded = frame }
    }
  }

  @ViewBuilder private var compactBadge: some View {
    let badge = Image(systemName: "film")
      .font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
      .frame(width: 18, height: 16)
      .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 4))
      .padding(3)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
      .contentShape(Rectangle())
    if let duration = loaded?.duration {
      badge.help("视频时长 \(LibraryVideo.timeLabel(duration))")
    } else {
      badge
    }
  }
}
