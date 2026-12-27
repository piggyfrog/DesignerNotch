import ImageIO
import SwiftUI

struct GalleryImageMetadata: Equatable, Sendable {
  let pixelWidth: CGFloat
  let pixelHeight: CGFloat
  var aspectRatio: CGFloat { pixelWidth / pixelHeight }
}

enum ThumbnailLoader {
  static let supportedExtensions = [
    "png", "jpg", "jpeg", "heic", "heif", "avif", "bmp", "tif", "tiff", "webp", "gif",
  ]

  static func metadata(_ url: URL) -> GalleryImageMetadata? {
    guard let version = ThumbnailFileVersion.read(url),
      supportedExtensions.contains(url.pathExtension.lowercased()),
      let source = CGImageSourceCreateWithURL(
        url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Double,
      let height = properties[kCGImagePropertyPixelHeight] as? Double,
      width > 0, height > 0, width * height <= 64_000_000,
      ThumbnailFileVersion.read(url) == version
    else { return nil }
    let rotates = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
    return GalleryImageMetadata(
      pixelWidth: rotates ? height : width, pixelHeight: rotates ? width : height)
  }

  static func load(_ url: URL, maxPixelSize: Int = 96) -> CGImage? {
    guard supportedExtensions.contains(url.pathExtension.lowercased()) else { return nil }
    return decode(url, maxPixelSize: maxPixelSize)
  }

  /// ShelfStore validates the deleted record and resolves its original type. Keep the
  /// extensionless payload convention out of normal thumbnail and import handling.
  static func loadDeletedImage(_ url: URL, maxPixelSize: Int) -> CGImage? {
    guard url.pathExtension == "data",
      UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
      UUID(uuidString: url.deletingLastPathComponent().lastPathComponent) != nil,
      url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "RecentlyDeleted"
    else { return nil }
    return decode(url, maxPixelSize: maxPixelSize)
  }

  private static func decode(_ url: URL, maxPixelSize: Int) -> CGImage? {
    guard ThumbnailFileVersion.read(url) != nil,
      let source = CGImageSourceCreateWithURL(
        url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
    else { return nil }
    guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Double,
      let height = properties[kCGImagePropertyPixelHeight] as? Double,
      width > 0, height > 0, width * height <= 64_000_000
    else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(
      source, 0,
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: min(1600, max(1, maxPixelSize)),
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
      ] as CFDictionary)
  }
}

enum GalleryWarningPlacement: Equatable {
  case symbol(center: CGFloat)
  case caption

  init(height: CGFloat, captionInset: CGFloat) {
    let room = height - captionInset
    if captionInset > 0 && room < 30 {
      self = .caption
    } else {
      self = .symbol(center: captionInset > 0 ? min(height / 2, room - 15) : height / 2)
    }
  }
}

struct UnavailableGalleryThumbnail: View {
  let kind: ShelfGalleryCategory
  let help: String
  @Environment(\.shelfCaptionInset) private var captionInset

  var body: some View {
    GeometryReader { geometry in
      let size = geometry.size
      switch GalleryWarningPlacement(height: size.height, captionInset: captionInset) {
      case .caption:
        symbol.position(x: size.width / 2, y: size.height / 2)
          .preference(key: ShelfCaptionWarning.self, value: help)
      case .symbol(let center):
        symbol.position(x: size.width / 2, y: center)
      }
    }
    .contentShape(Rectangle())
    .help(help)
    .accessibilityHidden(true)
  }

  private var symbol: some View {
    Image(systemName: kind.librarySymbol)
      .font(.system(size: 20)).foregroundStyle(LibraryStyle.muted)
      .overlay(alignment: .bottomTrailing) {
        WorkbenchGlyph(.warning, size: 12).foregroundStyle(.orange)
          .background(LibraryStyle.canvas, in: Circle()).offset(x: 5, y: 3)
      }
  }
}

/// A fit-only surface for a gallery card. Resolution follows the card's actual size,
/// with a few buckets so resizing the panel doesn't start a fresh decode per animation frame.
struct GalleryThumbnail: View {
  let file: URL?
  var revision: UInt64 = 0
  var pipeline: ThumbnailPipeline = .shared
  var priority: ThumbnailPipeline.Priority = .visible
  @Environment(\.displayScale) private var displayScale
  @State private var loaded: Loaded?
  @State private var failed: Request?

  struct Request: Hashable {
    let source: ThumbnailRequest
    let pixels: Int

    func canSatisfy(_ next: Self) -> Bool {
      source.version != nil && source == next.source && pixels >= next.pixels
    }

    func canDisplay(whileLoading next: Self) -> Bool {
      source.sameFile(as: next.source)
    }
  }

  private struct Loaded {
    let request: Request
    let image: CGImage
  }

  var body: some View {
    GeometryReader { geometry in
      let longest = max(geometry.size.width, geometry.size.height) * displayScale
      let pixels = [96, 240, 360, 512, 720, 1024, 1280, 1600]
        .first { CGFloat($0) >= longest } ?? 1600
      let request = Request(source: ThumbnailRequest(file: file, revision: revision), pixels: pixels)
      ZStack {
        if let loaded, loaded.request.canDisplay(whileLoading: request) {
          Image(decorative: loaded.image, scale: 1).resizable().scaledToFit()
            .background { ThumbnailTransparencyBackground(image: loaded.image) }
        } else if failed == request || request.source.version == nil {
          UnavailableGalleryThumbnail(kind: .images, help: "无法预览图片")
        } else {
          WorkbenchGlyph(.photo, size: 24).foregroundStyle(.secondary)
        }
      }
      .frame(width: geometry.size.width, height: geometry.size.height)
      .accessibilityHidden(true)
      .task(id: request) {
        guard let file = request.source.file, request.source.version != nil else {
          loaded = nil
          return
        }
        if let loaded, loaded.request.canSatisfy(request) { return }
        let image = await pipeline.load(file, maxPixelSize: request.pixels, priority: priority)
        guard !Task.isCancelled else { return }
        loaded = image.map { Loaded(request: request, image: $0) }
        failed = image == nil ? request : nil
      }
      .onChange(of: priority) { _, next in
        guard next == .visible, loaded?.request.canSatisfy(request) != true else { return }
        // Keep the same subscriber while scrolling. Restarting its task could
        // cancel the last subscriber and decode the same image a second time.
        Task { await pipeline.bringForward(request.source, maxPixelSize: request.pixels) }
      }
    }
  }
}

struct ShelfThumbnail: View {
  let file: URL?
  let isLink: Bool
  var revision: UInt64 = 0
  @State private var thumbnail: CGImage?
  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 7).fill(.white.opacity(0.06))
      if let thumbnail {
        Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
      } else {
        WorkbenchGlyph(file != nil ? .document : isLink ? .link : .text).foregroundStyle(
          .purple)
      }
    }
    .frame(width: 34, height: 34).clipShape(RoundedRectangle(cornerRadius: 7))
    .task(id: ThumbnailRequest(file: file, revision: revision)) {
      thumbnail = nil
      guard let file else { return }
      let loaded = await ThumbnailPipeline.shared.load(file)
      if !Task.isCancelled { thumbnail = loaded }
    }
  }
}
