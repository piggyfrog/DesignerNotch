import Foundation

public struct HookRecord: Codable, Equatable, Sendable {
  public let schema: Int
  public let source: String
  public let sessionID: String
  public let turnID: String?
  public let event: String
  public let receivedAt: Double
  public init(
    schema: Int = 1, source: String = "codex-hook", sessionID: String, turnID: String? = nil,
    event: String, receivedAt: Double
  ) {
    self.schema = schema
    self.source = source
    self.sessionID = sessionID
    self.turnID = turnID
    self.event = event
    self.receivedAt = receivedAt
  }
  public var date: Date { Date(timeIntervalSince1970: receivedAt) }
  public var eventLabel: String {
    switch event {
    case "SessionStart": return "会话开始"
    case "UserPromptSubmit": return "已提交需求"
    case "PreModelRequest": return "模型请求开始"
    case "PreToolUse": return "工具调用开始"
    case "PostToolUse": return "工具调用返回"
    case "PermissionRequest": return "曾请求审批"
    case "Stop": return "回合到达停止点"
    case "Interrupt": return "收到中断"
    case "SessionEnd": return "会话结束"
    default: return "未知事件"
    }
  }
}
public enum HookEventInbox {
  public static let supported: Set<String> = [
    "SessionStart", "UserPromptSubmit", "PreModelRequest", "PreToolUse", "PostToolUse",
    "PermissionRequest", "Stop", "Interrupt", "SessionEnd",
  ]
  public static func read(root: URL, now: Date = Date()) throws -> [HookRecord] {
    guard (try root.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else {
      throw CocoaError(.fileReadNoPermission)
    }
    let keys: Set<URLResourceKey> = [
      .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
    ]
    let urls = try FileManager.default.contentsOfDirectory(
      at: root, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
    let eligible = urls.compactMap { url -> (URL, Date)? in
      guard url.pathExtension == "json",
        url.deletingPathExtension().lastPathComponent.range(
          of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
        let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
        values.isSymbolicLink != true,
        let size = values.fileSize, size <= 8192
      else { return nil }
      return (url, values.contentModificationDate ?? .distantPast)
    }.sorted { $0.1 > $1.1 }.prefix(200)
    var bySession: [String: HookRecord] = [:]
    for (url, _) in eligible {
      guard let data = try? LocalStateIO.readIfPresent(url, maxBytes: 8192),
        let record = try? JSONDecoder().decode(HookRecord.self, from: data),
        record.schema == 1, record.source == "codex-hook", supported.contains(record.event),
        record.sessionID.range(of: "^[A-Za-z0-9_-]{1,160}$", options: .regularExpression) != nil,
        record.receivedAt.isFinite, record.date <= now.addingTimeInterval(60),
        record.date >= now.addingTimeInterval(-604800)
      else { continue }
      if let existing = bySession[record.sessionID], existing.receivedAt >= record.receivedAt {
        continue
      }
      bySession[record.sessionID] = record
    }
    return Array(bySession.values.sorted { $0.receivedAt > $1.receivedAt }.prefix(20))
  }
}
