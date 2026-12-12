import CoreFoundation
import Foundation

public struct AgentTaskMetadata: Identifiable, Equatable, Sendable {
  public let id: String
  public let title: String
  public let state: AgentState
  public init(id: String, title: String, state: AgentState) {
    self.id = id
    self.title = title
    self.state = state
  }
}

/// A strict metadata-only protocol reducer. It has no file, network, execution or approval capability.
public struct CodexReadOnlyProtocol {
  public private(set) var tasks: [AgentTaskMetadata] = []
  public private(set) var initialized = false
  public private(set) var errorMessage: String?
  public private(set) var loadedCount = 0
  public private(set) var replySequence = 0
  public var hasPendingRequests: Bool { !pending.isEmpty }
  private enum Query {
    case initialize, loaded
    case read(String, Int)
  }
  private var pending: [Int: Query] = [:]
  private var nextID = 0
  private var loadedIDs = Set<String>()
  private var statusVersions: [String: Int] = [:]
  private var latestStates: [String: AgentState] = [:]
  public init() {}

  public mutating func begin() -> [[String: Any]] {
    self = Self()
    return [
      request(
        .initialize, method: "initialize",
        params: [
          "clientInfo": ["name": "designer_island", "version": "0.4.1"],
          "capabilities": ["experimentalApi": false],
        ])
    ]
  }
  public mutating func poll() -> [[String: Any]] {
    guard initialized, errorMessage == nil, pending.isEmpty else { return [] }
    return [request(.loaded, method: "thread/loaded/list")]
  }
  private mutating func request(_ query: Query, method: String, params: [String: Any] = [:])
    -> [String: Any]
  {
    nextID += 1
    pending[nextID] = query
    return ["id": nextID, "method": method, "params": params]
  }
  public mutating func accept(_ data: Data) -> [[String: Any]] {
    guard errorMessage == nil,
      let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return [] }
    // Unsolicited server requests, including approvals, are never acknowledged by this client.
    if let method = frame["method"] as? String {
      guard frame["id"] == nil, method == "thread/status/changed",
        let params = frame["params"] as? [String: Any], let id = params["threadId"] as? String,
        loadedIDs.contains(id), let status = params["status"] as? [String: Any]
      else { return [] }
      let state = AgentState.parse(status)
      statusVersions[id, default: 0] += 1
      latestStates[id] = state
      if let i = tasks.firstIndex(where: { $0.id == id }) {
        tasks[i] = AgentTaskMetadata(id: id, title: tasks[i].title, state: state)
      }
      return []
    }
    guard let number = frame["id"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
      let id = Int(exactly: number.doubleValue), let query = pending.removeValue(forKey: id)
    else {
      return []
    }
    guard frame["error"] == nil, let result = frame["result"] as? [String: Any] else {
      errorMessage = "本机接口不支持所需的只读状态查询。"
      tasks = []
      pending = [:]
      initialized = false
      return []
    }
    replySequence += 1
    switch query {
    case .initialize:
      initialized = true
      return [["method": "initialized"], request(.loaded, method: "thread/loaded/list")]
    case .loaded:
      guard let all = result["data"] as? [String] else {
        errorMessage = "任务列表格式不兼容。"
        tasks = []
        initialized = false
        pending = [:]
        return []
      }
      var ids: [String] = []
      var seen = Set<String>()
      for id in all {
        if ids.count == 20 { break }
        guard !id.isEmpty, id.utf8.count <= 160,
          id.utf8.allSatisfy({ byte in
            (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte)
              || byte == 45 || byte == 95
          })
        else {
          errorMessage = "任务ID格式不兼容。"
          initialized = false
          tasks = []
          pending = [:]
          loadedIDs = []
          loadedCount = 0
          return []
        }
        if seen.insert(id).inserted { ids.append(id) }
      }
      loadedCount = all.count
      loadedIDs = Set(ids)
      tasks.removeAll { !loadedIDs.contains($0.id) }
      statusVersions = statusVersions.filter { loadedIDs.contains($0.key) }
      latestStates = latestStates.filter { loadedIDs.contains($0.key) }
      return ids.map {
        request(
          .read($0, statusVersions[$0] ?? 0), method: "thread/read",
          params: ["threadId": $0, "includeTurns": false])
      }
    case .read(let requestedID, let statusVersion):
      guard let thread = result["thread"] as? [String: Any], let threadID = thread["id"] as? String,
        threadID == requestedID, loadedIDs.contains(threadID)
      else { return [] }
      // Never retain preview, prompts, transcript paths, items, cwd or extra fields.
      let name = (thread["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
      let title =
        name.flatMap { value -> String? in
          var bytes = Data(value.utf8.prefix(1024))
          while !bytes.isEmpty, String(data: bytes, encoding: .utf8) == nil { bytes.removeLast() }
          let bounded = String(data: bytes, encoding: .utf8) ?? ""
          return bounded.isEmpty ? nil : String(bounded.prefix(160))
        } ?? "Codex 任务"
      let snapshot = AgentState.parse(thread["status"] as? [String: Any] ?? [:])
      let state =
        (statusVersions[threadID] ?? 0) > statusVersion
        ? (latestStates[threadID] ?? snapshot) : snapshot
      let task = AgentTaskMetadata(id: threadID, title: title, state: state)
      if let i = tasks.firstIndex(where: { $0.id == threadID }) {
        tasks[i] = task
      } else {
        tasks.append(task)
      }
      return []
    }
  }
}
