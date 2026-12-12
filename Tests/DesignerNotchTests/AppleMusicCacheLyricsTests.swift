import Foundation
import SQLite3
import XCTest
@testable import DesignerNotch

final class AppleMusicCacheLyricsTests: XCTestCase {
  private let xml = """
    <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
      <body><div>
        <p begin="00:00:12.2" end="14s">Second</p>
        <p begin="1500ms" end="0:02.9"><span begin="1.5s" end="2s">First</span> &amp; <span>line</span><span ttm:role="x-bg">omit this</span></p>
        <p begin="3s">Unconfirmed</p>
        <p begin="99s" end="9999s">Invalid range</p>
      </div></body>
    </tt>
    """

  func testTTMLUsesExplicitIntervalsAndDoesNotKeepALineAfterItEnds() throws {
    let lines = try XCTUnwrap(AppleMusicTTML.parse(xml, duration: 24))
    XCTAssertEqual(lines, [.init(time: 1.5, text: "First & line", end: 2.9),
      .init(time: 12.2, text: "Second", end: 14)])
    XCTAssertNil(AppleMusicLyrics.activeLine(in: lines, at: 1.49))
    XCTAssertEqual(AppleMusicLyrics.activeLine(in: lines, at: 1.5), lines[0])
    XCTAssertNil(AppleMusicLyrics.activeLine(in: lines, at: 2.9))
    XCTAssertEqual(AppleMusicLyrics.activeLine(in: lines, at: 13), lines[1])
    XCTAssertEqual(AppleMusicLyrics.activeLine(in: lines, at: 2), lines[0])
    XCTAssertNil(AppleMusicLyrics.activeLine(in: lines, at: 14))
    XCTAssertNil(AppleMusicTTML.parse("<!DOCTYPE tt SYSTEM 'file:///some-file'>" + xml, duration: 24))
    XCTAssertNil(AppleMusicTTML.parse(xml.replacingOccurrences(of: "</tt>", with: ""), duration: 24))
  }

  func testCacheRequiresIdentityDisambiguatesAlbumsAndInvalidatesRemovedFiles() throws {
    // SQLite's no-follow open also rejects symlinks in parent paths (including /var).
    let temp = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
    defer { free(temp) }
    let root = URL(fileURLWithPath: String(cString: temp), isDirectory: true).appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let files = root.appendingPathComponent("fsCachedData")
    try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    var database: OpaquePointer?
    defer { sqlite3_close(database) }
    XCTAssertEqual(sqlite3_open(root.appendingPathComponent("Cache.db").path, &database), SQLITE_OK)
    func exec(_ sql: String) { XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, nil), SQLITE_OK) }
    exec("""
      PRAGMA journal_mode=WAL;
      CREATE TABLE cfurl_cache_response(entry_ID INTEGER PRIMARY KEY, request_key TEXT, time_stamp INTEGER);
      CREATE TABLE cfurl_cache_receiver_data(entry_ID INTEGER PRIMARY KEY, isDataOnFS INTEGER, receiver_data BLOB);
      """)
    func add(_ row: Int, id: String, album: String, url: String, file: URL? = nil) throws {
      let localized = ["en": xml, "zh-Hans": xml.replacingOccurrences(of: "Second", with: "另一句")]
      let json = try JSONSerialization.data(withJSONObject: ["data": [[
        "id": id, "type": "songs",
        "attributes": ["name": "Fixture", "artistName": "Artist", "albumName": album, "durationInMillis": 24500],
        "relationships": ["syllable-lyrics": ["data": [["attributes": ["ttmlLocalizations": localized]]]]],
      ]]])
      if let file { try json.write(to: file) }
      let data = file.map { Data($0.lastPathComponent.utf8) } ?? json
      let hex = data.map { String(format: "%02x", $0) }.joined()
      exec("INSERT INTO cfurl_cache_response VALUES (\(row), '\(url)', \(row));")
      exec("INSERT INTO cfurl_cache_receiver_data VALUES (\(row), \(file == nil ? 0 : 1), x'\(hex)');")
    }
    let source = "https://amp-api.music.apple.com/v1/catalog/test/fixture?include=syllable-lyrics"
    let payload = files.appendingPathComponent(UUID().uuidString)
    try add(1, id: "one", album: "Original", url: source, file: payload)
    try add(2, id: "off-host", album: "Original", url: "https://example.invalid/syllable-lyrics")
    let identity = AppleMusicCacheLyrics.Track(title: " Ｆｉｘｔｕｒｅ ", artist: "ARTIST", duration: 24.5)
    guard case let .timed(lines) = AppleMusicCacheLyrics.lyrics(for: identity, cache: root, languages: ["zh-Hans-CN"])
    else { return XCTFail("Expected matching WAL cache entry") }
    XCTAssertEqual(lines.last?.text, "另一句")
    XCTAssertEqual(AppleMusicCacheLyrics.lyrics(for: .init(title: "Fixture", artist: "Artist", duration: 32),
      cache: root), .unavailable)
    XCTAssertEqual(AppleMusicCacheLyrics.lyrics(for: .init(title: "Fixture", artist: "Different", duration: 24.5),
      cache: root), .unavailable)
    try add(3, id: "two", album: "Live", url: source)
    XCTAssertEqual(AppleMusicCacheLyrics.lyrics(for: identity, cache: root), .unavailable)
    let original = AppleMusicCacheLyrics.Track(title: "Fixture", artist: "Artist", duration: 24.5, album: "Original")
    XCTAssertEqual(AppleMusicCacheLyrics.lyrics(for: original, cache: root, languages: ["zh-Hans-CN"]), .timed(lines))
    try FileManager.default.removeItem(at: payload)
    XCTAssertEqual(AppleMusicCacheLyrics.lyrics(for: original, cache: root), .unavailable)
    try FileManager.default.createSymbolicLink(at: payload, withDestinationURL: root.appendingPathComponent("Cache.db"))
    XCTAssertEqual(AppleMusicCacheLyrics.lyrics(for: original, cache: root), .unavailable)
    // The same index remains readable after Music checkpoints and removes its WAL.
    XCTAssertEqual(sqlite3_close(database), SQLITE_OK)
    database = nil
    let live = AppleMusicCacheLyrics.Track(title: "Fixture", artist: "Artist", duration: 24.5, album: "Live")
    guard case .timed = AppleMusicCacheLyrics.lyrics(for: live, cache: root) else { return XCTFail("Checkpointed cache") }
  }
}
