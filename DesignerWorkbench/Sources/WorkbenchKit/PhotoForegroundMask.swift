import CoreImage
import CoreImage.CIFilterBuiltins
import Vision

enum PhotoBackgroundError: LocalizedError {
  case noSubject, couldNotSeparate, tooLarge

  var errorDescription: String? {
    switch self {
    case .noSubject: "未识别到可分离的前景主体。"
    case .couldNotSeparate: "无法分离这张图片的前景。"
    case .tooLarge: "透明 PNG 超过灵感库的 100 MB 单文件上限。"
    }
  }
}

enum PhotoForegroundMask {
  static func separate(_ image: CIImage) throws -> CIImage {
    let image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    let handler = VNImageRequestHandler(ciImage: image, orientation: .up)
    let request = VNGenerateForegroundInstanceMaskRequest()
    try handler.perform([request])
    try Task.checkCancellation()
    guard let observation = request.results?.first, !observation.allInstances.isEmpty
    else { throw PhotoBackgroundError.noSubject }

    let pixels = try observation.generateScaledMaskForImage(forInstances: observation.allInstances, from: handler)
    let mask = CIImage(cvPixelBuffer: pixels, options: [.colorSpace: NSNull()])
    return try apply(mask, to: image)
  }

  static func apply(_ mask: CIImage, to image: CIImage) throws -> CIImage {
    guard mask.extent == image.extent else { throw PhotoBackgroundError.couldNotSeparate }
    let blend = CIFilter.blendWithMask()
    blend.inputImage = image
    blend.backgroundImage = CIImage(color: .clear).cropped(to: image.extent)
    blend.maskImage = mask
    guard let output = blend.outputImage else { throw PhotoBackgroundError.couldNotSeparate }
    return output.cropped(to: image.extent)
  }
}

final class PhotoBackgroundResult: Sendable {
  let original: PhotoStudioSource
  let preview: CGImage
  let file: URL
  let outputSummary: String

  init(original: PhotoStudioSource, preview: CGImage, file: URL, bytes: Int) {
    self.original = original
    self.preview = preview
    self.file = file
    let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    outputSummary = (original.frameCount > 1 ? "首帧透明 PNG" : "透明 PNG") + " · " + size
  }

  deinit {
    try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
  }
}
