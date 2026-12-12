import CryptoKit
import Darwin
import Foundation
import PromptInferenceProtocol

public struct PromptModelFile: Codable, Sendable, Equatable {
  public enum Digest: String, Codable, Sendable { case sha256, gitSHA1 }
  public let name: String
  public let size: Int64
  public let digest: String
  public let kind: Digest
  public init(name: String, size: Int64, digest: String, kind: Digest) {
    self.name = name
    self.size = size
    self.digest = digest
    self.kind = kind
  }
  public var valid: Bool {
    !name.isEmpty && name.utf8.count < 128 && !name.hasPrefix(".") && !name.contains("/")
      && !name.contains("\\") && !name.contains("\0")
      && name.utf8.allSatisfy({
        (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
          || [45, 46, 95].contains($0)
      }) && size > 0 && size < 3_000_000_000 && digest.count == (kind == .sha256 ? 64 : 40)
      && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }
  public func verify(_ url: URL) throws {
    guard valid, url.isFileURL else { throw CocoaError(.fileReadCorruptFile) }
    let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
    defer { Darwin.close(fd) }
    var stat = Darwin.stat()
    guard fstat(fd, &stat) == 0, stat.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
      stat.st_size == size
    else { throw CocoaError(.fileReadCorruptFile) }
    var sha = SHA256()
    var git = Insecure.SHA1()
    if kind == .gitSHA1 { git.update(data: Data("blob \(size)\0".utf8)) }
    var buffer = [UInt8](repeating: 0, count: 1_048_576)
    while true {
      try Task.checkCancellation()
      let count = Darwin.read(fd, &buffer, buffer.count)
      if count < 0 && errno == EINTR { continue }
      guard count >= 0 else { throw CocoaError(.fileReadUnknown) }
      if count == 0 { break }
      let bytes = Data(buffer.prefix(count))
      if kind == .sha256 { sha.update(data: bytes) } else { git.update(data: bytes) }
    }
    let actual =
      kind == .sha256
      ? sha.finalize().map { String(format: "%02x", $0) }.joined()
      : git.finalize().map { String(format: "%02x", $0) }.joined()
    guard actual == digest else { throw CocoaError(.fileReadCorruptFile) }
  }
}
public struct PromptModelManifest: Sendable {
  public let model: PromptModelID
  public let files: [PromptModelFile]
  public var bytes: Int64 { files.reduce(0) { $0 + $1.size } }
  public var valid: Bool {
    files.count > 0 && files.count <= 32 && files.allSatisfy(\.valid)
      && Set(files.map(\.name)).count == files.count
  }
  public func downloadURL(_ file: PromptModelFile) -> URL? {
    guard valid, files.contains(file) else { return nil }
    return URL(
      string: "https://huggingface.co/" + model.repository + "/resolve/" + model.revision + "/"
        + file.name)
  }
}
public enum PromptModelCatalog {
  public static func manifest(_ model: PromptModelID) -> PromptModelManifest {
    PromptModelManifest(model: model, files: qwenFiles)
  }
  private static let qwenFiles: [PromptModelFile] = [
    .init(
      name: "README.md", size: 666, digest: "64df3a653e6fc35ea9cfd441e687aa5e136b0ef8",
      kind: .gitSHA1),
    .init(
      name: "chat_template.jinja", size: 7755, digest: "0ef09f214eaa6d9bca297988afc1454b5827b2c7",
      kind: .gitSHA1),
    .init(
      name: "config.json", size: 3113, digest: "6d901903a287e72c3677c1f8242a9f30c39dd117",
      kind: .gitSHA1),
    .init(
      name: "model.safetensors", size: 1_722_271_785,
      digest: "713fe7e5d3c3965f7106b0d0ee17615f7869c23c8d327996df8c1196fbcf07d5", kind: .sha256),
    .init(
      name: "model.safetensors.index.json", size: 81722,
      digest: "2d9ef9d4c10685ab801a5d2011821d700b688d5f", kind: .gitSHA1),
    .init(
      name: "preprocessor_config.json", size: 390,
      digest: "2ea84a437d448ff71b08df68fdd949d5cc4ebb64", kind: .gitSHA1),
    .init(
      name: "processor_config.json", size: 1300, digest: "7ad6acdf4203f22b7b990e36ccc3a1fe38563d5e",
      kind: .gitSHA1),
    .init(
      name: "tokenizer.json", size: 19_989_343,
      digest: "87a7830d63fcf43bf241c3c5242e96e62dd3fdc29224ca26fed8ea333db72de4", kind: .sha256),
    .init(
      name: "tokenizer_config.json", size: 1139, digest: "a068e2468cff426a9b105006e74e044030a6faf4",
      kind: .gitSHA1),
    .init(
      name: "video_preprocessor_config.json", size: 385,
      digest: "3ba673a5ad7d4d13f54155ecd38b2a94a6dac8fe", kind: .gitSHA1),
    .init(
      name: "vocab.json", size: 6_722_759, digest: "0aa0ce0658d60ac4a5d609f4eadb0e8e43514176",
      kind: .gitSHA1),
  ]
}
