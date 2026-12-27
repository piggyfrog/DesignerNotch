import Foundation
import IslandCore
import XCTest

@testable import WorkbenchKit

final class LibraryPackageTests: XCTestCase {
  private func temporary() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    return root
  }

  private func library(in folder: URL) throws -> (URL, ShelfItem) {
    let root = folder.appendingPathComponent("library")
    let shelf = try ShelfStore(root: root.appendingPathComponent("Shelf"), limits: .library)
    let image = folder.appendingPathComponent("测试图片.png")
    try Data("portable library media".utf8).write(to: image)
    let item = try shelf.importCopy(from: image, imageOrigin: .file).item
    let pins = try PinnedImageStore(file: root.appendingPathComponent("pinned-images.json"))
    try pins.add(id: item.id, title: item.title)
    return (root, item)
  }

  func testPortablePackageRoundTripPreservesMediaAndMetadataWithoutModelWeights() throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (root, item) = try library(in: folder)
    let models = root.appendingPathComponent("LocalModels")
    try FileManager.default.createDirectory(at: models, withIntermediateDirectories: false)
    try Data("excluded".utf8).write(to: models.appendingPathComponent("model"))
    let package = folder.appendingPathComponent("我的灵感库.designerpack")
    let exported = try LibraryPackage.create(from: root, at: package)
    XCTAssertEqual(exported.itemCount, 1)
    XCTAssertEqual(exported.root, package)
    XCTAssertEqual(try Data(contentsOf: package).prefix(4), Data([0x50, 0x4b, 3, 4]))
    let inspected = try LibraryPackage.inspect(package)
    XCTAssertEqual(inspected.itemCount, 1)
    XCTAssertEqual(inspected.root, package)
    let restored = folder.appendingPathComponent("restored")
    XCTAssertEqual(try LibraryPackage.restore(from: package, at: restored).itemCount, 1)
    let reopened = try ShelfStore(root: restored.appendingPathComponent("Shelf"), limits: .library,
      createIfMissing: false, writeAccess: { false })
    XCTAssertEqual(reopened.items, [item])
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(reopened.fileURL(for: item))), Data("portable library media".utf8))
    XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("pinned-images.json")),
      try Data(contentsOf: restored.appendingPathComponent("pinned-images.json")))
    XCTAssertFalse(FileManager.default.fileExists(atPath: restored.appendingPathComponent("LocalModels").path))
    XCTAssertFalse(LibraryArchive.isBackup(restored))
  }

  @MainActor func testSnapshotNoticeCoversRecordsOutsideTheVisibleGallery() throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (root, _) = try library(in: folder)
    let clipboard = try ClipboardLibraryStore(root: root.appendingPathComponent("ClipboardLibrary"))
    let clip = try clipboard.addText("private fixture")
    let shelf = try ShelfStore(root: root.appendingPathComponent("Shelf"), limits: .library,
      keepsDeletedItems: true)
    let image = folder.appendingPathComponent("hidden.png")
    try TestRaster.writePNG(to: image)
    let url = try XCTUnwrap(URL(string: "https://example.invalid/source"))
    let hidden = try shelf.importCopy(from: image, imageOrigin: .web, sourceURL: url).item
    try shelf.remove(hidden)

    let package = folder.appendingPathComponent("archive.designerpack")
    let restored = folder.appendingPathComponent("restored")
    XCTAssertEqual(try LibraryPackage.create(from: root, at: package).itemCount, 1)
    _ = try LibraryPackage.restore(from: package, at: restored)
    let restoredClipboard = try ClipboardLibraryStore(root: restored.appendingPathComponent("ClipboardLibrary"),
      create: false, mayWrite: { false })
    XCTAssertEqual(restoredClipboard.shelf.items, [clip])
    let reopened = try ShelfStore(root: restored.appendingPathComponent("Shelf"), limits: .library,
      createIfMissing: false, keepsDeletedItems: true, writeAccess: { false })
    XCTAssertEqual(reopened.deletedItems.first?.item.sourceURL, url)
    for help in [LibraryManagement.packageHelp, LibraryManagement.backupHelp] {
      for category in ["剪贴板", "最近删除", "隐藏链接", "来源网址"] { XCTAssertTrue(help.contains(category)) }
      XCTAssertFalse(help.contains("private fixture"))
      XCTAssertFalse(help.contains(url.absoluteString))
    }
  }

  func testHiddenLinksAreCountedSeparatelyInThePreviewAndAfterRestore() throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (source, image) = try library(in: folder)
    let first = try LibraryArchive.inspect(source)
    XCTAssertEqual(first.hiddenLinkCount, 0)
    XCTAssertEqual(first.countDescription, "1 项素材")
    let note = ShelfItem(title: "说明", text: "设计手稿")
    let hidden = ShelfItem(title: "旧网页", text: "https://example.invalid/private")
    let original = try JSONEncoder().encode([image, note, hidden])
    try original.write(to: source.appendingPathComponent("Shelf/shelf.json"))
    let backup = folder.appendingPathComponent("copy.designerlibrary")
    let package = folder.appendingPathComponent("copy.designerpack")
    let restored = folder.appendingPathComponent("reopened")
    let summaries = try [
      LibraryArchive.inspect(source),
      LibraryArchive.create(from: source, at: backup),
      LibraryArchive.restore(from: backup, at: folder.appendingPathComponent("from-backup")),
      LibraryPackage.create(from: source, at: package),
      LibraryPackage.inspect(package),
      LibraryPackage.restore(from: package, at: restored),
    ]
    for summary in summaries {
      XCTAssertEqual(summary.itemCount, 2)
      XCTAssertEqual(summary.hiddenLinkCount, 1)
      XCTAssertEqual(summary.countDescription, "2 项素材 · 另有 1 条隐藏链接")
      XCTAssertFalse(summary.countDescription.contains("private"))
    }
    XCTAssertEqual(try Data(contentsOf: restored.appendingPathComponent("Shelf/shelf.json")), original)
  }

  func testRefusesOverwriteAndNestedExportWithoutChangingExistingFiles() throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (root, _) = try library(in: folder)
    let existing = folder.appendingPathComponent("existing.designerpack")
    try Data("keep".utf8).write(to: existing)
    XCTAssertThrowsError(try LibraryPackage.create(from: root, at: existing))
    XCTAssertEqual(try Data(contentsOf: existing), Data("keep".utf8))
    XCTAssertThrowsError(try LibraryPackage.create(from: root, at: root.appendingPathComponent("nested.designerpack")))
    let package = folder.appendingPathComponent("valid.designerpack")
    _ = try LibraryPackage.create(from: root, at: package)
    XCTAssertThrowsError(try LibraryPackage.restore(from: package, at: root))
    XCTAssertEqual(try LibraryArchive.inspect(root).itemCount, 1)
  }

  func testRestoreVerifiesReceiptAndSupportsOneEnclosingBackupFolder() throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (root, item) = try library(in: folder)
    let wrapper = folder.appendingPathComponent("wrapper")
    try FileManager.default.createDirectory(at: wrapper, withIntermediateDirectories: false)
    let backup = wrapper.appendingPathComponent("备份.designerlibrary")
    _ = try LibraryArchive.create(from: root, at: backup)
    let valid = folder.appendingPathComponent("wrapped.zip")
    try SafePackageArchive.create(from: wrapper, at: valid)
    XCTAssertEqual(try LibraryPackage.inspect(valid).itemCount, 1)
    try Data("changed".utf8).write(to: backup.appendingPathComponent("Shelf").appendingPathComponent(try XCTUnwrap(item.filename)))
    let changed = folder.appendingPathComponent("changed.designerpack")
    try SafePackageArchive.create(from: backup, at: changed)
    let destination = folder.appendingPathComponent("must-not-exist")
    XCTAssertThrowsError(try LibraryPackage.inspect(changed))
    XCTAssertThrowsError(try LibraryPackage.restore(from: changed, at: destination))
    XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
  }

  func testRestorePublishesOnlyVerifiedFilesAndNeverConsumesItsSource() throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (root, item) = try library(in: folder)
    let backup = folder.appendingPathComponent("资料库.designerlibrary")
    _ = try LibraryArchive.create(from: root, at: backup)
    let receipt = backup.appendingPathComponent(LibraryArchive.receiptName)
    let receiptBytes = try Data(contentsOf: receipt)
    for finderInfo in [false, true] {
      let label = finderInfo ? "访达" : "原始"
      if finderInfo {
        try Data("temporary Finder metadata".utf8).write(to: backup.appendingPathComponent("Shelf/.DS_Store"))
      }
      let package = folder.appendingPathComponent(label + ".designerpack")
      try SafePackageArchive.create(from: backup, at: package)
      let original = try Data(contentsOf: package)
      let destination = folder.appendingPathComponent(label)
      let summary = try LibraryPackage.restore(from: package, at: destination)
      XCTAssertEqual(summary.root, destination)
      XCTAssertEqual(summary.itemCount, 1)
      XCTAssertTrue(summary.stillMatchesPreview)
      XCTAssertEqual(try ShelfStore(root: destination.appendingPathComponent("Shelf")).items, [item])
      XCTAssertFalse(LibraryArchive.isBackup(destination))
      XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("Shelf/.DS_Store").path))
      XCTAssertThrowsError(try LibraryPackage.restore(from: package, at: destination))
      XCTAssertEqual(try Data(contentsOf: package), original)
      XCTAssertEqual(try Data(contentsOf: receipt), receiptBytes)
    }
    let contents = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    XCTAssertFalse(contents.contains(where: { $0.hasPrefix(".designer-") }))
  }

  func testWriterRejectsMismatchedBytesAndCompetingOutputWithoutPublishingAPartialFile() throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (root, item) = try library(in: folder)
    let archive = folder.appendingPathComponent("影集.designerpack")
    let path = "Shelf/" + (try XCTUnwrap(item.filename))
    let size = Int64(try Data(contentsOf: root.appendingPathComponent(path)).count)
    do {
      let writer = try SafePackageArchive.Writer(from: root, at: archive)
      try writer.appendDirectory("Shelf")
      XCTAssertThrowsError(try writer.appendFile(path, size: size, sha256: String(repeating: "0", count: 64)))
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: archive.path))
    let external = Data("保留已有文件".utf8)
    do {
      let writer = try SafePackageArchive.Writer(from: root, at: archive)
      try writer.appendData(Data("包内".utf8), path: "file.txt")
      try external.write(to: archive)
      XCTAssertThrowsError(try writer.publish())
    }
    XCTAssertEqual(try Data(contentsOf: archive), external)
    let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    XCTAssertFalse(files.contains { $0.hasPrefix(".designer-package-") })
  }

  func testExtractorRejectsTraversalAbsoluteAndWindowsPaths() throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let protected = folder.appendingPathComponent("outside")
    try Data("keep".utf8).write(to: protected)
    for path in ["../outside", "/tmp/escape", "a/../../outside", "a//b", "a/./b", "C:/escape", "a\\escape"] {
      let archive = folder.appendingPathComponent(UUID().uuidString + ".zip")
      try zip([Entry(path: path)]).write(to: archive)
      let destination = folder.appendingPathComponent(UUID().uuidString)
      XCTAssertThrowsError(try SafePackageArchive.extract(archive, to: destination), path)
      XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }
    XCTAssertEqual(try Data(contentsOf: protected), Data("keep".utf8))
  }

  func testExtractorRejectsCollisionsLinksEncryptionAndCorruptPayload() throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let cases: [[Entry]] = [
      [Entry(path: "same"), Entry(path: "same")],
      [Entry(path: "Image.PNG"), Entry(path: "image.png")],
      [Entry(path: "é.png"), Entry(path: "e\u{301}.png")],
      [Entry(path: "parent"), Entry(path: "parent/child")],
      [Entry(path: "parent/child"), Entry(path: "parent")],
      [Entry(path: "linked", bytes: Data("../outside".utf8), mode: 0o120777)],
      [Entry(path: "encrypted", flags: 0x801)],
      [Entry(path: "corrupt", crc: 123)],
    ]
    for entries in cases {
      let archive = folder.appendingPathComponent(UUID().uuidString + ".zip")
      try zip(entries).write(to: archive)
      let destination = folder.appendingPathComponent(UUID().uuidString)
      XCTAssertThrowsError(try SafePackageArchive.extract(archive, to: destination), "\(entries.map(\.path))")
      XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }
  }

  func testExtractorEnforcesDeclaredAndActualSizeAndEntryLimits() throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let limits = SafePackageArchive.Limits(maxEntries: 2, maxFileBytes: 8, maxTotalBytes: 10)
    let cases: [[Entry]] = [
      [Entry(path: "large", bytes: Data(repeating: 1, count: 9))],
      [Entry(path: "a", bytes: Data(repeating: 1, count: 6)), Entry(path: "b", bytes: Data(repeating: 1, count: 6))],
      [Entry(path: "a"), Entry(path: "b"), Entry(path: "c")],
      [Entry(path: "lie", declaredSize: 0)],
    ]
    for entries in cases {
      let archive = folder.appendingPathComponent(UUID().uuidString + ".zip")
      try zip(entries).write(to: archive)
      let destination = folder.appendingPathComponent(UUID().uuidString)
      XCTAssertThrowsError(try SafePackageArchive.extract(archive, to: destination, limits: limits))
      XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }
  }

  func testSafeWriterRefusesSymlinksAndCancelledExtractionCreatesNothing() async throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let root = folder.appendingPathComponent("source")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let outside = folder.appendingPathComponent("outside")
    try Data("keep".utf8).write(to: outside)
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: outside)
    let package = folder.appendingPathComponent("invalid.zip")
    XCTAssertThrowsError(try SafePackageArchive.create(from: root, at: package))
    XCTAssertFalse(FileManager.default.fileExists(atPath: package.path))
    let valid = folder.appendingPathComponent("valid.zip")
    try zip([Entry(path: "a")]).write(to: valid)
    let destination = folder.appendingPathComponent("cancelled")
    let task = Task.detached {
      withUnsafeCurrentTask { $0?.cancel() }
      try SafePackageArchive.extract(valid, to: destination)
    }
    do { try await task.value; XCTFail("Expected cancellation") }
    catch is CancellationError { }
    catch { XCTFail("Unexpected error: \(error)") }
    XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    XCTAssertEqual(try Data(contentsOf: outside), Data("keep".utf8))
  }

  func testZIP64DirectoryAndLocalHeaderConsistency() throws {
    let folder = try temporary()
    defer { try? FileManager.default.removeItem(at: folder) }
    let archive = folder.appendingPathComponent("zip64.zip")
    try zip([Entry(path: "媒体/图像.png")], zip64: true).write(to: archive)
    let destination = folder.appendingPathComponent("unpacked")
    try SafePackageArchive.extract(archive, to: destination)
    XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("媒体/图像.png")), Data("fixture".utf8))
    var mismatched = zip([Entry(path: "image.png")])
    mismatched[30] = UInt8(ascii: "x") // Only the local name changes; central directory stays intact.
    let broken = folder.appendingPathComponent("mismatch.zip")
    try mismatched.write(to: broken)
    let rejected = folder.appendingPathComponent("must-not-exist")
    XCTAssertThrowsError(try SafePackageArchive.extract(broken, to: rejected))
    XCTAssertFalse(FileManager.default.fileExists(atPath: rejected.path))
  }

  private struct Entry {
    var path: String
    var bytes = Data("fixture".utf8)
    var mode: UInt32 = 0o100600
    var flags: UInt16 = 0x800
    var crc: UInt32? = nil
    var declaredSize: UInt32? = nil
  }

  /// Minimal stored ZIP fixtures exercise untrusted headers without depending on an external tool.
  private func zip(_ entries: [Entry], zip64: Bool = false) -> Data {
    var output = Data()
    var central = Data()
    func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
      var encoded = value.littleEndian
      withUnsafeBytes(of: &encoded) { data.append(contentsOf: $0) }
    }
    for entry in entries {
      let offset = UInt32(output.count)
      let name = Data(entry.path.utf8)
      let checksum = entry.crc ?? crc32(entry.bytes)
      let size = entry.declaredSize ?? UInt32(entry.bytes.count)
      append(UInt32(0x04034b50), to: &output)
      append(UInt16(20), to: &output)
      append(entry.flags, to: &output)
      for _ in 0..<3 { append(UInt16(0), to: &output) } // method and DOS date/time
      append(checksum, to: &output)
      append(UInt32(entry.bytes.count), to: &output)
      append(size, to: &output)
      append(UInt16(name.count), to: &output)
      append(UInt16(0), to: &output)
      output.append(name)
      output.append(entry.bytes)
      append(UInt32(0x02014b50), to: &central)
      append(UInt16(0x314), to: &central) // Unix creator, version 2.0
      append(UInt16(zip64 ? 45 : 20), to: &central)
      append(entry.flags, to: &central)
      for _ in 0..<3 { append(UInt16(0), to: &central) }
      append(checksum, to: &central)
      append(zip64 ? UInt32.max : UInt32(entry.bytes.count), to: &central)
      append(zip64 ? UInt32.max : size, to: &central)
      append(UInt16(name.count), to: &central)
      append(UInt16(zip64 ? 28 : 0), to: &central)
      for _ in 0..<3 { append(UInt16(0), to: &central) }
      append(entry.mode << 16, to: &central)
      append(zip64 ? UInt32.max : offset, to: &central)
      central.append(name)
      if zip64 {
        append(UInt16(1), to: &central)
        append(UInt16(24), to: &central)
        append(UInt64(size), to: &central)
        append(UInt64(entry.bytes.count), to: &central)
        append(UInt64(offset), to: &central)
      }
    }
    let offset = UInt32(output.count)
    output.append(central)
    if zip64 {
      let zip64Offset = UInt64(output.count)
      append(UInt32(0x06064b50), to: &output)
      append(UInt64(44), to: &output)
      append(UInt16(45), to: &output)
      append(UInt16(45), to: &output)
      append(UInt32(0), to: &output)
      append(UInt32(0), to: &output)
      append(UInt64(entries.count), to: &output)
      append(UInt64(entries.count), to: &output)
      append(UInt64(central.count), to: &output)
      append(UInt64(offset), to: &output)
      append(UInt32(0x07064b50), to: &output)
      append(UInt32(0), to: &output)
      append(zip64Offset, to: &output)
      append(UInt32(1), to: &output)
    }
    append(UInt32(0x06054b50), to: &output)
    append(UInt16(0), to: &output)
    append(UInt16(0), to: &output)
    append(zip64 ? UInt16.max : UInt16(entries.count), to: &output)
    append(zip64 ? UInt16.max : UInt16(entries.count), to: &output)
    append(zip64 ? UInt32.max : UInt32(central.count), to: &output)
    append(zip64 ? UInt32.max : offset, to: &output)
    append(UInt16(0), to: &output)
    return output
  }

  private func crc32(_ bytes: Data) -> UInt32 {
    var value = UInt32.max
    for byte in bytes {
      value ^= UInt32(byte)
      for _ in 0..<8 { value = value & 1 == 1 ? (value >> 1) ^ 0xedb88320 : value >> 1 }
    }
    return ~value
  }
}
