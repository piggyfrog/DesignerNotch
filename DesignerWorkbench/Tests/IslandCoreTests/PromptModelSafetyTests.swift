import CryptoKit
import Foundation
import PromptInferenceProtocol
import XCTest

@testable import IslandCore

final class PromptModelSafetyTests: XCTestCase {
  private let bytes = Data("tiny model fixture".utf8)
  private func fixture(_ id: PromptModelID) -> PromptModelManifest {
    .init(
      model: id,
      files: [
        .init(
          name: "model.safetensors", size: Int64(bytes.count),
          digest: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(),
          kind: .sha256)
      ])
  }
  private func temporary() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    return root
  }
  func testCatalogPinnedAndDownloadRedirectBoundary() {
    for id in PromptModelID.allCases {
      let manifest = PromptModelCatalog.manifest(id)
      XCTAssertTrue(manifest.valid)
      XCTAssertEqual(id.revision.count, 40)
      XCTAssertTrue(manifest.bytes > 280_000_000)
      for file in manifest.files {
        let url = manifest.downloadURL(file)!
        XCTAssertTrue(url.path.contains(id.revision))
        XCTAssertTrue(PromptDownloadPolicy.trusted(url))
      }
    }
    for raw in [
      "http://huggingface.co/model", "https://huggingface.co.evil.test/a",
      "https://evil-hf.co/a", "https://user@hf.co/a", "https://hf.co:444/a", "file:///tmp/a",
    ] {
      XCTAssertFalse(PromptDownloadPolicy.trusted(URL(string: raw)!), raw)
    }
    XCTAssertTrue(PromptDownloadPolicy.trusted(URL(string: "https://cas-bridge.xethub.hf.co/a")!))
  }
  func testHashDetectsSameSizedDamageAndRejectsSymlink() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = fixture(.qwen352b4bit).files[0]
    let url = root.appendingPathComponent(file.name)
    try bytes.write(to: url)
    try file.verify(url)
    try Data(repeating: 0, count: bytes.count).write(to: url)
    XCTAssertThrowsError(try file.verify(url))
    let source = root.appendingPathComponent("original")
    try bytes.write(to: source)
    try FileManager.default.removeItem(at: url)
    try FileManager.default.createSymbolicLink(at: url, withDestinationURL: source)
    XCTAssertThrowsError(try file.verify(url))
    XCTAssertEqual(try Data(contentsOf: source), bytes)
  }
  func testInstallVerifyRestartRemoveAndRefuseUnknownFiles() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = PromptModelStore(root: root, mayWrite: { true }, manifest: fixture)
    let id = PromptModelID.qwen352b4bit
    let stage = try store.makeStage(id)
    try bytes.write(to: stage.appendingPathComponent("model.safetensors"))
    try store.install(stage, model: id)
    XCTAssertTrue(store.isInstalled(id))
    try store.verify(id)
    XCTAssertTrue(
      PromptModelStore(root: root, mayWrite: { true }, manifest: fixture).isInstalled(id))
    let unknown = store.directory(id).appendingPathComponent("user-file")
    try bytes.write(to: unknown)
    XCTAssertThrowsError(try store.remove(id))
    XCTAssertEqual(try Data(contentsOf: unknown), bytes)
    try FileManager.default.removeItem(at: unknown)
    try store.remove(id)
    XCTAssertFalse(store.isInstalled(id))
  }
  func testInstallRepairsOnlyManagedPartialModelDirectories() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = PromptModelStore(root: root, mayWrite: { true }, manifest: fixture)
    let id = PromptModelID.qwen352b4bit
    let partial = store.directory(id)
    try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
    let oldWeights = partial.appendingPathComponent("model.safetensors")
    let incomplete = Data([0])
    try incomplete.write(to: oldWeights)
    XCTAssertFalse(store.isInstalled(id))
    XCTAssertNoThrow(try store.checkInstallDestination(id))

    let stage = try store.makeStage(id)
    try bytes.write(to: stage.appendingPathComponent("model.safetensors"))
    let userFile = partial.appendingPathComponent("notes")
    try Data("keep".utf8).write(to: userFile)
    XCTAssertThrowsError(try store.checkInstallDestination(id))
    XCTAssertThrowsError(try store.install(stage, model: id))
    XCTAssertEqual(try Data(contentsOf: userFile), Data("keep".utf8))
    XCTAssertEqual(try Data(contentsOf: oldWeights), incomplete)

    try FileManager.default.removeItem(at: userFile)
    try store.install(stage, model: id)
    XCTAssertTrue(store.isInstalled(id))
    try store.verify(id)
    XCTAssertThrowsError(try store.checkInstallDestination(id))
  }

  func testFirstInstallAndCleanupWithNewModelDirectory() throws {
    let library = try temporary()
    defer { try? FileManager.default.removeItem(at: library) }
    let id = PromptModelID.qwen352b4bit
    // A root formed before LocalModels exists may have no directory hint.
    let models = library.resolvingSymlinksInPath().appendingPathComponent("LocalModels", isDirectory: false)
    let store = PromptModelStore(root: models, mayWrite: { true }, manifest: fixture)
    XCTAssertTrue(store.root.hasDirectoryPath)
    let first = try store.makeStage(id)
    try bytes.write(to: first.appendingPathComponent("model.safetensors"))
    store.cleanupStage(first, model: id)
    XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))

    let stage = try store.makeStage(id)
    try bytes.write(to: stage.appendingPathComponent("model.safetensors"))
    try store.install(stage, model: id)
    XCTAssertTrue(store.isInstalled(id))
    try store.verify(id)
  }

  func testModelStageMustBelongToThisRoot() throws {
    let library = try temporary()
    defer { try? FileManager.default.removeItem(at: library) }
    let id = PromptModelID.qwen352b4bit
    let store = PromptModelStore(root: library.appendingPathComponent("LocalModels"), mayWrite: { true },
      manifest: fixture)
    let other = PromptModelStore(root: library.appendingPathComponent("LocalModels Copy"), mayWrite: { true },
      manifest: fixture)
    let stage = try other.makeStage(id)
    let file = stage.appendingPathComponent("model.safetensors")
    try bytes.write(to: file)
    XCTAssertThrowsError(try store.install(stage, model: id))
    store.cleanupStage(stage, model: id)
    XCTAssertEqual(try Data(contentsOf: file), bytes)
    XCTAssertFalse(store.isInstalled(id))
  }

  func testCleanupDoesNotRecursivelyDeleteUnexpectedDirectoryOrLoseLease() throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    var writable = true
    let store = PromptModelStore(root: root, mayWrite: { writable }, manifest: fixture)
    let id = PromptModelID.qwen352b4bit
    let stage = try store.makeStage(id)
    let unexpected = stage.appendingPathComponent("model.safetensors")
    try FileManager.default.createDirectory(at: unexpected, withIntermediateDirectories: false)
    let original = unexpected.appendingPathComponent("keep")
    try bytes.write(to: original)
    store.cleanupStage(stage, model: id)
    XCTAssertEqual(try Data(contentsOf: original), bytes)
    XCTAssertThrowsError(try store.install(stage, model: id))
    let second = try store.makeStage(id)
    let secondFile = second.appendingPathComponent("model.safetensors")
    try bytes.write(to: secondFile)
    writable = false
    XCTAssertThrowsError(try store.install(second, model: id))
    store.cleanupStage(second, model: id)
    XCTAssertEqual(try Data(contentsOf: secondFile), bytes)
  }
}
