import CoreGraphics
import Foundation

public struct ReferenceWindowState: Codable, Equatable, Sendable, Identifiable {
  public let id: UUID
  public var frame: CGRect
  public var isOpen: Bool
  public init(id: UUID, frame: CGRect, isOpen: Bool = true) {
    self.id = id
    self.frame = frame
    self.isOpen = isOpen
  }
  public var isValid: Bool {
    [frame.origin.x, frame.origin.y, frame.width, frame.height].allSatisfy {
      $0.isFinite && abs($0) <= 100_000
    }
      && frame.width >= 32 && frame.width <= 1600 && frame.height >= 32 && frame.height <= 1600
  }
}

/// Settings and shelf UUIDs only; never owns images or stores external file paths.
public final class ReferenceWindowStore {
  public static let openLimit = 4
  public private(set) var items: [ReferenceWindowState] = []
  private var lastData: Data?
  private let file: URL
  private let writeAccess: () -> Bool
  public init(file: URL, writeAccess: @escaping () -> Bool = { true }) throws {
    self.file = file
    self.writeAccess = writeAccess
    try LocalStateIO.ensureDirectory(file.deletingLastPathComponent(), create: false)
    if let data = try LocalStateIO.readIfPresent(file, maxBytes: 32_768) {
      items = try JSONDecoder().decode([ReferenceWindowState].self, from: data)
      lastData = data
    }
    try Self.validate(items)
  }
  private static func validate(_ items: [ReferenceWindowState]) throws {
    guard items.count <= 24, items.filter(\.isOpen).count <= openLimit,
      Set(items.map(\.id)).count == items.count,
      items.allSatisfy(\.isValid)
    else { throw CocoaError(.fileReadCorruptFile) }
  }
  public func save(_ updated: [ReferenceWindowState]) throws {
    try Self.validate(updated)
    guard writeAccess() else { throw CocoaError(.fileWriteNoPermission) }
    guard try LocalStateIO.readIfPresent(file, maxBytes: 32_768) == lastData else {
      throw CocoaError(.fileWriteFileExists)
    }
    try LocalStateIO.ensureDirectory(file.deletingLastPathComponent(), create: true)
    let data = try JSONEncoder().encode(updated)
    try LocalStateIO.writeAtomic(data, to: file, maxBytes: 32_768)
    lastData = data
    items = updated
  }
}

public enum ReferenceWindowLayout {
  /// The caller provides visible work areas, so camera/menu/dock regions are excluded.
  public static func constrain(_ frame: CGRect, to workAreas: [CGRect]) -> CGRect {
    ReferenceFrameGeometry.fitted(
      frame,
      imageSize: CGSize(
        width: max(1, frame.width - 8),
        height: max(1, frame.height - 8)), to: workAreas)
  }
  static func bestArea(_ frame: CGRect, _ workAreas: [CGRect]) -> CGRect? {
    workAreas.filter { $0.width >= 64 && $0.height >= 64 }
      .max(by: { score(frame, $0) < score(frame, $1) })
  }
  private static func score(_ frame: CGRect, _ area: CGRect) -> CGFloat {
    let intersection = frame.intersection(area)
    let overlap = intersection.isNull ? 0 : intersection.width * intersection.height
    if overlap > 0 { return 1_000_000_000 + overlap }
    let dx = frame.midX - area.midX
    let dy = frame.midY - area.midY
    return -(dx * dx + dy * dy)
  }
}
