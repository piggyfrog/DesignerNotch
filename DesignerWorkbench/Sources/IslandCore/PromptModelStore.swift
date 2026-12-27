import CryptoKit
import Darwin
import Foundation
import PromptInferenceProtocol

public final class PromptModelStore {
  public let root: URL
  private let mayWrite: () -> Bool
  private let manifest: (PromptModelID) -> PromptModelManifest
  private struct Record: Codable {
    let schema: Int
    let id: PromptModelID
    let revision: String
  }
  public init(
    root: URL, mayWrite: @escaping () -> Bool,
    manifest: @escaping (PromptModelID) -> PromptModelManifest = PromptModelCatalog.manifest
  ) {
    // When LocalModels does not exist yet, Foundation can omit the directory hint.
    // Preserve URL equality with the stage's parent for both installation and cancellation.
    self.root = root.isFileURL && !root.hasDirectoryPath ? URL(fileURLWithPath: root.path, isDirectory: true) : root
    self.mayWrite = mayWrite
    self.manifest = manifest
  }
  private func safePath(_ model: PromptModelID) -> Bool {
    [root, root.appendingPathComponent(model.rawValue, isDirectory: true), directory(model)]
      .allSatisfy(LocalStateIO.isPlainDirectoryOrMissing)
  }
  public func directory(_ model: PromptModelID) -> URL {
    root.appendingPathComponent(model.rawValue, isDirectory: true).appendingPathComponent(
      model.revision, isDirectory: true)
  }
  private func ensureRoot() throws {
    guard mayWrite(), LocalStateIO.isPlainDirectoryOrMissing(root) else {
      throw CocoaError(.fileWriteNoPermission)
    }
    try LocalStateIO.ensureDirectory(root, create: true)
  }
  public func isInstalled(_ model: PromptModelID) -> Bool {
    let dir = directory(model)
    guard safePath(model),
      let data = try? LocalStateIO.readIfPresent(
        dir.appendingPathComponent("installed.json"), maxBytes: 4096),
      let record = try? JSONDecoder().decode(Record.self, from: data), record.schema == 1,
      record.id == model, record.revision == model.revision
    else { return false }
    return manifest(model).files.allSatisfy {
      (try? LocalStateIO.regularFileSize(dir.appendingPathComponent($0.name))).map(Int64.init)
        == $0.size
    }
  }
  /// Reject unmanaged content before downloading, while allowing repair of a partial installation.
  public func checkInstallDestination(_ model: PromptModelID) throws {
    guard mayWrite(), safePath(model), manifest(model).valid else {
      throw CocoaError(.fileWriteNoPermission)
    }
    let destination = directory(model)
    guard try LocalStateIO.itemExists(destination) else { return }
    guard !isInstalled(model) else { throw CocoaError(.fileWriteFileExists) }
    _ = try modelFiles(in: destination, model: model)
  }

  public func makeStage(_ model: PromptModelID) throws -> URL {
    try ensureRoot()
    let stage = root.appendingPathComponent(
      "download-" + model.rawValue + "-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    return stage
  }
  public func install(_ stage: URL, model: PromptModelID) throws {
    try ensureRoot()
    guard stage.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL,
      stage.lastPathComponent.hasPrefix("download-" + model.rawValue + "-"),
      LocalStateIO.isPlainDirectoryOrMissing(stage)
    else { throw CocoaError(.fileWriteNoPermission) }
    try checkInstallDestination(model)
    let expected = Set(manifest(model).files.map(\.name))
    let children = try FileManager.default.contentsOfDirectory(
      at: stage, includingPropertiesForKeys: nil)
    guard Set(children.map(\.lastPathComponent)) == expected,
      manifest(model).files.allSatisfy({
        (try? LocalStateIO.regularFileSize(stage.appendingPathComponent($0.name))).map(Int64.init)
          == $0.size
      })
    else { throw CocoaError(.fileReadCorruptFile) }
    let destination = directory(model)
    let parent = destination.deletingLastPathComponent()
    try LocalStateIO.ensureDirectory(parent, create: true)
    try LocalStateIO.writeAtomic(
      JSONEncoder().encode(Record(schema: 1, id: model, revision: model.revision)),
      to: stage.appendingPathComponent("installed.json"), maxBytes: 4096)
    try checkInstallDestination(model)
    try remove(model)
    try FileManager.default.moveItem(at: stage, to: destination)
  }
  public func verify(_ model: PromptModelID) throws {
    guard isInstalled(model) else { throw CocoaError(.fileReadCorruptFile) }
    for file in manifest(model).files {
      try file.verify(directory(model).appendingPathComponent(file.name))
    }
  }
  public func cleanupStage(_ stage: URL, model: PromptModelID) {
    guard mayWrite(), LocalStateIO.isPlainDirectoryOrMissing(root),
      stage.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL,
      stage.lastPathComponent.hasPrefix("download-" + model.rawValue + "-"),
      LocalStateIO.isPlainDirectoryOrMissing(stage)
    else { return }
    for file in manifest(model).files {
      let candidate = stage.appendingPathComponent(file.name)
      if (try? LocalStateIO.regularFileSize(candidate)) != nil {
        try? FileManager.default.removeItem(at: candidate)
      }
    }
    let receipt = stage.appendingPathComponent("installed.json")
    if (try? LocalStateIO.regularFileSize(receipt)) != nil {
      try? FileManager.default.removeItem(at: receipt)
    }
    _ = stage.path.withCString { Darwin.rmdir($0) }
  }
  public func remove(_ model: PromptModelID) throws {
    try ensureRoot()
    let dir = directory(model)
    guard safePath(model) else { throw CocoaError(.fileWriteNoPermission) }
    guard try LocalStateIO.itemExists(dir) else { return }
    for file in try modelFiles(in: dir, model: model) {
      try FileManager.default.removeItem(at: file)
    }
    _ = dir.path.withCString { Darwin.rmdir($0) }
  }

  private func modelFiles(in directory: URL, model: PromptModelID) throws -> [URL] {
    let allowed = Set(manifest(model).files.map(\.name) + ["installed.json"])
    let children = try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: nil)
    guard children.allSatisfy({
      allowed.contains($0.lastPathComponent) && (try? LocalStateIO.regularFileSize($0)) != nil
    }) else { throw CocoaError(.fileWriteNoPermission) }
    return children
  }
}
