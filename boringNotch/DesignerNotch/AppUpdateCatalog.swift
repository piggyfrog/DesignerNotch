import Foundation

/// Public release tags use three non-negative decimal components. Never turn
/// arbitrary tag text, a release body or a URL in the feed into a link.
struct AppReleaseVersion: Comparable, Codable, Sendable, CustomStringConvertible {
  private let parts: [Int]

  init?(_ value: String) {
    guard value.utf8.count <= 26 else { return nil }
    let fields = value.split(separator: ".", omittingEmptySubsequences: false)
    guard fields.count == 3 else { return nil }
    var parts = [Int]()
    for field in fields {
      guard (1...8).contains(field.utf8.count), field.utf8.allSatisfy({ (48...57).contains($0) }),
        let part = Int(field), String(part) == field else { return nil }
      parts.append(part)
    }
    self.parts = parts
  }

  var description: String { parts.map(String.init).joined(separator: ".") }

  static func < (lhs: Self, rhs: Self) -> Bool { lhs.parts.lexicographicallyPrecedes(rhs.parts) }

  init(from decoder: Decoder) throws {
    let value = try decoder.singleValueContainer()
    guard let version = Self(try value.decode(String.self)) else {
      throw DecodingError.dataCorruptedError(in: value, debugDescription: "Invalid app version")
    }
    self = version
  }

  func encode(to encoder: Encoder) throws {
    var value = encoder.singleValueContainer()
    try value.encode(description)
  }
}

struct AppRelease: Equatable, Codable, Sendable {
  let version: AppReleaseVersion
  let prerelease: Bool

  var page: URL { URL(string: "https://github.com/piggyfrog/DesignerNotch/releases/tag/v\(version)")! }
}

enum ChromeListing: String, Codable, Sendable {
  case reviewing, available, unavailable

  static let id = "dgpabhjfibiflookbppmkecahclbdhbd"
  static let store = URL(string: "https://chromewebstore.google.com/detail/\(id)")!
  static let guide = URL(string: "https://github.com/piggyfrog/DesignerNotch/blob/main/ChromeExtension/README.md")!
  static let migration = URL(string: guide.absoluteString + "#退出测试或切回商店版")!
}

struct AppUpdateCatalog: Equatable, Codable, Sendable {
  let release: AppRelease?
  let chrome: ChromeListing?

  // An unavailable source must not suppress results from the other one, or imply "up to date".
  static func latestRelease(from data: Data) -> AppRelease? {
    struct Entry: Decodable {
      struct Asset: Decodable { let name: String; let state: String; let size: Int }
      let tag_name: String
      let draft: Bool
      let prerelease: Bool
      let assets: [Asset]
    }
    guard let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return nil }
    return entries.compactMap { entry -> AppRelease? in
      guard !entry.draft, entry.tag_name.hasPrefix("v"),
        let version = AppReleaseVersion(String(entry.tag_name.dropFirst())) else { return nil }
      let file = "DesignerNotch-\(version)-arm64.dmg"
      let uploaded = Set(entry.assets.filter { $0.state == "uploaded" && $0.size > 0 }.map(\.name))
      guard uploaded.contains(file), uploaded.contains(file + ".sha256") else { return nil }
      return AppRelease(version: version, prerelease: entry.prerelease)
    }.max { $0.version < $1.version }
  }

  static func listing(from data: Data) -> ChromeListing? {
    struct Listing: Decodable {
      let schema: Int
      let extensionID: String
      let status: ChromeListing
    }
    guard let item = try? JSONDecoder().decode(Listing.self, from: data),
      item.schema == 1, item.extensionID == ChromeListing.id else { return nil }
    return item.status
  }

  typealias Read = @Sendable (Source) async throws -> Data

  static func fetch(keeping previous: Self? = nil, read: @escaping Read = download) async -> Self {
    @Sendable func readRelease() async -> AppRelease? {
      if let saved = previous?.release { return saved }
      return (try? await read(.releases)).flatMap(latestRelease)
    }
    @Sendable func readListing() async -> ChromeListing? {
      if let saved = previous?.chrome { return saved }
      return (try? await read(.chrome)).flatMap(listing)
    }
    async let release = readRelease()
    async let chrome = readListing()
    return await Self(release: release, chrome: chrome)
  }

  enum Source: Sendable {
    case releases, chrome

    var maximumBytes: Int { self == .releases ? 2_000_000 : 4_096 }

    var request: URLRequest {
      let path = self == .releases ? "releases?per_page=20" : "contents/Updates/chrome.json?ref=main"
      var request = URLRequest(url: URL(string: "https://api.github.com/repos/piggyfrog/DesignerNotch/\(path)")!)
      request.setValue("DesignerNotch-UpdateCheck", forHTTPHeaderField: "User-Agent")
      request.setValue(self == .releases ? "application/vnd.github+json" : "application/vnd.github.raw+json",
        forHTTPHeaderField: "Accept")
      return request
    }
  }

  private static func download(_ source: Source) async throws -> Data {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    configuration.urlCredentialStorage = nil
    configuration.urlCache = nil
    configuration.timeoutIntervalForRequest = 10
    configuration.timeoutIntervalForResource = 15
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    let request = source.request
    let (stream, response) = try await session.bytes(for: request, delegate: NoUpdateRedirects())
    guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == request.url,
      http.expectedContentLength <= source.maximumBytes else { throw URLError(.badServerResponse) }
    var data = Data()
    for try await byte in stream {
      guard data.count < source.maximumBytes else { throw URLError(.dataLengthExceedsMaximum) }
      data.append(byte)
    }
    try Task.checkCancellation()
    return data
  }
}

private final class NoUpdateRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}
