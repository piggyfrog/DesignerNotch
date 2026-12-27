import Foundation
import IslandCore

/// This choice travels with the library, independently of the optional weights.
/// Only an explicit user action writes it. If an existing choice can't be read,
/// never assume consent to start a large queue.
enum AutomaticLabelling: Equatable {
  case enabled, manual, unavailable

  enum Change: Equatable {
    case saved
    case confirm(Set<UUID>)
  }

  static let filename = "automatic-labelling.json"

  static func read(at root: URL) -> Self {
    guard LocalStateIO.isPlainDirectoryOrMissing(root) else { return .unavailable }
    do {
      guard let data = try LocalStateIO.readIfPresent(root.appendingPathComponent(filename), maxBytes: 64)
      else { return .enabled }
      return try JSONDecoder().decode(Bool.self, from: data) ? .enabled : .manual
    } catch {
      return .unavailable
    }
  }

  func save(at root: URL, replacing expected: Self) throws {
    guard self != .unavailable, expected != .unavailable, Self.read(at: root) == expected
    else { throw CocoaError(.fileWriteNoPermission) }
    try LocalStateIO.writeAtomic(JSONEncoder().encode(self == .enabled),
      to: root.appendingPathComponent(Self.filename), maxBytes: 64)
  }
}
