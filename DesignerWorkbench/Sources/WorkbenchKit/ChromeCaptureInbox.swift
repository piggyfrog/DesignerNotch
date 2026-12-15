import Foundation
import IslandCore

enum ChromeCaptureError: LocalizedError {
  case protocolError, tooLarge, unsupported, stale, appMissing, timeout, busy, dropTimeout, libraryChanged

  var errorDescription: String? {
    switch self {
    case .protocolError: "无法读取 Chrome 发来的素材。"
    case .tooLarge: "文件超过 100 MB。"
    case .unsupported: "没有收到可保存的图片或完整视频文件。"
    case .stale: "本次收藏已中断，请重试。"
    case .appMissing: "请安装并打开支持 Chrome 收藏的设计岛。"
    case .timeout: "设计岛未返回保存结果，请先检查灵感库。"
    case .busy: "有多项收藏正在处理，请稍后重试。"
    case .dropTimeout: "未在设计岛刘海处放下素材。"
    case .libraryChanged: "资料库已切换，请重新收藏。"
    }
  }
}

enum ChromeCaptureMedia: String, Codable, Sendable { case image, video }

struct ChromeCaptureRequest: Codable, Sendable {
  let kind: ChromeCaptureMedia
  let title: String?
  let source: URL?
  let referer: URL?
  let mime: String?
  let byteCount: Int?
  var audioByteCount: Int? = nil
  var folderID: UUID? = nil
  var tags: [String]? = nil
  var pinAfterNotchDrop: Bool? = nil
  var sourceURL: URL? { referer.flatMap(ShelfImageOrigin.webURL) ?? source.flatMap(ShelfImageOrigin.webURL) }
}

struct ChromeFolderChoice: Codable, Sendable {
  let id: UUID
  let name: String
}

struct ChromeCaptureReply: Codable, Sendable {
  let ok: Bool
  var title: String?
  var error: String?
  var warning: String?
  var folders: [ChromeFolderChoice]?

  static func failure(_ error: any Error) -> Self {
    .init(ok: false, error: String(error.localizedDescription.prefix(350)))
  }
}

struct ChromeCaptureInbox {
  static let notification = Notification.Name("io.github.piggyfrog.DesignerNotch.chromeCaptureReady")
  static let maximumBytes = ShelfLimits().maxFileBytes
  static let chunkSize = 192 * 1024
  let directory: URL

  init(root: URL) { directory = root.appendingPathComponent("ChromeInbox", isDirectory: true) }

  func makeJob() throws -> ChromeCaptureJob {
    try LocalStateIO.ensureDirectory(directory.deletingLastPathComponent(), create: true)
    try LocalStateIO.ensureDirectory(directory, create: true)
    let existing = jobs()
    let expiry = Date().addingTimeInterval(-3600)
    for job in existing {
      if let updated = try? job.directory.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
        updated < expiry
      { try? FileManager.default.removeItem(at: job.directory) }
    }
    guard jobs().count < 16 else { throw ChromeCaptureError.busy }
    let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try LocalStateIO.ensureDirectory(folder, create: true)
    return ChromeCaptureJob(directory: folder)
  }

  func jobs() -> [ChromeCaptureJob] {
    guard LocalStateIO.isPlainDirectoryOrMissing(directory),
      let paths = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    else { return [] }
    return paths.compactMap { path in
      guard UUID(uuidString: path.lastPathComponent) != nil, LocalStateIO.isPlainDirectoryOrMissing(path)
      else { return nil }
      return ChromeCaptureJob(directory: path)
    }
  }
}

struct ChromeCaptureJob {
  let directory: URL
  var payload: URL { directory.appendingPathComponent("payload") }
  private var manifest: URL { directory.appendingPathComponent("request.json") }
  private var claimed: URL { directory.appendingPathComponent("claimed") }
  private var receipt: URL { directory.appendingPathComponent("receipt.json") }

  func publish(_ request: ChromeCaptureRequest) throws {
    try LocalStateIO.writeAtomic(JSONEncoder().encode(request), to: manifest, maxBytes: 48_000)
  }

  func nextRequest() throws -> ChromeCaptureRequest? {
    guard try !LocalStateIO.itemExists(receipt), try !LocalStateIO.itemExists(claimed),
      let bytes = try LocalStateIO.readIfPresent(manifest, maxBytes: 48_000)
    else { return nil }
    try LocalStateIO.writeAtomic(Data(), to: claimed, maxBytes: 0)
    return try JSONDecoder().decode(ChromeCaptureRequest.self, from: bytes)
  }

  func complete(_ reply: ChromeCaptureReply) throws {
    try LocalStateIO.writeAtomic(JSONEncoder().encode(reply), to: receipt, maxBytes: 8_192)
  }

  func reply() throws -> ChromeCaptureReply? {
    guard let data = try LocalStateIO.readIfPresent(receipt, maxBytes: 8_192) else { return nil }
    return try JSONDecoder().decode(ChromeCaptureReply.self, from: data)
  }
}
