import Foundation

enum AppleMusicLyrics: Equatable, Sendable {
  struct Line: Equatable, Sendable {
    let time: TimeInterval
    let text: String
    var end: TimeInterval? = nil
    var nextTime: TimeInterval? = nil
  }

  case unavailable, untimed, timed([Line])

  static let maximumBytes = 256 * 1024

  static func parse(_ source: String?) -> Self {
    guard let source, source.utf8.count <= maximumBytes else { return .unavailable }
    let stamp = #/^\[([0-9]{1,3}):([0-5][0-9])(?:[.:]([0-9]{1,3}))?\]/#
    let wordStamp = #/<[0-9]{1,3}:[0-5][0-9](?:[.:][0-9]{1,3})?>/#
    let offsetTag = #/^\[offset:([+-]?[0-9]{1,9})\]$/#
    let metadata = #/^\[[A-Za-z][A-Za-z0-9]*:.*\]$/#
    var offset = 0.0
    var hasText = false
    var entries: [Line] = []

    for sourceLine in source.split(whereSeparator: \.isNewline) {
      var remaining = sourceLine.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{feff}")))[...]
      if let match = remaining.wholeMatch(of: offsetTag), let milliseconds = Double(match.1) {
        offset = milliseconds / 1000
        continue
      }
      if remaining.wholeMatch(of: metadata) != nil { continue }

      var stamps: [TimeInterval] = []
      while let match = remaining.prefixMatch(of: stamp),
        let minutes = Double(match.1), let seconds = Double(match.2)
      {
        let fraction = match.3.flatMap { Double("0." + $0) } ?? 0
        stamps.append(minutes * 60 + seconds + fraction)
        remaining = remaining[match.range.upperBound...]
      }
      let text = remaining.replacing(wordStamp, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
      if !text.isEmpty { hasText = true }
      entries.append(contentsOf: stamps.map { Line(time: $0, text: text) })
    }
    guard entries.contains(where: { !$0.text.isEmpty }) else { return hasText ? .untimed : .unavailable }

    // A positive LRC offset makes lines appear sooner. Keep simultaneous translations on one line.
    var combined: [TimeInterval: String] = [:]
    for entry in entries {
      let time = entry.time - offset
      let previous = combined[time] ?? ""
      if previous.isEmpty { combined[time] = entry.text }
      else if !entry.text.isEmpty && entry.text != previous { combined[time] = previous + " · " + entry.text }
    }
    let times = combined.keys.sorted()
    return .timed(times.indices.map { index in
      let time = times[index]
      // A blank LRC marker also ends the preceding line.
      return Line(time: time, text: combined[time] ?? "",
        nextTime: index + 1 < times.count ? times[index + 1] : nil)
    })
  }

  static func activeLine(in lines: [Line], at elapsed: TimeInterval) -> Line? {
    var start = 0
    var end = lines.count
    while start < end {
      let middle = start + (end - start) / 2
      if lines[middle].time <= elapsed { start = middle + 1 } else { end = middle }
    }
    guard start > 0 else { return nil }
    let line = lines[start - 1]
    return !line.text.isEmpty && (line.end.map { elapsed < $0 } ?? true) ? line : nil
  }
}
