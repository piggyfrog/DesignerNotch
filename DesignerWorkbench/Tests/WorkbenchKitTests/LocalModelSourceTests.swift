import CryptoKit
import Foundation
import PromptInferenceProtocol
import XCTest

@testable import IslandCore
@testable import WorkbenchKit

@MainActor final class LocalModelSourceTests: XCTestCase {
  private let bytes = Data("model sample".utf8)
  private let files = FileManager.default

  private func fixture() throws -> (folder: URL, file: PromptModelFile, manifest: PromptModelManifest) {
    let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try files.createDirectory(at: folder, withIntermediateDirectories: false)
    let file = PromptModelFile(name: "weights.bin", size: Int64(bytes.count),
      digest: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(), kind: .sha256)
    let manifest = PromptModelManifest(model: .qwen352b4bit, files: [file])
    return (folder, file, manifest)
  }

  func testRejectsPartialFoldersWrongTypesCurrentDestinationAndLinks() throws {
    let (base, file, manifest) = try fixture()
    defer { try? files.removeItem(at: base) }
    let source = base.appendingPathComponent("source", isDirectory: true)
    let destination = base.appendingPathComponent("target")
    let expected = source.appendingPathComponent(file.name)
    try files.createDirectory(at: source, withIntermediateDirectories: false)
    let real = base.appendingPathComponent("keep")
    try bytes.write(to: real)
    for wrong in [base, source, real, URL(string: "https://example.invalid")!] {
      XCTAssertThrowsError(try LocalModelSource.inspect(wrong, manifest: manifest, destination: destination))
    }
    try Data([1]).write(to: expected)
    XCTAssertThrowsError(try LocalModelSource.inspect(source, manifest: manifest, destination: destination))
    try files.removeItem(at: expected)
    try files.createSymbolicLink(at: expected, withDestinationURL: real)
    XCTAssertThrowsError(try LocalModelSource.inspect(source, manifest: manifest, destination: destination))
    try files.removeItem(at: expected)
    try bytes.write(to: expected)
    let linked = base.appendingPathComponent("shortcut")
    try files.createSymbolicLink(at: linked, withDestinationURL: source)
    XCTAssertThrowsError(try LocalModelSource.inspect(linked, manifest: manifest, destination: destination))
    XCTAssertThrowsError(try LocalModelSource.inspect(source, manifest: manifest, destination: source)) { error in
      XCTAssertEqual(error.localizedDescription, LocalModelSource.Failure.currentLibrary.localizedDescription)
    }
    XCTAssertEqual(try Data(contentsOf: real), bytes)
    XCTAssertFalse(files.fileExists(atPath: destination.path))
  }

  func testSourceMustStillMatchThePreviewAndCopyNeverOverwritesExistingFiles() throws {
    let (base, file, manifest) = try fixture()
    defer { try? files.removeItem(at: base) }
    let from = base.appendingPathComponent("from")
    let to = base.appendingPathComponent("to")
    for directory in [from, to] { try files.createDirectory(at: directory, withIntermediateDirectories: false) }
    let source = from.appendingPathComponent(file.name)
    let target = to.appendingPathComponent(file.name)
    try bytes.write(to: source)
    let preview = try LocalModelSource.inspect(from, manifest: manifest, destination: to)
    let existing = Data("keep".utf8)
    try existing.write(to: target)
    XCTAssertThrowsError(try preview.copy(file, to: target, progress: { _ in XCTFail() }))
    XCTAssertEqual(try Data(contentsOf: target), existing)
    try files.removeItem(at: target)
    try bytes.write(to: source, options: .atomic)
    XCTAssertThrowsError(try preview.copy(file, to: target, progress: { _ in XCTFail() }))
    XCTAssertFalse(files.fileExists(atPath: target.path))
    let newPreview = try LocalModelSource.inspect(from, manifest: manifest, destination: to)
    let moved = base.appendingPathComponent("other")
    try files.moveItem(at: from, to: moved)
    try files.createSymbolicLink(at: from, withDestinationURL: moved)
    XCTAssertThrowsError(try newPreview.copy(file, to: target, progress: { _ in XCTFail() }))
    XCTAssertFalse(files.fileExists(atPath: target.path))
    XCTAssertEqual(try Data(contentsOf: source), bytes)
  }

  func testStreamingFallbackBoundsReadAndRejectsLongAndShortInput() throws {
    let (base, _, _) = try fixture()
    defer { try? files.removeItem(at: base) }
    let original = Data(repeating: 19, count: 2_137_561)
    let source = base.appendingPathComponent("source")
    try original.write(to: source)
    for delta in [-1, 0, 1] {
      let target = base.appendingPathComponent("copy-\(delta)")
      try Data().write(to: target)
      let reader = try FileHandle(forReadingFrom: source)
      let writer = try FileHandle(forWritingTo: target)
      defer { try? reader.close(); try? writer.close() }
      let size = Int64(original.count + delta)
      if delta == 0 {
        try LocalModelSource.stream(from: reader, to: writer, expected: size) { count in
          XCTAssertTrue((1...size).contains(count))
        }
        XCTAssertEqual(try Data(contentsOf: target), original)
      } else {
        XCTAssertThrowsError(try LocalModelSource.stream(from: reader, to: writer, expected: size) { _ in })
        XCTAssertLessThanOrEqual(try writer.offset(), UInt64(size))
      }
    }
    XCTAssertEqual(try Data(contentsOf: source), original)
  }

  func testStreamingStopsBetweenChunksWhenCancelled() async throws {
    let (base, _, _) = try fixture()
    defer { try? files.removeItem(at: base) }
    let source = base.appendingPathComponent("source")
    let target = base.appendingPathComponent("target")
    let size = 3_500_000
    try Data(repeating: 4, count: size).write(to: source)
    try Data().write(to: target)
    let copy = Task.detached {
      let reader = try FileHandle(forReadingFrom: source)
      let writer = try FileHandle(forWritingTo: target)
      defer { try? reader.close(); try? writer.close() }
      try LocalModelSource.stream(from: reader, to: writer, expected: Int64(size)) { _ in
        withUnsafeCurrentTask { $0?.cancel() }
      }
    }
    do {
      try await copy.value
      XCTFail("Copy ignored cancellation")
    } catch is CancellationError {}
    XCTAssertEqual(try LocalStateIO.regularFileSize(target), 1_048_576)
    XCTAssertEqual(try LocalStateIO.regularFileSize(source), size)
  }
}
