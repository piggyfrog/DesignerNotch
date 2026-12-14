import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import WorkbenchKit

@MainActor final class PhotoStudioTests: XCTestCase {
  func testCropPresetAndCornerKeepAspectAndAnchorWithinImage() {
    let pixels = CGSize(width: 600, height: 400)
    let ratio = PhotoCropPreset.square.normalizedRatio(for: pixels)!
    let centered = PhotoCrop.centered(ratio: ratio, about: CGPoint(x: 0.5, y: 0.5))
    let crop = PhotoCrop.resize(centered, corner: .topLeft,
      by: CGSize(width: 0.23, height: 0.3), ratio: ratio)
    let moved = PhotoCrop.move(crop, by: CGSize(width: -10, height: 10))

    XCTAssertEqual(Double(crop.maxX), Double(centered.maxX), accuracy: 0.0001)
    XCTAssertEqual(Double(crop.maxY), Double(centered.maxY), accuracy: 0.0001)
    XCTAssertEqual(Double(crop.width / crop.height), Double(ratio), accuracy: 0.0001)
    XCTAssertEqual(moved.minX, 0)
    XCTAssertEqual(Double(moved.maxY), 1, accuracy: 0.0001)
    XCTAssertEqual(PhotoCrop.pixelRect(CGRect(x: 0, y: 0, width: 1, height: 0.25), size: pixels),
      CGRect(x: 0, y: 300, width: 600, height: 100))
  }

  func testEditedCopyUsesOrientedSourceResolutionAndLeavesOriginalBytes() async throws {
    let root = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("source.jpg")
    let bitmap = try XCTUnwrap(CGContext(data: nil, width: 3200, height: 800, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    bitmap.setFillColor(CGColor(red: 0.9, green: 0.25, blue: 0.15, alpha: 1))
    bitmap.fill(CGRect(x: 0, y: 0, width: 3200, height: 800))
    let destination = try XCTUnwrap(
      CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try XCTUnwrap(bitmap.makeImage()),
      [kCGImagePropertyOrientation: 6] as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(destination))

    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    let original = try XCTUnwrap(model.saveImportedFile(file)?.item)
    let stored = try XCTUnwrap(model.url(for: original))
    let originalBytes = try Data(contentsOf: stored)
    let renderer = PhotoStudioRenderer()
    let source = try await renderer.load(stored)
    XCTAssertEqual(source.size, CGSize(width: 800, height: 3200))
    XCTAssertLessThan(source.thumbnail.height, 3200)
    var edits = PhotoStudioEdits()
    edits.crop = CGRect(x: 0, y: 0.125, width: 1, height: 0.75)
    edits.saturation = -100
    let output = root.appendingPathComponent("adjusted.png")
    try await renderer.save(stored, version: source.version, edits: edits, format: .png, to: output)
    let edited = try XCTUnwrap(model.saveImportedFile(output, title: "参考图 - 编辑.png", editedCopy: true)?.item)
    let editedFile = try XCTUnwrap(model.url(for: edited))
    let metadata = try XCTUnwrap(ThumbnailLoader.metadata(editedFile))
    XCTAssertEqual(metadata.pixelWidth, 800)
    XCTAssertEqual(metadata.pixelHeight, 2400)
    XCTAssertEqual(edited.title, "参考图 - 编辑.png")
    XCTAssertFalse(edited.needsImageContentTitle)
    XCTAssertNotEqual(edited.id, original.id)
    XCTAssertEqual(try Data(contentsOf: stored), originalBytes)

    let pixels = try XCTUnwrap(ThumbnailLoader.load(editedFile, maxPixelSize: 20))
    let sampler = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
      bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    sampler.draw(pixels, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let sample = try XCTUnwrap(sampler.data).assumingMemoryBound(to: UInt8.self)
    XCTAssertLessThanOrEqual(abs(Int(sample[0]) - Int(sample[1])), 2)
    XCTAssertLessThanOrEqual(abs(Int(sample[0]) - Int(sample[2])), 2)
  }

  func testExplicitCopyCreatesIndependentItemEvenWhenPixelsMatch() throws {
    let root = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("sample.png")
    try TestRaster.writePNG(to: file)
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    let first = try XCTUnwrap(model.saveImportedFile(file))
    let edited = try XCTUnwrap(model.saveImportedFile(file, title: "样例 - 编辑.png", editedCopy: true))
    XCTAssertFalse(edited.wasDuplicate)
    XCTAssertNotEqual(first.item.id, edited.item.id)
    XCTAssertEqual(edited.item.title, "样例 - 编辑.png")
    XCTAssertFalse(edited.item.needsImageContentTitle)
  }

  func testRotationAndFlipApplyBeforeTheCrop() async throws {
    let source = try bitmap(width: 80, height: 40) {
      $0.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
      $0.fill(CGRect(x: 0, y: 0, width: 80, height: 20))
      $0.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
      $0.fill(CGRect(x: 0, y: 20, width: 80, height: 20))
    }
    var edits = PhotoStudioEdits()
    edits.quarterTurns = 1
    edits.flipHorizontal = true
    edits.crop = CGRect(x: 0, y: 0, width: 0.5, height: 1)

    let renderer = PhotoStudioRenderer()
    let preview = try await renderer.preview(source, edits: edits)
    XCTAssertEqual(edits.orientedSize(CGSize(width: 80, height: 40)), CGSize(width: 40, height: 80))
    XCTAssertEqual(CGSize(width: preview.width, height: preview.height), CGSize(width: 20, height: 80))
    let color = try pixel(in: preview, x: 10, y: 40)
    XCTAssertGreaterThan(color[0], 250)
    XCTAssertLessThan(color[2], 5)

    edits.straighten = 15
    let level = try await renderer.preview(source, edits: edits.withoutCrop)
    XCTAssertEqual(CGSize(width: level.width, height: level.height), CGSize(width: 40, height: 80))
    XCTAssertEqual(try pixel(in: level, x: 0, y: 0)[3], 255)
    XCTAssertEqual(try pixel(in: level, x: 39, y: 79)[3], 255)
  }

  func testWhiteBalanceAndHighlightsRespondInBothDirections() async throws {
    let source = try bitmap(width: 64, height: 64) {
      $0.setFillColor(red: 0.7, green: 0.7, blue: 0.7, alpha: 1)
      $0.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
    }
    let renderer = PhotoStudioRenderer()
    let neutral = try pixel(in: source, x: 32, y: 32)
    var edits = PhotoStudioEdits()
    edits.temperature = 70
    let warm = try await renderer.preview(source, edits: edits)
    let warmPixel = try pixel(in: warm, x: 32, y: 32)
    XCTAssertGreaterThan(warmPixel[0], warmPixel[2] + 10)
    edits.temperature = -70
    let cool = try await renderer.preview(source, edits: edits)
    let coolPixel = try pixel(in: cool, x: 32, y: 32)
    XCTAssertGreaterThan(coolPixel[2], coolPixel[0] + 10)

    edits.temperature = 0
    edits.tint = 75
    let pink = try await renderer.preview(source, edits: edits)
    let pinkPixel = try pixel(in: pink, x: 32, y: 32)
    XCTAssertGreaterThan(min(pinkPixel[0], pinkPixel[2]), pinkPixel[1] + 5)

    edits.tint = 0
    edits.highlights = 100
    let raised = try await renderer.preview(source, edits: edits)
    XCTAssertGreaterThan(try pixel(in: raised, x: 32, y: 32)[1], neutral[1] + 8)
    edits.highlights = -100
    let recovered = try await renderer.preview(source, edits: edits)
    XCTAssertLessThan(try pixel(in: recovered, x: 32, y: 32)[1], neutral[1] - 8)
  }

  func testTextureAndVignetteChangePixelsWithoutChangingAlpha() async throws {
    let source = try bitmap(width: 80, height: 60) {
      $0.setFillColor(red: 0.45, green: 0.45, blue: 0.45, alpha: 0.5)
      $0.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
      $0.setBlendMode(.copy)
      $0.setFillColor(red: 0.7, green: 0.7, blue: 0.7, alpha: 0.5)
      $0.fill(CGRect(x: 0, y: 0, width: 40, height: 60))
    }
    let renderer = PhotoStudioRenderer()
    var edits = PhotoStudioEdits()
    edits.texture = -100
    let softer = try await renderer.preview(source, edits: edits)
    let nearEdge = try pixel(in: source, x: 41, y: 30)
    let softPixel = try pixel(in: softer, x: 41, y: 30)
    XCTAssertGreaterThan(softPixel[1], nearEdge[1] + 3)
    XCTAssertEqual(Double(softPixel[3]), Double(nearEdge[3]), accuracy: 1)

    edits.texture = 0
    let corner = try pixel(in: source, x: 76, y: 3)
    edits.vignette = -80
    let darkEdges = try await renderer.preview(source, edits: edits)
    let darkPixel = try pixel(in: darkEdges, x: 76, y: 3)
    XCTAssertLessThan(darkPixel[1], corner[1] - 8)
    XCTAssertEqual(Double(darkPixel[3]), Double(corner[3]), accuracy: 1)
    edits.vignette = 80
    let lightEdges = try await renderer.preview(source, edits: edits)
    XCTAssertGreaterThan(try pixel(in: lightEdges, x: 76, y: 3)[1], corner[1] + 8)
  }

  private func bitmap(width: Int, height: Int, paint: (CGContext) -> Void) throws -> CGImage {
    let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    paint(context)
    return try XCTUnwrap(context.makeImage())
  }

  private func pixel(in image: CGImage, x: Int, y: Int) throws -> [Int] {
    let sample = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
    let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
      bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
    return (0..<4).map { Int(bytes[$0]) }
  }

  private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
  }
}
