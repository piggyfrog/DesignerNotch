import CryptoKit
import Foundation

/// A saved web image has a permanent local thumbnail, never a guessed link to a page.
public struct OnlineImage: Codable, Equatable, Sendable {
  public let sha256: String
  public let bytes: Int
  public let width: Int
  public let height: Int
  public let fileExtension: String

  public init(data: Data, width: Int, height: Int, fileExtension: String) {
    sha256 = Self.digest(data)
    bytes = data.count
    self.width = width
    self.height = height
    self.fileExtension = fileExtension.lowercased()
  }

  public static func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  public func matches(_ data: Data) -> Bool {
    data.count == bytes && Self.digest(data) == sha256
  }

  public var valid: Bool {
    bytes > 0 && bytes <= 100_000_000 && width > 0 && height > 0 && width <= 64_000_000 / height
      && sha256.utf8.count == 64 && sha256.allSatisfy { $0.isASCII && $0.isHexDigit }
      && ["jpg", "jpeg", "png", "webp", "avif", "heic", "heif"].contains(fileExtension)
  }

  /// Never persist signed query strings, session credentials or browser-local addresses
  /// as a reusable original. The import itself can still finish locally.
  public static func reusableURL(_ url: URL) -> URL? {
    guard ShelfImageOrigin.webURL(url) != nil, url.absoluteString.utf8.count <= 2048,
      url.scheme?.lowercased() == "https", url.port == nil || url.port == 443,
      url.query == nil, url.fragment == nil, let host = url.host?.lowercased(),
      host.contains("."), !host.hasSuffix("."), !host.contains(":"), !host.contains("%"),
      let suffix = host.split(separator: ".").last, suffix.count >= 2,
      suffix.allSatisfy({ $0.isASCII && $0.isLetter }),
      !["localhost", "local", "lan", "home", "internal", "arpa", "onion"].contains(String(suffix)),
      !url.path.isEmpty, !url.path.contains(";")
    else { return nil }
    return url
  }
}
