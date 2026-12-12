import Foundation

/// Parses explicit Apple Music TTML line intervals for the compact music card.
enum AppleMusicTTML {
  static func parse(_ source: String, duration: TimeInterval) -> [AppleMusicLyrics.Line]? {
    let data = Data(source.utf8)
    guard data.count <= AppleMusicLyrics.maximumBytes,
      source.range(of: #"<!\s*(DOCTYPE|ENTITY)\b"#, options: [.regularExpression, .caseInsensitive]) == nil
    else { return nil }
    let reader = Reader(duration: duration)
    let parser = XMLParser(data: data)
    parser.shouldProcessNamespaces = true
    parser.shouldResolveExternalEntities = false
    parser.externalEntityResolvingPolicy = .never
    parser.delegate = reader
    guard parser.parse(), !reader.lines.isEmpty else { return nil }
    return reader.lines.keys.sorted().compactMap { reader.lines[$0] }
  }

  private static func seconds(_ value: String?) -> TimeInterval? {
    guard let value else { return nil }
    if let match = value.wholeMatch(of: #/([0-9]+(?:\.[0-9]+)?)(ms|s)/#), let count = Double(match.1) {
      return match.2 == "ms" ? count / 1000 : count
    }
    guard value.wholeMatch(of: #/(?:[0-9]+:){0,2}[0-9]+(?:\.[0-9]+)?/#) != nil else { return nil }
    let parts = value.split(separator: ":").compactMap { Double($0) }
    guard !parts.isEmpty, parts.dropFirst().allSatisfy({ $0 < 60 }) else { return nil }
    return parts.reduce(0) { $0 * 60 + $1 }
  }

  private final class Reader: NSObject, XMLParserDelegate {
    private struct Cue {
      let start: TimeInterval
      let end: TimeInterval
      let depth: Int
      var text = ""
    }

    private let duration: TimeInterval
    private var depth = 0
    private var bodyDepth: Int?
    private var ignoredDepth: Int?
    private var cue: Cue?
    private(set) var lines: [TimeInterval: AppleMusicLyrics.Line] = [:]

    init(duration: TimeInterval) { self.duration = duration }

    func parser(
      _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
      attributes: [String: String]
    ) {
      depth += 1
      if depth == 1 && name != "tt" { parser.abortParsing(); return }
      if depth == 2 && name == "body" { bodyDepth = depth; return }
      guard bodyDepth != nil else { return }
      guard ignoredDepth == nil else { return }
      if attributes["ttm:role"] == "x-bg" || attributes["role"] == "x-bg" {
        ignoredDepth = depth
        return
      }
      if name == "p", cue == nil,
        let start = AppleMusicTTML.seconds(attributes["begin"]),
        let end = AppleMusicTTML.seconds(attributes["end"]),
        start >= 0, end > start, end <= duration + 3 {
        cue = Cue(start: start, end: end, depth: depth)
      } else if name == "br" {
        cue?.text += " "
      }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
      if ignoredDepth == nil { cue?.text += string }
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
      if let text = String(data: data, encoding: .utf8) { self.parser(parser, foundCharacters: text) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
      defer { depth -= 1 }
      if ignoredDepth == depth { ignoredDepth = nil; return }
      if bodyDepth == depth { bodyDepth = nil; return }
      guard let completed = cue, completed.depth == depth else { return }
      cue = nil
      let text = completed.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      guard !text.isEmpty else { return }
      if let first = lines[completed.start] {
        if text != first.text {
          lines[completed.start] = .init(time: first.time, text: first.text + " · " + text,
            end: max(first.end ?? completed.end, completed.end))
        }
      } else {
        lines[completed.start] = .init(time: completed.start, text: text, end: completed.end)
      }
    }
  }
}
