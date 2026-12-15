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
  var whites = 0.0
  var blacks = 0.0
  var curveShadows = 0.0
  var curveDarks = 0.0
  var curveLights = 0.0
  var curveHighlights = 0.0
  var temperature = 0.0
  var tint = 0.0
  var hue = 0.0
  var vibrance = 0.0
  var saturation = 0.0
  var monochrome = false
  var colorMixer: [PhotoColorBand: PhotoColorAdjustment] = [:]
  var texture = 0.0
  var clarity = 0.0
  var sharpening = 0.0
  var noiseReduction = 0.0
  var vignette = 0.0
  var quarterTurns = 0
  var flipHorizontal = false
  var flipVertical = false
  var straighten = 0.0

  var withoutCrop: Self {
    var edits = self
    edits.crop = PhotoCrop.full
    return edits
  }

  var toneCurvePoints: [CGPoint] {
    [
      .zero,
      CGPoint(x: 0.25, y: 0.25 + (0.12 * curveShadows + 0.06 * curveDarks) / 100),
      CGPoint(x: 0.50, y: 0.50 + (0.09 * curveDarks + 0.09 * curveLights) / 100),
      CGPoint(x: 0.75, y: 0.75 + (0.06 * curveLights + 0.12 * curveHighlights) / 100),
      CGPoint(x: 1, y: 1),
    ]
  }

  func orientedSize(_ size: CGSize) -> CGSize {
    quarterTurns.isMultiple(of: 2) ? size : CGSize(width: size.height, height: size.width)
  }

  fileprivate var orientation: CGImagePropertyOrientation {
    switch (quarterTurns % 4 + 4) % 4 {
    case 1: .right
    case 2: .down
    case 3: .left
    default: .up
    }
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

  func preview(_ source: CGImage, edits: PhotoStudioEdits, referenceSize: CGSize? = nil) throws -> CGImage {
    try Task.checkCancellation()
    let input = CIImage(cgImage: source)
    let referenceWidth = referenceSize?.width ?? input.extent.width
    let referenceHeight = referenceSize?.height ?? input.extent.height
    let scale = min(input.extent.width / max(1, referenceWidth), input.extent.height / max(1, referenceHeight))
    return try render(input, edits: edits, colorSpace: rgbSpace(source), flattenAlpha: false,
      detailScale: scale)
  }

  func save(
    _ file: URL, version: ThumbnailFileVersion, edits: PhotoStudioEdits,
    format: LibraryImageFormat, to output: URL
  ) throws {
    try Task.checkCancellation()
    let (input, colorSpace) = try orientedInput(file, version: version)
    let result = try render(input, edits: edits, colorSpace: colorSpace, flattenAlpha: format == .jpeg)
    _ = try write(result, format: format, to: output)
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
      let bytes = try write(rendered, format: .png, to: output)
      guard let preview = ThumbnailLoader.load(output, maxPixelSize: 1400)
      else { throw PhotoBackgroundError.couldNotSeparate }
      guard ThumbnailFileVersion.read(file) == original.version else { throw PhotoStudioError.sourceChanged }
      return PhotoBackgroundResult(original: original, preview: preview, file: output, bytes: bytes)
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

  private func write(_ image: CGImage, format: LibraryImageFormat, to output: URL) throws -> Int {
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
    return bytes
  }

  private func imageSource(_ file: URL) -> CGImageSource? {
    CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
  }

  private func rgbSpace(_ image: CGImage) -> CGColorSpace {
    guard let space = image.colorSpace, space.model == .rgb else { return sRGB }
    return space
  }

  private func render(
    _ input: CIImage, edits: PhotoStudioEdits, colorSpace: CGColorSpace, flattenAlpha: Bool,
    detailScale: CGFloat = 1
  ) throws -> CGImage {
    var image = transform(input, edits: edits)
    let extent = image.extent
    let crop = PhotoCrop.pixelRect(edits.crop, size: extent.size)
    let region = crop.offsetBy(dx: extent.minX, dy: extent.minY)
    image = whiteBalance(image, edits: edits)
    image = adjustTone(image, edits: edits)
    image = adjustColor(image, edits: edits)
    image = adjustDetail(image, edits: edits, scale: detailScale)
    if edits.vignette != 0 { image = vignette(image, region: region, amount: edits.vignette) }
    if flattenAlpha {
      image = image.composited(over: CIImage(color: .white).cropped(to: region))
    }
    try Task.checkCancellation()
    guard let rendered = context.createCGImage(image, from: region, format: .RGBA8, colorSpace: colorSpace)
    else { throw PhotoStudioError.renderFailed }
    return rendered
  }

  private func transform(_ input: CIImage, edits: PhotoStudioEdits) -> CIImage {
    var image = input.oriented(edits.orientation)
    if edits.flipHorizontal { image = image.oriented(.upMirrored) }
    if edits.flipVertical { image = image.oriented(.downMirrored) }
    let origin = image.extent.origin
    image = image.transformed(by: CGAffineTransform(translationX: -origin.x, y: -origin.y))
    guard edits.straighten != 0 else { return image }
    let extent = image.extent
    let angle = CGFloat(-edits.straighten * .pi / 180)
    let cosine = cos(angle)
    let sine = sin(angle)
    let aspect = extent.width / extent.height
    // Scale until the inverse-rotated output frame fits entirely inside the source.
    let scale = abs(cosine) + abs(sine) * max(aspect, 1 / aspect)
    let center = CGPoint(x: extent.midX, y: extent.midY)
    let a = cosine * scale
    let b = sine * scale
    let transform = CGAffineTransform(a: a, b: b, c: -b, d: a,
      tx: center.x - a * center.x + b * center.y,
      ty: center.y - b * center.x - a * center.y)
    return image.clampedToExtent().transformed(by: transform).cropped(to: extent)
  }

  private func whiteBalance(_ image: CIImage, edits: PhotoStudioEdits) -> CIImage {
    guard edits.temperature != 0 || edits.tint != 0 else { return image }
    let filter = CIFilter.temperatureAndTint()
    filter.inputImage = image
    filter.neutral = CIVector(x: 6500, y: 0)
    filter.targetNeutral = CIVector(x: 6500 - edits.temperature * 24, y: -edits.tint * 0.45)
    return filter.outputImage ?? image
  }

  private func adjustTone(_ input: CIImage, edits: PhotoStudioEdits) -> CIImage {
    var image = input
    if edits.exposure != 0 {
      let filter = CIFilter.exposureAdjust()
      filter.inputImage = image
      filter.ev = Float(edits.exposure)
      image = filter.outputImage ?? image
    }
    if edits.highlights < 0 || edits.shadows != 0 {
      let filter = CIFilter.highlightShadowAdjust()
      filter.inputImage = image.clampedToExtent()
      filter.highlightAmount = Float(1 + min(0, edits.highlights / 100))
      filter.shadowAmount = Float(edits.shadows / 100)
      image = (filter.outputImage ?? image).cropped(to: input.extent)
    }
    if edits.highlights > 0 {
      let strength = edits.highlights / 100
      image = applyCurve([
        .zero, CGPoint(x: 0.25, y: 0.25),
        CGPoint(x: 0.50, y: 0.50 + strength * 0.025),
        CGPoint(x: 0.75, y: 0.75 + strength * 0.14), CGPoint(x: 1, y: 1),
      ], to: image)
    }
    if edits.contrast != 0 {
      let filter = CIFilter.colorControls()
      filter.inputImage = image
      filter.contrast = Float(1 + edits.contrast / 125)
      image = filter.outputImage ?? image
    }
    if edits.blacks != 0 || edits.whites != 0 {
      let black = edits.blacks / 100
      let white = edits.whites / 100
      let levels = [
        CGPoint(x: max(0, -black * 0.16), y: max(0, black * 0.16)),
        CGPoint(x: 0.25, y: 0.25 + black * 0.06),
        CGPoint(x: 0.50, y: 0.50),
        CGPoint(x: 0.75, y: 0.75 + white * 0.06),
        CGPoint(x: 1 - max(0, white * 0.16), y: 1 + min(0, white * 0.16)),
      ]
      image = applyCurve(levels, to: image)
    }
    if edits.curveShadows != 0 || edits.curveDarks != 0 || edits.curveLights != 0 || edits.curveHighlights != 0 {
      image = applyCurve(edits.toneCurvePoints, to: image)
    }
    return image
  }

  private func applyCurve(_ points: [CGPoint], to image: CIImage) -> CIImage {
    let filter = CIFilter.toneCurve()
    filter.inputImage = image
    filter.point0 = points[0]
    filter.point1 = points[1]
    filter.point2 = points[2]
    filter.point3 = points[3]
    filter.point4 = points[4]
    return filter.outputImage ?? image
  }

  private func adjustColor(_ input: CIImage, edits: PhotoStudioEdits) -> CIImage {
    var image = input
    if !edits.colorMixer.isEmpty {
      image = PhotoColorMixer.apply(to: image, adjustments: edits.colorMixer)
    }
    if edits.hue != 0 {
      let filter = CIFilter.hueAdjust()
      filter.inputImage = image
      filter.angle = Float(edits.hue * .pi / 180)
      image = filter.outputImage ?? image
    }
    if edits.vibrance != 0 && !edits.monochrome {
      let filter = CIFilter.vibrance()
      filter.inputImage = image
      filter.amount = Float(edits.vibrance / 100)
      image = filter.outputImage ?? image
    }
    if edits.saturation != 0 || edits.monochrome {
      let filter = CIFilter.colorControls()
      filter.inputImage = image
      filter.saturation = edits.monochrome ? 0 : Float(1 + edits.saturation / 100)
      image = filter.outputImage ?? image
    }
    return image
  }

  private func adjustDetail(_ input: CIImage, edits: PhotoStudioEdits, scale: CGFloat) -> CIImage {
    guard edits.noiseReduction > 0 || edits.texture != 0 || edits.clarity != 0 || edits.sharpening > 0
    else { return input }
    var image = input
    let extent = input.extent
    if edits.noiseReduction > 0 {
      let filter = CIFilter.noiseReduction()
      filter.inputImage = image.clampedToExtent()
      filter.noiseLevel = Float(edits.noiseReduction * 0.00055)
      filter.sharpness = 0
      image = (filter.outputImage ?? image).cropped(to: extent)
    }
    if edits.texture != 0 {
      image = localContrast(image, radius: max(0.6, 4 * scale), intensity: edits.texture * 0.008)
    }
    if edits.clarity != 0 {
      let radius = min(extent.width, extent.height) * 0.025
      image = localContrast(image, radius: max(1, radius), intensity: edits.clarity * 0.007)
    }
    if edits.sharpening > 0 {
      let filter = CIFilter.sharpenLuminance()
      filter.inputImage = image.clampedToExtent()
      filter.radius = Float(max(0.5, 1.5 * scale))
      filter.sharpness = Float(edits.sharpening * 0.015)
      image = (filter.outputImage ?? image).cropped(to: extent)
    }
    return preservingAlpha(of: input, in: image)
  }

  private func localContrast(_ image: CIImage, radius: CGFloat, intensity: Double) -> CIImage {
    if intensity < 0 {
      let blur = CIFilter.gaussianBlur()
      blur.inputImage = image.clampedToExtent()
      blur.radius = Float(radius)
      guard let softened = blur.outputImage?.cropped(to: image.extent) else { return image }
      let blend = CIFilter.dissolveTransition()
      blend.inputImage = image
      blend.targetImage = softened
      blend.time = Float(-intensity)
      return blend.outputImage ?? image
    }
    let filter = CIFilter.unsharpMask()
    filter.inputImage = image.clampedToExtent()
    filter.radius = Float(radius)
    filter.intensity = Float(intensity)
    return (filter.outputImage ?? image).cropped(to: image.extent)
  }

  private func preservingAlpha(of original: CIImage, in image: CIImage) -> CIImage {
    let opaque = CIFilter.colorMatrix()
    opaque.inputImage = image
    opaque.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
    opaque.biasVector = CIVector(x: 0, y: 0, z: 0, w: 1)
    let blend = CIFilter.blendWithAlphaMask()
    blend.inputImage = opaque.outputImage
    blend.backgroundImage = CIImage(color: .clear).cropped(to: original.extent)
    blend.maskImage = original
    return blend.outputImage ?? image
  }

  private func vignette(_ image: CIImage, region: CGRect, amount: Double) -> CIImage {
    let filter = CIFilter.vignetteEffect()
    filter.inputImage = image.cropped(to: region)
    filter.center = CGPoint(x: region.midX, y: region.midY)
    filter.radius = Float(min(region.width, region.height) * 0.42)
    filter.intensity = Float(-amount * 0.0035)
    return filter.outputImage ?? image
  }
}
