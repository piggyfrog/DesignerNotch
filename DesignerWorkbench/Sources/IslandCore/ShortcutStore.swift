import Foundation

public struct Shortcut: Codable, Identifiable, Equatable, Sendable {
  public let id: UUID
  public var title: String
  public let url: URL
  public init(id: UUID = UUID(), title: String, url: URL) {
    self.id = id
    self.title = title
    self.url = url
  }
}

public enum ShortcutError: LocalizedError {
  case unsupported, limit, emptyTitle
  public var errorDescription: String? {
    switch self {
    case .unsupported: return "只支持应用、文件夹、普通文件或 http/https 网页，不支持脚本快捷执行。"
    case .limit: return "最多保存24个快捷入口，请先移除不用的入口。"
    case .emptyTitle: return "请输入一个入口名称。"
    }
  }
}

public final class ShortcutStore {
  private let file: URL
  private let writeAccess: () -> Bool
  public private(set) var items: [Shortcut]
  public init(file: URL, defaults: [Shortcut] = [], writeAccess: @escaping () -> Bool = { true })
    throws
  {
    self.file = file
    self.writeAccess = writeAccess
    try LocalStateIO.ensureDirectory(file.deletingLastPathComponent(), create: false)
    if let data = try LocalStateIO.readIfPresent(file, maxBytes: 128_000) {
      items = try JSONDecoder().decode([Shortcut].self, from: data)
    } else {
      items = defaults
    }
    guard items.count <= 24, Set(items.map(\.id)).count == items.count,
      items.allSatisfy({
        !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.title.count <= 60
          && Self.isSupported($0.url)
      })
    else { throw CocoaError(.fileReadCorruptFile) }
  }

  public static func isSupported(_ url: URL) -> Bool {
    if url.isFileURL {
      guard !url.path.utf8.contains(0),
        ![
          "command", "sh", "bash", "zsh", "fish", "ksh", "csh", "py", "pyc", "js", "scpt", "scptd",
          "applescript", "workflow", "action", "osax", "pl", "rb", "php", "lua", "tcl", "bat",
          "cmd", "ps1", "jar", "exe",
        ].contains(url.pathExtension.lowercased())
      else { return false }
      var directory: ObjCBool = false
      if FileManager.default.fileExists(atPath: url.path, isDirectory: &directory),
        directory.boolValue
      {
        return true
      }
      return !FileManager.default.isExecutableFile(atPath: url.path)
    }
    guard ["https", "http"].contains(url.scheme?.lowercased() ?? ""), let host = url.host,
      !host.isEmpty,
      host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil, url.user == nil,
      url.password == nil
    else { return false }
    return true
  }
  public static func webURL(from input: String) -> URL? {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    let address = text.contains(":") ? text : "https://" + text
    guard let url = URL(string: address),
      ["https", "http"].contains(url.scheme?.lowercased() ?? ""), isSupported(url)
    else { return nil }
    return url
  }
  private func save(_ updated: [Shortcut]) throws {
    guard writeAccess() else { throw CocoaError(.fileWriteNoPermission) }
    try LocalStateIO.ensureDirectory(file.deletingLastPathComponent(), create: true)
    try LocalStateIO.writeAtomic(JSONEncoder().encode(updated), to: file, maxBytes: 128_000)
    items = updated
  }
  public func add(title: String, url: URL) throws {
    guard Self.isSupported(url) else { throw ShortcutError.unsupported }
    let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else { throw ShortcutError.emptyTitle }
    guard !items.contains(where: { $0.url.standardized == url.standardized }) else { return }
    guard items.count < 24 else { throw ShortcutError.limit }
    try save(items + [Shortcut(title: String(title.prefix(60)), url: url)])
  }
  public func remove(_ id: UUID) throws { try save(items.filter { $0.id != id }) }
  public func move(_ id: UUID, offset: Int) throws {
    guard let i = items.firstIndex(where: { $0.id == id }) else { return }
    let (target, overflow) = i.addingReportingOverflow(offset)
    guard !overflow, items.indices.contains(target) else { return }
    var updated = items
    updated.swapAt(i, target)
    try save(updated)
  }
}
