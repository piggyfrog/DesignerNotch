import Darwin
import Foundation
import IslandCore

/// A short-lived rendezvous between the drop destination and the browser's native host.
/// Each side may arrive first. The ticket carries no media and cannot be reused.
struct ChromeNotchDrag {
  private static let lifetime: TimeInterval = 120
  private static let capacity = 64
  private static let marker = try! NSRegularExpression(pattern:
    #"(?i)<span\s+data-designer-notch-drag\s*=\s*["']?([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})["']?\s*>\s*</span\s*>"#)
  private let root: URL
  private var directory: URL { root.appendingPathComponent("ChromeNotchDrags", isDirectory: true) }

  init(root: URL) { self.root = root }

  static func token(in html: Data) -> UUID? {
    let prefix = html.prefix(BrowserImageDrop.htmlLimit)
    let text: String
    if prefix.starts(with: [0xff, 0xfe]) || prefix.starts(with: [0xfe, 0xff]) {
      guard let decoded = String(data: prefix, encoding: .utf16) else { return nil }
      text = decoded
    } else {
      // Chrome places the marker near the start if the browser fragment contains large inline media.
      text = String(decoding: prefix, as: UTF8.self)
    }
    let matches = marker.matches(in: text, range: NSRange(text.startIndex..., in: text))
    guard matches.count == 1, let value = matches.first,
      let range = Range(value.range(at: 1), in: text)
    else { return nil }
    return UUID(uuidString: String(text[range]))
  }

  func offer(_ token: UUID) throws {
    try createMarker("waiting", for: token)
  }

  func claim(_ token: UUID) throws {
    try createMarker("dropped", for: token)
  }

  func didDrop(_ token: UUID) throws -> Bool {
    let slot = directory.appendingPathComponent(token.uuidString, isDirectory: true)
    try LocalStateIO.ensureDirectory(directory, create: false)
    try LocalStateIO.ensureDirectory(slot, create: false)
    let marker = slot.appendingPathComponent("dropped", isDirectory: true)
    guard try LocalStateIO.itemExists(marker) else { return false }
    try LocalStateIO.ensureDirectory(marker, create: false)
    return true
  }

  private func createMarker(_ name: String, for token: UUID) throws {
    try LocalStateIO.ensureDirectory(root, create: false)
    try LocalStateIO.ensureDirectory(directory, create: true)
    let existing = try FileManager.default.contentsOfDirectory(at: directory,
      includingPropertiesForKeys: [.contentModificationDateKey])
    let expiry = Date().addingTimeInterval(-Self.lifetime)
    var active = 0
    for child in existing {
      guard UUID(uuidString: child.lastPathComponent)?.uuidString == child.lastPathComponent,
        LocalStateIO.isPlainDirectoryOrMissing(child)
      else { continue }
      if let updated = try? child.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
        updated < expiry {
        try? FileManager.default.removeItem(at: child)
      } else {
        active += 1
      }
    }
    let slot = directory.appendingPathComponent(token.uuidString, isDirectory: true)
    if try !LocalStateIO.itemExists(slot), active >= Self.capacity { throw ChromeCaptureError.busy }
    try LocalStateIO.ensureDirectory(slot, create: true)

    // mkdir is exclusive: two native hosts cannot wait on the same ticket and two drops
    // cannot claim it. The small markers stay in place until expiry to prevent replay.
    let marker = slot.appendingPathComponent(name, isDirectory: true)
    let created = marker.withUnsafeFileSystemRepresentation { path in
      path.map { Darwin.mkdir($0, 0o700) } ?? -1
    }
    guard created == 0 else { throw ChromeCaptureError.stale }
  }
}
