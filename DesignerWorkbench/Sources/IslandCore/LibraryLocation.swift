import Foundation

/// Shared by the application and its Chrome receiver so both open the same library.
public enum LibraryLocation {
  public static var configuration: URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      "Library/Application Support/DesignerIsland-location.json")
  }

  public static func selected(in configuration: URL = Self.configuration) throws -> URL? {
    guard let data = try LocalStateIO.readIfPresent(configuration, maxBytes: 16_384) else { return nil }
    let url = try JSONDecoder().decode(URL.self, from: data)
    guard url.isFileURL, url.path.hasPrefix("/"),
      LocalStateIO.isPlainDirectoryOrMissing(url),
      try LocalStateIO.regularFileSize(url.appendingPathComponent("Shelf/shelf.json")) != nil
    else { throw CocoaError(.fileReadCorruptFile) }
    return url.standardizedFileURL
  }

  public static func select(_ root: URL, in configuration: URL = Self.configuration) throws {
    guard root.isFileURL, LocalStateIO.isPlainDirectoryOrMissing(root),
      try LocalStateIO.regularFileSize(root.appendingPathComponent("Shelf/shelf.json")) != nil
    else { throw CocoaError(.fileReadCorruptFile) }
    try LocalStateIO.ensureDirectory(configuration.deletingLastPathComponent(), create: true)
    try LocalStateIO.writeAtomic(JSONEncoder().encode(root.standardizedFileURL),
      to: configuration, maxBytes: 16_384)
  }
}
