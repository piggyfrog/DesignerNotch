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
    let output = directory.appendingPathComponent(id.uuidString + ".png")
    guard !FileManager.default.fileExists(atPath: output.path),
      let destination = CGImageDestinationCreateWithURL(
        output as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteFileExists) }
    CGImageDestinationAddImage(destination, thumbnail, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: output.path)
    let data = try Data(contentsOf: output)
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    return Self(
      id: id.uuidString, title: title, path: output.path, sourceWidth: sw, sourceHeight: sh,
      width: thumbnail.width, height: thumbnail.height, sha256: digest)
  }
}
