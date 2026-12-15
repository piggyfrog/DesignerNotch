import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor enum VideoPosters {
  final class Frame {
    let image: CGImage?
    let duration: Double
    let version: ThumbnailFileVersion

    init(image: CGImage?, duration: Double, version: ThumbnailFileVersion) {
      self.image = image
      self.duration = duration
      self.version = version
    }
  }

  private static let cache: NSCache<NSString, Frame> = {
    let cache = NSCache<NSString, Frame>()
    cache.countLimit = 64
    cache.totalCostLimit = 32_000_000
    return cache
  }()

  static func frame(for file: URL, revision: UInt64, originalExtension: String? = nil) async -> Frame? {
    guard !Task.isCancelled, let version = ThumbnailFileVersion.read(file, for: .videos),
      version.bytes > 0 else { return nil }
    let key = "\(revision):\(originalExtension ?? ""):\(file.absoluteString)" as NSString
    if let cached = cache.object(forKey: key), cached.version == version { return cached }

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
    guard !Task.isCancelled, version.matches(file) else { return nil }

    let result = Frame(image: image, duration: duration.seconds, version: version)
    if let image { cache.setObject(result, forKey: key, cost: image.bytesPerRow * image.height) }
    return result
  }
}

struct VideoPosterDuration: Equatable {
  let label: String
  let detail: String
  var help: String { "视频时长 \(detail)" }

  init(_ seconds: Double) {
    let clock = LibraryVideo.timeLabel(seconds)
    let precise = LibraryVideo.TimePrecision.milliseconds.label(seconds)
    if seconds > 0 && seconds < 0.001 {
      label = "<1 毫秒"
      detail = "不足 1 毫秒"
    } else if precise.hasSuffix(".000") || precise.hasPrefix("--") {
      label = clock
      detail = clock
    } else {
      // A subsecond clip is playable even though its whole-second label is 0:00.
      label = seconds < 1 ? precise : clock
      detail = precise
    }
  }
}

enum VideoPosterBadgeLayout: Equatable {
  case thumbnail
  case inline
  case centered(diameter: CGFloat, offset: CGFloat)

  init(size: CGSize, captionInset: CGFloat) {
    // Reserve the hover title at rest, too, so the play mark doesn't jump on hover.
    let room = size.height - 2 * max(26, captionInset)
    if size.width >= 84 && room >= 16 {
      if captionInset > 0 {
        let available = size.height - captionInset - 26
        let diameter = min(available, 32, max(24, (size.height / 4).rounded()))
        let offset = min(0, (size.height - diameter) / 2 - captionInset)
        self = .centered(diameter: diameter, offset: offset)
      } else {
        self = .centered(diameter: min(32, room), offset: 0)
      }
    } else if captionInset > 0 && size.width >= 84 {
      self = .inline
    } else {
      self = .thumbnail
    }
  }
}

struct LibraryVideoPoster: View {
  let file: URL?
  let revision: UInt64
  var cropsToFill = false
  var originalExtension: String? = nil
  @Environment(\.shelfCaptionInset) private var captionInset
  @State private var response: (request: Request, frame: VideoPosters.Frame?)?

  private struct Request: Hashable {
    let file: URL?
    let version: ThumbnailFileVersion?
    let revision: UInt64
    let originalExtension: String?
  }

  var body: some View {
    GeometryReader { geometry in
      let request = Request(file: file, version: file.flatMap { ThumbnailFileVersion.read($0, for: .videos) },
        revision: revision, originalExtension: originalExtension)
      let loaded = response?.request == request ? response?.frame : nil
      ZStack {
        LibraryStyle.well
        if let image = loaded?.image {
          Image(decorative: image, scale: 1).resizable()
            .aspectRatio(contentMode: cropsToFill ? .fill : .fit)
        } else if response?.request == request || request.version == nil {
          UnavailableGalleryThumbnail(kind: .videos, help: loaded == nil ? "无法预览视频" : "无法提取视频封面")
        } else {
          Image(systemName: "film").foregroundStyle(LibraryStyle.muted)
        }
      }
      .frame(width: geometry.size.width, height: geometry.size.height)
      .clipped()
      .overlay {
        if let loaded, loaded.image != nil {
          switch VideoPosterBadgeLayout(size: geometry.size, captionInset: captionInset) {
          case .thumbnail:
            compactBadge(duration: loaded.duration)
          case .inline:
            timeBadge(VideoPosterDuration(loaded.duration), showsPlay: true)
              .padding(6).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
          case .centered(let diameter, let offset):
            playbackBadge(diameter: diameter, offset: offset, duration: loaded.duration)
          }
        }
      }
      .task(id: request) {
        guard let file, let version = request.version else { response = nil; return }
        if let loaded, loaded.image != nil { return }
        let frame = await VideoPosters.frame(for: file, revision: revision, originalExtension: originalExtension)
        guard !Task.isCancelled else { return }
        response = (request, frame?.version == version ? frame : nil)
      }
    }
    .accessibilityHidden(true)
  }

  @ViewBuilder private func timeBadge(_ duration: VideoPosterDuration, showsPlay: Bool = false) -> some View {
    let badge = HStack(spacing: 4) {
      if showsPlay {
        Image(systemName: "play.fill").font(.system(size: 8, weight: .semibold))
      }
      Text(duration.label).font(.caption2.weight(.semibold).monospacedDigit())
    }
    .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.8)
    .padding(.horizontal, 5).padding(.vertical, 3)
    .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4))
    if duration.detail != duration.label {
      badge.help(duration.help)
    } else {
      badge.allowsHitTesting(false)
    }
  }

  private func playbackBadge(diameter: CGFloat, offset: CGFloat, duration: Double) -> some View {
    Image(systemName: "play.fill")
      .font(.system(size: diameter * 0.4, weight: .semibold))
      .foregroundStyle(.white)
      .frame(width: diameter, height: diameter)
      .background(.black.opacity(0.65), in: Circle())
      .offset(y: offset)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .allowsHitTesting(false)
      .overlay(alignment: .topTrailing) {
        timeBadge(VideoPosterDuration(duration)).padding(6)
      }
  }

  private func compactBadge(duration: Double) -> some View {
    Image(systemName: "film")
      .font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
      .frame(width: 18, height: 16)
      .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 4))
      .padding(3)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
      .contentShape(Rectangle())
      .help(VideoPosterDuration(duration).help)
  }
}
