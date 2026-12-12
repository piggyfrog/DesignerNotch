import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import WorkbenchKit

final class ThumbnailTests: XCTestCase {
  @MainActor func testGalleryMetadataUsesDisplayedOrientationAndRejectsInvalidImages()
    async throws
  {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("rotated.jpg")
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: 640, height: 320, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.5, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 640, height: 320))
    let destination = try XCTUnwrap(
      CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(
      destination, try XCTUnwrap(context.makeImage()),
      [kCGImagePropertyOrientation: 6] as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(destination))

    let pipeline = ThumbnailPipeline()
    let metadata = await pipeline.metadata(file)
    let size = try XCTUnwrap(metadata)
    XCTAssertEqual(size.pixelWidth, 320)
    XCTAssertEqual(size.pixelHeight, 640)
    XCTAssertEqual(size.aspectRatio, 0.5)
    let rendered = await pipeline.load(file, maxPixelSize: 360)
    let thumbnail = try XCTUnwrap(rendered)
    XCTAssertEqual(thumbnail.width, 180)
    XCTAssertEqual(thumbnail.height, 360)

    try Data("unreadable image".utf8).write(to: file, options: .atomic)
    let invalid = await pipeline.metadata(file)
    XCTAssertNil(invalid, "Replacing a file must not reuse metadata from its previous version")
  }

  func testOnlyLocalRasterImageIsDownsampled() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("test.png")
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: 256, height: 128, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 0.5, green: 0.2, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 256, height: 128))
    let image = try XCTUnwrap(context.makeImage())
    let destination = try XCTUnwrap(
      CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    let thumbnail = try XCTUnwrap(ThumbnailLoader.load(file))
    XCTAssertLessThanOrEqual(thumbnail.width, 96)
    XCTAssertLessThanOrEqual(thumbnail.height, 96)
    let other = root.appendingPathComponent("not-an-image.txt")
    try Data("disposable".utf8).write(to: other)
    XCTAssertNil(ThumbnailLoader.load(other))
  }
  func testCommonBMPReferenceCanBeDownsampled() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("TEST.bmp")
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: 32, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(red: 0.2, green: 0.3, blue: 0.7, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 32, height: 16))
    let destination = try XCTUnwrap(
      CGImageDestinationCreateWithURL(file as CFURL, UTType.bmp.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    XCTAssertNotNil(ThumbnailLoader.load(file))
  }

}
