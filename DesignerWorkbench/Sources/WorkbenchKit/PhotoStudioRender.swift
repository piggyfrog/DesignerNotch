import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import IslandCore
import UniformTypeIdentifiers

struct PhotoStudioEdits: Equatable, Sendable {
  var crop = PhotoCrop.full
  var exposure = 0.0
  var contrast = 0.0
  var highlights = 0.0
  var shadows = 0.0
  var hue = 0.0
  var saturation = 0.0

  var colorOnly: Self {
    var edits = self
    edits.crop = PhotoCrop.full
    return edits
  }
}

enum LibraryImageFormat: String, CaseIterable, Identifiable, Sendable {
  case png = "PNG", jpeg = "JPEG", heic = "HEIC", tiff = "TIFF"

  var id: Self { self }
  var suffix: String { self == .jpeg ? "jpg" : rawValue.lowercased() }
  var contentType: UTType {
    switch self {
    case .png: .png
    case .jpeg: .jpeg
    case .heic: .heic
    case .tiff: .tiff
    }
  }

  var compressionQuality: Double? {
    switch self {
    case .jpeg: 0.94
    case .heic: 0.92
    default: nil
    }
  }
}

enum PhotoStudioError: LocalizedError {
  case unreadable, sourceChanged, renderFailed, tooLarge

  var errorDescription: String? {
    switch self {
    case .unreadable: "无法读取这张图片。"
    case .sourceChanged: "原图已变动，请重新打开工作室。"
    case .renderFailed: "无法生成图片副本。"
    case .tooLarge: "编辑后的图片超过 100 MB。可以缩小裁切范围或选用 JPEG。"
    }
  }
}

struct PhotoStudioSource: Sendable {
  let thumbnail: CGImage
  let metadata: GalleryImageMetadata
  let version: ThumbnailFileVersion
  let frameCount: Int

  var size: CGSize { CGSize(width: metadata.pixelWidth, height: metadata.pixelHeight) }
}

actor PhotoStudioRenderer {
  private let context = CIContext(options: [.cacheIntermediates: false])
  private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

  func load(_ file: URL) throws -> PhotoStudioSource {
    guard let version = ThumbnailFileVersion.read(file), let metadata = ThumbnailLoader.metadata(file),
      let source = imageSource(file),
      let thumbnail = ThumbnailLoader.load(file, maxPixelSize: 1600)
    else { throw PhotoStudioError.unreadable }
    guard ThumbnailFileVersion.read(file) == version else { throw PhotoStudioError.sourceChanged }
    return PhotoStudioSource(thumbnail: thumbnail, metadata: metadata,
      version: version, frameCount: CGImageSourceGetCount(source))
  }

  func preview(_ source: CGImage, edits: PhotoStudioEdits) throws -> CGImage {
    try Task.checkCancellation()
    let input = CIImage(cgImage: source)
    return try render(input, edits: edits, colorSpace: rgbSpace(source), flattenAlpha: false)
  }

  func save(
    _ file: URL, version: ThumbnailFileVersion, edits: PhotoStudioEdits,
    format: LibraryImageFormat, to output: URL
  ) throws {
    try Task.checkCancellation()
    let (input, colorSpace) = try orientedInput(file, version: version)
    let result = try render(input, edits: edits, colorSpace: colorSpace, flattenAlpha: format == .jpeg)
    try write(result, format: format, to: output)
  }

  func removeBackground(from file: URL) throws -> PhotoBackgroundResult {
    let original = try load(file)
    try Task.checkCancellation()
    let (input, colorSpace) = try orientedInput(file, version: original.version)
    let foreground = try PhotoForegroundMask.separate(input)
    try Task.checkCancellation()
    guard let rendered = context.createCGImage(foreground, from: foreground.extent, format: .RGBA8,
      colorSpace: colorSpace)
    else { throw PhotoBackgroundError.couldNotSeparate }

    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("designer-notch-cutout-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    do {
      let output = folder.appendingPathComponent("Foreground.png")
      try write(rendered, format: .png, to: output)
      guard let preview = ThumbnailLoader.load(output, maxPixelSize: 1400)
      else { throw PhotoBackgroundError.couldNotSeparate }
      guard ThumbnailFileVersion.read(file) == original.version else { throw PhotoStudioError.sourceChanged }
      return PhotoBackgroundResult(original: original, preview: preview, file: output)
    } catch {
      try? FileManager.default.removeItem(at: folder)
      if case PhotoStudioError.tooLarge = error { throw PhotoBackgroundError.tooLarge }
      throw error
    }
  }

  private func orientedInput(_ file: URL, version: ThumbnailFileVersion) throws -> (CIImage, CGColorSpace) {
    guard ThumbnailFileVersion.read(file) == version else { throw PhotoStudioError.sourceChanged }
    guard let source = imageSource(file),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { throw PhotoStudioError.unreadable }
    guard ThumbnailFileVersion.read(file) == version else { throw PhotoStudioError.sourceChanged }
    let orientationValue = (properties[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
    let orientation = CGImagePropertyOrientation(rawValue: orientationValue) ?? .up
    return (CIImage(cgImage: image).oriented(orientation), rgbSpace(image))
  }

  private func write(_ image: CGImage, format: LibraryImageFormat, to output: URL) throws {
    try Task.checkCancellation()
    guard let destination = CGImageDestinationCreateWithURL(
      output as CFURL, format.contentType.identifier as CFString, 1, nil)
    else { throw PhotoStudioError.renderFailed }
    let options = format.compressionQuality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary }
    CGImageDestinationAddImage(destination, image, options)
    guard CGImageDestinationFinalize(destination) else { throw PhotoStudioError.renderFailed }
    guard let bytes = try output.resourceValues(forKeys: [.fileSizeKey]).fileSize,
      bytes <= ShelfLimits().maxFileBytes
    else { throw PhotoStudioError.tooLarge }
    try Task.checkCancellation()
  }

  private func imageSource(_ file: URL) -> CGImageSource? {
    CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
  }

  private func rgbSpace(_ image: CGImage) -> CGColorSpace {
    guard let space = image.colorSpace, space.model == .rgb else { return sRGB }
    return space
  }

  private func render(
    _ input: CIImage, edits: PhotoStudioEdits, colorSpace: CGColorSpace, flattenAlpha: Bool
  ) throws -> CGImage {
    let extent = input.extent
    let crop = PhotoCrop.pixelRect(edits.crop, size: extent.size)
    let region = crop.offsetBy(dx: extent.minX, dy: extent.minY)
    var image = input
    if edits.exposure != 0 {
      let filter = CIFilter.exposureAdjust()
      filter.inputImage = image
      filter.ev = Float(edits.exposure)
      image = filter.outputImage ?? image
    }
    if edits.highlights != 0 || edits.shadows != 0 {
      let filter = CIFilter.highlightShadowAdjust()
      filter.inputImage = image.clampedToExtent()
      filter.highlightAmount = Float(1 + edits.highlights / 100)
      filter.shadowAmount = Float(edits.shadows / 100)
      image = (filter.outputImage ?? image).cropped(to: extent)
    }
    if edits.hue != 0 {
      let filter = CIFilter.hueAdjust()
      filter.inputImage = image
      filter.angle = Float(edits.hue * .pi / 180)
      image = filter.outputImage ?? image
    }
    if edits.contrast != 0 || edits.saturation != 0 {
      let filter = CIFilter.colorControls()
      filter.inputImage = image
      filter.contrast = Float(1 + edits.contrast / 125)
      filter.saturation = Float(1 + edits.saturation / 100)
      image = filter.outputImage ?? image
    }
    if flattenAlpha {
      image = image.composited(over: CIImage(color: .white).cropped(to: region))
    }
    guard let rendered = context.createCGImage(image, from: region, format: .RGBA8, colorSpace: colorSpace)
    else { throw PhotoStudioError.renderFailed }
    return rendered
  }
}
