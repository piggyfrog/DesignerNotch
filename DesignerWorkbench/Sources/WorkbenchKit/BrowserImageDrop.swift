import Foundation
import IslandCore

struct BrowserDropMetadata: Sendable {
  var link: URL?
  var image: URL?

  var downloadableImage: URL? { image ?? link.flatMap(BrowserImageDrop.directImageURL) }
}

/// Reads the image address from a browser's drag fragment without opening the HTML.
enum BrowserImageDrop {
  static let htmlLimit = 128_000
  private static let tags = try! NSRegularExpression(pattern:
    #"(?is)<!--.*?(?:-->|$)|<(script|style|template|textarea)(?=[\s/>])(?:[^>"']|"[^"]*"|'[^']*')*>.*?(?:</\1\s*>|$)|<([a-z][a-z0-9:-]*)(?=[\s/>])(?:[^>"']|"[^"]*"|'[^']*')*>"#)
  private static let attributes = try! NSRegularExpression(pattern:
    #"\s+([^\s=/>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?"#)
  private static let entities = try! NSRegularExpression(pattern:
    #"&(?:amp|quot|apos|lt|gt|#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6});"#)

  static func source(in data: Data) -> URL? {
    guard data.count <= htmlLimit, let html = String(data: data, encoding: .utf8)
      ?? String(data: data, encoding: .utf16)
    else { return nil }
    let fragment = tags.matches(in: html, range: NSRange(html.startIndex..., in: html))
    var base: URL?
    var sources = Set<URL>()
    for match in fragment {
      guard let name = substring(html, match.range(at: 2)),
        let tag = substring(html, match.range)
      else { continue }
      if name.lowercased() == "base" {
        if base == nil, let href = attribute("href", in: tag), let url = URL(string: href) {
          base = ShelfImageOrigin.webURL(url)
        }
      } else if name.lowercased() == "img", let src = attribute("src", in: tag), !src.isEmpty {
        let address = base == nil && src.hasPrefix("//") ? "https:" + src : src
        guard let url = URL(string: address, relativeTo: base)?.absoluteURL,
          let image = ShelfImageOrigin.webURL(url) else { continue }
        sources.insert(image)
        if sources.count > 1 { return nil }
      }
    }
    return sources.first
  }

  static func directImageURL(_ url: URL) -> URL? {
    guard let url = ShelfImageOrigin.webURL(url),
      ThumbnailLoader.supportedExtensions.contains(url.pathExtension.lowercased())
    else { return nil }
    return url
  }

  private static func attribute(_ name: String, in tag: String) -> String? {
    for match in attributes.matches(in: tag, range: NSRange(tag.startIndex..., in: tag)) {
      guard substring(tag, match.range(at: 1))?.lowercased() == name else { continue }
      let value = (2...4).compactMap { substring(tag, match.range(at: $0)) }.first
      return value.map(decodeEntities)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return nil
  }

  private static func decodeEntities(_ input: String) -> String {
    var decoded = input
    let names = ["amp": "&", "quot": "\"", "apos": "'", "lt": "<", "gt": ">"]
    for match in entities.matches(in: input, range: NSRange(input.startIndex..., in: input)).reversed() {
      guard let range = Range(match.range, in: decoded),
        let entity = substring(input, match.range) else { continue }
      let token = entity.dropFirst().dropLast()
      if let value = names[String(token)] {
        decoded.replaceSubrange(range, with: value)
      } else {
        let code = token.dropFirst()
        let hex = code.first?.lowercased() == "x"
        if let number = UInt32(hex ? code.dropFirst() : code, radix: hex ? 16 : 10),
          let scalar = Unicode.Scalar(number), scalar.value >= 32, scalar.value != 127 {
          decoded.replaceSubrange(range, with: String(scalar))
        }
      }
    }
    return decoded
  }

  private static func substring(_ value: String, _ range: NSRange) -> String? {
    Range(range, in: value).map { String(value[$0]) }
  }
}
