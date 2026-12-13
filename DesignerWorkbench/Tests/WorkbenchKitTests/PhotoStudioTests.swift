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

  private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
  }
}
