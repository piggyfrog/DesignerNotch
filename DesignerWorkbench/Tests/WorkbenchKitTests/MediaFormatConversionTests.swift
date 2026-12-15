import ImageIO
import IslandCore
import UniformTypeIdentifiers
import XCTest

@testable import WorkbenchKit

@MainActor final class MediaFormatConversionTests: XCTestCase {
  func testAnimatedConversionDisclosesFrameLossAndAlphaFlatteningBeforeConfirmation() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("animated.gif")
    let file = root.appendingPathComponent("still.png")
    let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(source as CFURL,
      UTType.gif.identifier as CFString, 2, nil))
    for i in [1, 99] {
      try TestRaster.writePNG(to: file, variant: i)
      let frame = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
      CGImageDestinationAddImageFromSource(destination, frame, 0, nil)
    }
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    let plan = try await MediaFormatConverter.prepare(file: source, kind: .images)
    XCTAssertEqual(plan.frameCount, 2)
    XCTAssertEqual(plan.warnings(for: .image(.png), destination: .replace), ["替换后仅保留首帧"])
    XCTAssertEqual(plan.warnings(for: .image(.png), destination: .copy), ["副本仅包含首帧"])
    let alpha = MediaConversionPlan(version: plan.version, formats: plan.formats, frameCount: 2, hasAlpha: true)
    XCTAssertEqual(alpha.warnings(for: .image(.jpeg), destination: .replace),
      ["替换后仅保留首帧", "透明区域将填充为白色"])
    XCTAssertEqual(MediaConversionDestination.replace.actionTitle(for: .video(.mp4)), "替换为 MP4")
    XCTAssertEqual(MediaConversionDestination.copy.actionTitle(for: .image(.jpeg)), "保存 JPEG 副本")

    let output = root.appendingPathComponent("converted.png")
    try await MediaFormatConverter.convert(file: source, version: plan.version, to: .image(.png), output: output)
    XCTAssertEqual(CGImageSourceGetCount(try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))), 1)
    XCTAssertEqual(CGImageSourceGetCount(try XCTUnwrap(CGImageSourceCreateWithURL(source as CFURL, nil))), 2)
  }

  func testImageConversionCanCopyOrReplaceWhileKeepingFolderAndPin() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let input = root.appendingPathComponent("样例.png")
    try TestRaster.writePNG(to: input)
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    let original = try XCTUnwrap(model.saveImportedFile(input)?.item)
    let file = try XCTUnwrap(model.url(for: original))
    XCTAssertTrue(model.pin(original))
    let folders = InspirationFolders(model: model)
    let folder = try folders.save(name: "测试", description: "")
    try folders.move([original.id], into: folder)

    let plan = try await MediaFormatConverter.prepare(file: file, kind: .images)
    XCTAssertTrue(plan.formats.contains(.image(.jpeg)))
    XCTAssertFalse(plan.formats.contains(.image(.png)))
    let output = root.appendingPathComponent("changed.jpg")
    try await MediaFormatConverter.convert(file: file, version: plan.version, to: .image(.jpeg), output: output)
    let encoded = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
    XCTAssertEqual(CGImageSourceGetType(encoded) as String?, LibraryImageFormat.jpeg.contentType.identifier)
    let copy = try model.commitFormatConversion(output, item: original, version: plan.version, destination: .copy)
    XCTAssertNotEqual(copy.item.id, original.id)
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    XCTAssertEqual(copy.item.title, "样例.jpg")
    let replacement = try model.commitFormatConversion(output, item: original, version: plan.version,
      destination: .replace)
    XCTAssertFalse(replacement.cleanupIncomplete)
    XCTAssertEqual(replacement.item.id, original.id)
    XCTAssertEqual(folders.folderID(for: replacement.item.id), folder.id)
    XCTAssertEqual(model.pinnedImages.first?.title, "样例.jpg")
    XCTAssertNotNil(model.pinnedFile(original.id))
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: input.path))
    XCTAssertThrowsError(try model.commitFormatConversion(output, item: original, version: plan.version,
      destination: .replace))
  }
}
