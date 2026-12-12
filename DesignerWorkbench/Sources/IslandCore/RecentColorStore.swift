import Foundation

/// sRGB 8-bit display values only. No screen coordinates, screenshots or profile metadata.
public struct PickedColor: Codable, Equatable, Identifiable, Sendable {
  public let hex: String
  public var id: String { hex }
  public init?(hex: String) {
    let value = hex.uppercased()
    guard value.utf8.count == 7, value.first == "#",
      value.dropFirst().utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) })
    else { return nil }
    self.hex = value
  }
  public init?(red: Double, green: Double, blue: Double) {
    let values = [red, green, blue]
    guard values.allSatisfy(\.isFinite) else { return nil }
    self.init(
      hex: String(
        format: "#%02X%02X%02X",
        arguments: values.map {
          Int((min(1, max(0, $0)) * 255).rounded())
        }))
  }
  public var components: (red: Double, green: Double, blue: Double) {
    let rgb = UInt32(hex.dropFirst(), radix: 16)!
    return (
      Double((rgb >> 16) & 255) / 255, Double((rgb >> 8) & 255) / 255, Double(rgb & 255) / 255
    )
  }
  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    guard let color = PickedColor(hex: try container.decode(String.self)) else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid sRGB HEX")
    }
    self = color
  }
  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(hex)
  }
}

public final class RecentColorStore {
  public static let limit = 12
  public private(set) var items: [PickedColor] = []
  private let file: URL
  private let writeAccess: () -> Bool
  private var lastData: Data?
  public init(file: URL, writeAccess: @escaping () -> Bool = { true }) throws {
    self.file = file
    self.writeAccess = writeAccess
    try LocalStateIO.ensureDirectory(file.deletingLastPathComponent(), create: false)
    lastData = try LocalStateIO.readIfPresent(file, maxBytes: 4096)
    if let lastData { items = try JSONDecoder().decode([PickedColor].self, from: lastData) }
    guard items.count <= Self.limit, Set(items.map(\.id)).count == items.count else {
      throw CocoaError(.fileReadCorruptFile)
    }
  }
  public func record(_ color: PickedColor) throws {
    guard writeAccess() else { throw CocoaError(.fileWriteNoPermission) }
    guard try LocalStateIO.readIfPresent(file, maxBytes: 4096) == lastData else {
      throw CocoaError(.fileWriteFileExists)
    }
    let next = Array(([color] + items.filter { $0 != color }).prefix(Self.limit))
    try LocalStateIO.ensureDirectory(file.deletingLastPathComponent(), create: true)
    let data = try JSONEncoder().encode(next)
    try LocalStateIO.writeAtomic(data, to: file, maxBytes: 4096)
    items = next
    lastData = data
  }
}
