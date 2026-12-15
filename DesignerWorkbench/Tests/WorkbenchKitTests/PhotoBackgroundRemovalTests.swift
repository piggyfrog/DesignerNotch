import AppKit
import CoreImage
import XCTest

@testable import WorkbenchKit

final class PhotoBackgroundRemovalTests: XCTestCase {
  @MainActor func testCutoutInfoDescribesEncodedCopyAndFirstFrameWithoutTouchingOriginal() async throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: root) }
    let original = root.appendingPathComponent("original.png")
    try TestRaster.writePNG(to: original, width: 101, height: 61)
    let data = try Data(contentsOf: original)
    let raw = try await PhotoStudioRenderer().load(original)
    for count in [1, 3] {
      let working = root.appendingPathComponent(UUID().uuidString)
      try files.createDirectory(at: working, withIntermediateDirectories: false)
      let output = working.appendingPathComponent("Foreground.png")
      try TestRaster.writePNG(to: output, variant: 5)
      let bytes = try Data(contentsOf: output).count
      let source = PhotoStudioSource(thumbnail: raw.thumbnail, metadata: raw.metadata, version: raw.version,
        frameCount: count)
      var result: PhotoBackgroundResult? = PhotoBackgroundResult(original: source, preview: raw.thumbnail,
        file: output, bytes: bytes)
      let summary = try XCTUnwrap(result?.outputSummary)
      XCTAssertEqual(summary.contains("首帧"), count > 1)
      XCTAssertTrue(summary.contains("透明 PNG"))
      XCTAssertTrue(summary.contains(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)))
      result = nil
      XCTAssertFalse(files.fileExists(atPath: working.path))
      XCTAssertEqual(try Data(contentsOf: original), data)
    }
  }

  func testMaskPreservesForegroundAlphaAndClearsBackground() throws {
    let bounds = CGRect(x: 0, y: 0, width: 4, height: 2)
    let subject = CIImage(color: CIColor(red: 0.85, green: 0.3, blue: 0.25, alpha: 0.5))
      .cropped(to: bounds)
    let keepLeft = CIImage(color: .white)
      .cropped(to: CGRect(x: 0, y: 0, width: 2, height: 2))
      .composited(over: CIImage(color: .black).cropped(to: bounds))
    let cutout = try PhotoForegroundMask.apply(keepLeft, to: subject)
    XCTAssertEqual(cutout.extent, bounds)

    var bytes = [UInt8](repeating: 255, count: 32)
    let context = CIContext(options: [.useSoftwareRenderer: true])
    bytes.withUnsafeMutableBytes { buffer in
      if let address = buffer.baseAddress {
        context.render(cutout, toBitmap: address, rowBytes: 16, bounds: bounds, format: .RGBA8,
          colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
      }
    }
    XCTAssertEqual(Double(bytes[3]), 128, accuracy: 1)
    XCTAssertEqual(bytes[15], 0)
    XCTAssertEqual(bytes[31], 0)
  }

  @MainActor func testImageCopyKeepsTransparentPixelsAndRejectsInvalidInputBeforeClearing() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let image = CIImage(color: CIColor(red: 1, green: 0, blue: 0, alpha: 0.5))
      .cropped(to: CGRect(x: 0, y: 0, width: 8, height: 4))
    let context = CIContext(options: [.useSoftwareRenderer: true])
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let png = try XCTUnwrap(context.pngRepresentation(of: image, format: .RGBA8, colorSpace: space))
    try ClipboardWriter.writeImage(png, to: board)
    let copied = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(board.data(forType: .png))))
    let color = try XCTUnwrap(copied.colorAt(x: 0, y: 0))
    XCTAssertEqual(color.alphaComponent, 0.5, accuracy: 0.01)
    let revision = board.changeCount
    XCTAssertThrowsError(try ClipboardWriter.writeImage(Data("broken".utf8), to: board))
    XCTAssertEqual(board.changeCount, revision)
  }

  func testMaskMustMatchOrientedSourceBounds() {
    let source = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 40, height: 20))
    let mask = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 20, height: 40))
    XCTAssertThrowsError(try PhotoForegroundMask.apply(mask, to: source))
  }
}
