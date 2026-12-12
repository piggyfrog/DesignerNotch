import Foundation
import SQLite3

/// Uses the CFNetwork cache layout documented by Takpap/apple-music-lyrics (MIT).
/// Scope reads to indexed catalog lyric responses. No headers, credentials, or network requests.
enum AppleMusicCacheLyrics {
  struct Track {
    let title: String
    let artist: String
    let duration: TimeInterval
    var album: String? = nil
  }

  private static let maximumResponseBytes = 2 * 1024 * 1024
  private static let maximumScanBytes = 16 * maximumResponseBytes

  static func lyrics(
    for track: Track,
    cache: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/com.apple.Music"),
    languages: [String] = Locale.preferredLanguages
  ) -> AppleMusicLyrics {
    let title = normalize(track.title)
    let artist = normalize(track.artist)
    let album = normalize(track.album)
    guard !title.isEmpty, !artist.isEmpty, track.duration.isFinite, track.duration > 0 else { return .unavailable }
    return withCandidates(in: cache) { candidates in
      var matches: [String: AppleMusicLyrics] = [:]
      var matchingIDs = Set<String>()
      var budget = maximumScanBytes
      var status = sqlite3_step(candidates)
      while status == SQLITE_ROW {
        defer { status = sqlite3_step(candidates) }
        guard let data = response(from: candidates, cache: cache, budget: &budget),
          let catalog = try? JSONDecoder().decode(Catalog.self, from: data) else { continue }
        for song in catalog.data where song.type == "songs" {
          guard let attrs = song.attributes, !song.id.isEmpty,
            normalize(attrs.name) == title, normalize(attrs.artistName) == artist,
            album.isEmpty || normalize(attrs.albumName) == album,
            let milliseconds = attrs.durationInMillis, milliseconds.isFinite,
            abs(milliseconds / 1000 - track.duration) <= 2 else { continue }
          matchingIDs.insert(song.id)
          guard matchingIDs.count == 1 else { return .unavailable }
          if matches[song.id] == nil,
            let document = document(from: song, duration: track.duration, languages: languages)
          { matches[song.id] = document }
        }
      }
      // Exhausted budget means we may not have seen an ambiguous match later in the cache.
      guard budget > 0, status == SQLITE_DONE else { return .unavailable }
      return matches.values.first ?? .unavailable
    }
  }

  private static func withCandidates(in cache: URL, _ inspect: (OpaquePointer) -> AppleMusicLyrics) -> AppleMusicLyrics {
    let database = cache.appendingPathComponent("Cache.db")
    let values = try? database.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    guard values?.isRegularFile == true, values?.isSymbolicLink == false else { return .unavailable }
    // SQLite's read-only WAL reader accepts existing sidecars. Do not initiate WAL recovery
    // or create a shared-memory file for Music when its cache is closed or being rebuilt.
    let files = FileManager.default
    let hasWAL = files.fileExists(atPath: database.path + "-wal")
    guard !hasWAL || files.fileExists(atPath: database.path + "-shm") else { return .unavailable }
    var connection: OpaquePointer?
    // Immutable mode, safe without a WAL, also prevents SQLite from making sidecar files.
    let filename = hasWAL ? database.path : database.absoluteString + "?immutable=1"
    let opened = sqlite3_open_v2(filename, &connection,
      SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW | SQLITE_OPEN_URI, nil)
    defer { sqlite3_close(connection) }
    guard opened == SQLITE_OK, let connection else { return .unavailable }
    sqlite3_busy_timeout(connection, 100)
    let query = """
      SELECT d.isDataOnFS, d.receiver_data
      FROM cfurl_cache_response r JOIN cfurl_cache_receiver_data d USING (entry_ID)
      WHERE r.request_key LIKE 'https://amp-api.music.apple.com/%'
        AND r.request_key LIKE '%syllable-lyrics%' AND length(d.receiver_data) BETWEEN 1 AND ?1
      ORDER BY r.time_stamp DESC LIMIT 80
      """
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(connection, query, -1, &statement, nil) == SQLITE_OK,
      let statement else { return .unavailable }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_bind_int(statement, 1, Int32(maximumResponseBytes)) == SQLITE_OK else { return .unavailable }
    return inspect(statement)
  }

  private static func response(from row: OpaquePointer, cache: URL, budget: inout Int) -> Data? {
    let count = Int(sqlite3_column_bytes(row, 1))
    guard count > 0, count <= maximumResponseBytes,
      let blob = sqlite3_column_blob(row, 1) else { return nil }
    let value = Data(bytes: blob, count: count)
    switch sqlite3_column_int(row, 0) {
    case 0:
      guard count < budget else { budget = 0; return nil }
      budget -= count
      return value
    case 1:
      guard let name = String(data: value, encoding: .ascii), name.count == 36, UUID(uuidString: name) != nil else { return nil }
      let folder = cache.appendingPathComponent("fsCachedData")
      let folderValues = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
      guard folderValues?.isDirectory == true, folderValues?.isSymbolicLink == false else { return nil }
      let url = folder.appendingPathComponent(name)
      let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
      guard descriptor >= 0 else { return nil }
      let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
      defer { try? file.close() }
      var info = stat()
      guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
        info.st_size > 0, info.st_size <= maximumResponseBytes else { return nil }
      guard info.st_size < budget else { budget = 0; return nil }
      let limit = min(budget, maximumResponseBytes + 1)
      guard let data = try? file.read(upToCount: limit), data.count <= maximumResponseBytes else { return nil }
      budget -= data.count
      return data
    default:
      return nil
    }
  }

  private static func document(from song: Catalog.Song, duration: TimeInterval, languages: [String]) -> AppleMusicLyrics? {
    for lyric in song.relationships?.syllableLyrics?.data ?? [] {
      guard let localizations = lyric.attributes?.ttmlLocalizations else { continue }
      for language in localizationOrder(localizations, preferred: languages) {
        guard let source = localizations[language], let parsed = AppleMusicTTML.parse(source, duration: duration) else { continue }
        return .timed(parsed)
      }
    }
    return nil
  }

  private static func localizationOrder(_ strings: [String: String], preferred: [String]) -> [String] {
    let keys = strings.keys.sorted()
    var ordered: [String] = []
    for language in preferred {
      let locale = language.replacingOccurrences(of: "_", with: "-").lowercased()
      let base = locale.split(separator: "-").first
      ordered += keys.filter { $0.lowercased() == locale }
      ordered += keys.filter { $0.lowercased().split(separator: "-").first == base }
    }
    var seen = Set<String>()
    return (ordered + keys).filter { seen.insert($0).inserted }
  }

  private static func normalize(_ value: String?) -> String {
    (value ?? "").precomposedStringWithCompatibilityMapping
      .replacingOccurrences(of: "’", with: "'")
      .lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  private struct Catalog: Decodable {
    let data: [Song]

    struct Song: Decodable {
      let id: String
      let type: String
      let attributes: Attributes?
      let relationships: Relationships?
    }

    struct Attributes: Decodable {
      let name: String?
      let artistName: String?
      let albumName: String?
      let durationInMillis: Double?
    }

    struct Relationships: Decodable {
      let syllableLyrics: Lyrics?
      enum CodingKeys: String, CodingKey { case syllableLyrics = "syllable-lyrics" }
    }

    struct Lyrics: Decodable {
      let data: [Resource]
      struct Resource: Decodable { let attributes: Document? }
      struct Document: Decodable {
        let ttmlLocalizations: [String: String]?
        enum CodingKeys: String, CodingKey { case ttmlLocalizations }

        init(from decoder: Decoder) throws {
          let container = try decoder.container(keyedBy: CodingKeys.self)
          if let dictionary = try? container.decode([String: String].self, forKey: .ttmlLocalizations) {
            ttmlLocalizations = dictionary
          } else if let raw = try? container.decode(String.self, forKey: .ttmlLocalizations) {
            ttmlLocalizations = (try? JSONDecoder().decode([String: String].self, from: Data(raw.utf8))) ?? ["": raw]
          } else {
            ttmlLocalizations = nil
          }
        }
      }
    }
  }
}
