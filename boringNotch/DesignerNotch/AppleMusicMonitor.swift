import AppKit
import ApplicationServices
import Combine
import ImageIO
import UniformTypeIdentifiers
import WorkbenchKit

struct AppleMusicTrack: Equatable, Sendable {
  let title: String
  let artist: String?
  var details: AppleMusicDetails? = nil
}

struct AppleMusicDetails: Equatable, Sendable {
  let trackID: String?
  let progress: AppleMusicProgress?
  let artworkSample: AppleMusicArtwork?
  let artworkReadAt: TimeInterval
  let lyrics: AppleMusicLyrics?
  let lyricsReadAt: TimeInterval

  var artwork: Data? { artworkSample?.data }
  var lyricTint: LyricArtworkTint? { trackID == nil ? nil : artworkSample?.lyricTint }
}

struct AppleMusicArtwork: Equatable, Sendable {
  let data: Data
  let lyricTint: LyricArtworkTint?

  init(data: Data) {
    self.data = data
    lyricTint = LyricArtworkTint(thumbnail: data)
  }

  static func load(trackID: String?, cached: AppleMusicDetails?, now: TimeInterval, read: () -> Data?)
    -> (sample: Self?, readAt: TimeInterval)
  {
    if let trackID, let cached, cached.trackID == trackID,
      cached.artworkSample != nil || now - cached.artworkReadAt < 15
    {
      return (cached.artworkSample, cached.artworkReadAt)
    }
    return (read().map(Self.init(data:)), now)
  }
}

struct AppleMusicProgress: Equatable, Sendable {
  let position: TimeInterval
  let duration: TimeInterval
  let sampledAt: TimeInterval

  init?(position: TimeInterval, duration: TimeInterval, sampledAt: TimeInterval) {
    guard position.isFinite, position >= 0, Self.hasKnownDuration(duration) else { return nil }
    self.position = min(position, duration)
    self.duration = duration
    self.sampledAt = sampledAt
  }

  func displayedPosition(at uptime: TimeInterval, playing: Bool) -> TimeInterval {
    // Display movement between polls without advancing indefinitely after a slow or failed read.
    let interpolation = playing ? max(0, min(2, uptime - sampledAt)) : 0
    return min(duration, position + interpolation)
  }

  static func hasKnownDuration(_ duration: TimeInterval) -> Bool {
    duration.isFinite && duration > 0 && duration < TimeInterval(Int32.max)
  }
}

private enum AppleMusicCommand: Sendable {
  case control(AppleMusicControl)
  case seek(TimeInterval, trackID: String)
}

enum AppleMusicInteraction {
  case updating
  case seeking(TimeInterval, trackID: String)

  func seekTarget(for trackID: String?, duration: TimeInterval) -> TimeInterval? {
    guard case let .seeking(position, original) = self else { return nil }
    return AppleMusicEvents.validatedSeek(position, expectedTrackID: original,
      currentTrackID: trackID, duration: duration)
  }
}

private enum AppleMusicReadMode: Sendable { case idle, expanded, compact }

enum AppleMusicPlayback: FourCharCode, Equatable, Sendable {
  case playing = 0x6B505350
  case paused = 0x6B505370
  case stopped = 0x6B505353

  var playPauseSymbol: WorkbenchSymbol { self == .playing ? .pause : .play }
  var playPauseLabel: String { self == .playing ? "暂停" : "播放" }
}

enum AppleMusicState: Equatable, Sendable {
  case notRunning, checking, needsPermission, denied, unavailable
  case player(AppleMusicPlayback, AppleMusicTrack?)

  var track: AppleMusicTrack? {
    if case let .player(_, track) = self { return track }
    return nil
  }

  var playback: AppleMusicPlayback? {
    if case let .player(playback, _) = self { return playback }
    return nil
  }

  var showsActivity: Bool { playback == .playing || playback == .paused }
  var canControl: Bool { showsActivity }
  var statusText: String {
    switch self {
    case .notRunning: "音乐未打开"
    case .checking: "正在读取播放状态"
    case .needsPermission: "需要自动化授权"
    case .denied: "音乐自动化未获准"
    case .unavailable: "暂时无法读取播放状态"
    case .player(.stopped, _): "未在播放"
    case .player(.playing, _): "正在播放"
    case .player(.paused, _): "已暂停"
    }
  }
}

enum AppleMusicControl: String, Sendable {
  case previous = "Prev"
  case playPause = "PlPs"
  case next = "Next"
}

@MainActor final class AppleMusicMonitor: ObservableObject {
  static let bundleID = "com.apple.Music"
  @Published private(set) var state: AppleMusicState = .notRunning
  @Published private(set) var interaction: AppleMusicInteraction?
  var busy: Bool { interaction != nil }
  @Published private(set) var commandFailed = false
  @Published private(set) var choosingLyrics = false
  @Published private(set) var importedLyrics: [String: AppleMusicLyrics] = [:]
  @Published private var lyricImportFailure: (trackID: String, message: String)?
  private var lyricFeedbackTask: Task<Void, Never>?
  private var pid: pid_t?
  private var monitorTask: Task<Void, Never>?
  private var operation: Task<Void, Never>?
  private var revision = 0
  private var readMode: AppleMusicReadMode = .idle
  private var detailsVisible: Bool { readMode != .idle }

  var canImportLyrics: Bool { state.track?.details?.trackID != nil }
  var currentLyrics: AppleMusicLyrics? {
    guard let details = state.track?.details else { return nil }
    return details.trackID.flatMap { importedLyrics[$0] } ?? details.lyrics
  }
  var lyricImportMessage: String? { lyricImportMessage(for: state.track?.details?.trackID) }
  func lyricImportMessage(for trackID: String?) -> String? {
    guard let lyricImportFailure, lyricImportFailure.trackID == trackID else { return nil }
    return lyricImportFailure.message
  }

  func start() {
    guard monitorTask == nil else { return }
    monitorTask = Task { [weak self] in
      while self != nil, !Task.isCancelled {
        self?.refresh()
        let interval = self?.detailsVisible == true ? 1.0 : 2.0
        do { try await Task.sleep(for: .seconds(interval)) } catch { return }
      }
    }
  }

  func stop() {
    monitorTask?.cancel()
    monitorTask = nil
    reset(to: nil)
  }

  func refresh() { request(allowPrompt: false, command: nil) }
  func requestAccess() { request(allowPrompt: true, command: nil) }

  func setDetailsVisible(_ visible: Bool, includesLyrics: Bool) {
    let next: AppleMusicReadMode = visible ? (includesLyrics ? .compact : .expanded) : .idle
    guard readMode != next else { return }
    readMode = next
    if visible && !busy {
      operation?.cancel()
      operation = nil
      refresh()
    }
  }

  func chooseTimedLyrics() {
    guard let track = state.track, let trackID = track.details?.trackID, !choosingLyrics else { return }
    choosingLyrics = true
    defer { choosingLyrics = false }
    let picker = NSOpenPanel()
    picker.title = "为《\(track.title)》添加歌词"
    picker.allowedContentTypes = [UTType(filenameExtension: "lrc", conformingTo: .text) ?? .plainText]
    picker.canChooseDirectories = false
    picker.allowsMultipleSelection = false
    NSApp.activate(ignoringOtherApps: true)
    guard picker.runModal() == .OK, let url = picker.url else { return }

    guard url.pathExtension.lowercased() == "lrc", let file = try? FileHandle(forReadingFrom: url) else {
      importLyricData(nil, for: trackID)
      return
    }
    defer { try? file.close() }
    // Associate with the original track even if Music advanced while the picker was visible.
    importLyricData(try? file.read(upToCount: AppleMusicLyrics.maximumBytes + 1), for: trackID)
  }

  func importLyricData(_ data: Data?, for trackID: String, feedbackDuration: Duration = .seconds(3)) {
    lyricFeedbackTask?.cancel()
    lyricFeedbackTask = nil
    let message: String
    if let data {
      if data.count > AppleMusicLyrics.maximumBytes {
        message = "歌词文件超过 256 KB"
      } else if let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16),
        case .timed(let lines) = AppleMusicLyrics.parse(text)
      {
        importedLyrics[trackID] = .timed(lines)
        lyricImportFailure = nil
        return
      } else {
        message = "未找到有效的同步歌词"
      }
    } else {
      message = "无法读取歌词文件"
    }
    lyricImportFailure = (trackID, message)
    // Both card sizes share one notice. Never leave it covering a previously playable lyric.
    lyricFeedbackTask = Task { [weak self] in
      do { try await Task.sleep(for: feedbackDuration) } catch { return }
      guard !Task.isCancelled else { return }
      self?.lyricImportFailure = nil
      self?.lyricFeedbackTask = nil
    }
  }

  func control(_ value: AppleMusicControl) {
    guard state.canControl, !busy else { return }
    request(allowPrompt: false, command: .control(value))
  }

  func seek(to position: TimeInterval, trackID: String) {
    guard detailsVisible, state.canControl, !busy, let details = state.track?.details,
      details.trackID == trackID, details.progress != nil, position.isFinite
    else { return }
    request(allowPrompt: false, command: .seek(position, trackID: trackID))
  }

  static func openMusic() {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
  }

  static func openAutomationSettings() {
    guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
    else { return }
    NSWorkspace.shared.open(url)
  }

  private static func runningPID() -> pid_t? {
    NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
      .first(where: { !$0.isTerminated })?.processIdentifier
  }

  private func reset(to running: pid_t?) {
    lyricFeedbackTask?.cancel()
    lyricFeedbackTask = nil
    lyricImportFailure = nil
    operation?.cancel()
    operation = nil
    revision += 1
    pid = running
    interaction = nil
    commandFailed = false
    state = running == nil ? .notRunning : .checking
  }

  private func request(allowPrompt: Bool, command: AppleMusicCommand?) {
    let running = Self.runningPID()
    if pid != running {
      reset(to: running)
      // A user command aimed at a previous process must not reach a replacement.
      if command != nil || allowPrompt { return }
    }
    guard let running else { return }
    let interactive = allowPrompt || command != nil
    if operation != nil {
      guard interactive, !busy else { return }
      operation?.cancel()
    }
    revision += 1
    let requestRevision = revision
    if interactive {
      if case let .seek(position, trackID) = command {
        interaction = .seeking(position, trackID: trackID)
      } else {
        interaction = .updating
      }
      commandFailed = false
    }
    let mode = readMode
    let cachedTrack = state.track
    operation = Task { [weak self] in
      let result = await Task.detached(priority: interactive ? .userInitiated : .utility) {
        AppleMusicEvents.perform(pid: running, allowPrompt: allowPrompt, command: command,
          mode: mode, cachedTrack: cachedTrack)
      }.value
      guard let self, !Task.isCancelled, self.revision == requestRevision else { return }
      self.operation = nil
      if Self.runningPID() != running {
        self.reset(to: Self.runningPID())
        return
      }
      if command != nil { self.commandFailed = result.commandFailed }
      if self.state != result.state { self.state = result.state }
      if interactive { self.interaction = nil }
    }
  }
}

enum AppleMusicEvents {
  struct Result: Sendable {
    let state: AppleMusicState
    var commandFailed = false
  }

  fileprivate static func perform(
    pid: pid_t, allowPrompt: Bool, command: AppleMusicCommand?, mode: AppleMusicReadMode,
    cachedTrack: AppleMusicTrack?
  ) -> Result {
    // Target an existing process, so polling cannot launch Music if it quits mid-request.
    let target = NSAppleEventDescriptor(processIdentifier: pid)
    let permission = AEDeterminePermissionToAutomateTarget(
      target.aeDesc, code("core"), code("getd"), allowPrompt)
    return resolve(permission: permission, readPlayback: { playback(target) },
      readTrack: { track(target, mode: mode, cachedTrack: cachedTrack) },
      command: command.map { value in
        { try perform(value, target: target) }
      })
  }

  private static func perform(_ command: AppleMusicCommand, target: NSAppleEventDescriptor) throws {
    switch command {
    case .control(let value):
      _ = try send(suite: "hook", event: value.rawValue, to: target)
    case .seek(let position, let trackID):
      guard let current = property("pTrk"), let playerPosition = property("pPos"),
        let duration = numeric(try? get("pDur", from: target, inside: current)),
        let targetPosition = validatedSeek(position, expectedTrackID: trackID,
          currentTrackID: identifier(target, inside: current), duration: duration)
      else { throw CocoaError(.coderInvalidValue) }
      _ = try send(suite: "core", event: "setd", to: target, directObject: playerPosition,
        value: NSAppleEventDescriptor(double: targetPosition))
    }
  }

  static func validatedSeek(
    _ position: TimeInterval, expectedTrackID: String, currentTrackID: String?, duration: TimeInterval
  ) -> TimeInterval? {
    guard !expectedTrackID.isEmpty, expectedTrackID == currentTrackID, position.isFinite,
      AppleMusicProgress.hasKnownDuration(duration) else { return nil }
    // Leave a small margin at the end so setting position does not advance the queue.
    return min(max(0, position), max(0, duration - 0.5))
  }

  static func resolve(
    permission: OSStatus, readPlayback: () -> AppleMusicPlayback?,
    readTrack: () -> AppleMusicTrack?, command: (() throws -> Void)? = nil
  ) -> Result {
    switch permission {
    case noErr: break
    case OSStatus(errAEEventWouldRequireUserConsent): return Result(state: .needsPermission)
    case OSStatus(errAEEventNotPermitted): return Result(state: .denied)
    default: return Result(state: .unavailable)
    }

    guard let initial = readPlayback() else {
      return Result(state: .unavailable, commandFailed: command != nil)
    }
    var failed = false
    if let command {
      // Button clicks can only operate on a still-active playback queue.
      if initial == .playing || initial == .paused {
        do { try command() }
        catch { failed = true }
      } else {
        failed = true
      }
    }
    guard let final = command == nil ? initial : readPlayback() else {
      return Result(state: .unavailable, commandFailed: failed)
    }
    let track = final == .stopped ? nil : readTrack()
    return Result(state: .player(final, track), commandFailed: failed)
  }

  private static func playback(_ target: NSAppleEventDescriptor) -> AppleMusicPlayback? {
    guard let value = try? get("pPlS", from: target) else { return nil }
    return AppleMusicPlayback(rawValue: value.enumCodeValue)
  }

  private static func track(
    _ target: NSAppleEventDescriptor, mode: AppleMusicReadMode, cachedTrack: AppleMusicTrack?
  ) -> AppleMusicTrack? {
    // Prefer a concrete track from Music over independently resolving a moving queue.
    if let current = try? get("pTrk", from: target), current.descriptorType == typeObjectSpecifier,
      let track = track(target, inside: current, mode: mode, cachedTrack: cachedTrack)
    { return track }
    guard let current = property("pTrk") else { return nil }
    return track(target, inside: current, mode: mode, cachedTrack: cachedTrack)
  }

  private static func track(
    _ target: NSAppleEventDescriptor, inside current: NSAppleEventDescriptor, mode: AppleMusicReadMode,
    cachedTrack: AppleMusicTrack?
  ) -> AppleMusicTrack? {
    // Snap the ID before metadata reads. A symbolic current-track reference can change
    // between requests, so compare again at the end before publishing any lyrics.
    let trackID = mode == .idle ? nil : identifier(target, inside: current)
    guard let name = clean(try? get("pnam", from: target, inside: current).stringValue) else { return nil }
    let artist = clean(try? get("pArt", from: target, inside: current).stringValue)
    let cached = cachedTrack?.title == name && cachedTrack?.artist == artist ? cachedTrack?.details : nil
    return AppleMusicTrack(title: name, artist: artist,
      details: mode == .idle ? nil : details(target, inside: current, trackID: trackID, cached: cached,
        title: name, artist: artist, includesLyrics: mode == .compact))
  }

  private static func details(
    _ target: NSAppleEventDescriptor, inside current: NSAppleEventDescriptor, trackID: String?,
    cached: AppleMusicDetails?, title: String, artist: String?, includesLyrics: Bool
  ) -> AppleMusicDetails? {
    let duration = numeric(try? get("pDur", from: target, inside: current))
    let elapsed = numeric(try? get("pPos", from: target))
    let now = ProcessInfo.processInfo.systemUptime
    let progress = duration.flatMap { length in
      elapsed.flatMap { AppleMusicProgress(position: $0, duration: length, sampledAt: now) }
    }
    let cover = AppleMusicArtwork.load(trackID: trackID, cached: cached, now: now) {
      artwork(target, inside: current)
    }
    let sameTrack = trackID != nil && cached?.trackID == trackID && cached?.progress?.duration == duration
    let cachedLyrics = sameTrack ? cached?.lyrics : nil
    let lyricsReadAt = sameTrack ? cached?.lyricsReadAt ?? 0 : 0
    let readsLyrics = includesLyrics && trackID != nil && (cachedLyrics == nil || now - lyricsReadAt >= 8)
    let lyrics = readsLyrics ? readLyrics(target, inside: current, title: title, artist: artist, duration: duration) : cachedLyrics
    // The position is global to Music. Verify it still belongs to the same track after
    // loading artwork and lyrics. Repeat the poll if Music switched in the meantime.
    if let trackID, identifier(target, inside: property("pTrk")) != trackID { return nil }
    return AppleMusicDetails(trackID: trackID, progress: progress, artworkSample: cover.sample,
      artworkReadAt: cover.readAt, lyrics: lyrics,
      lyricsReadAt: readsLyrics ? now : lyricsReadAt)
  }

  private static func readLyrics(
    _ target: NSAppleEventDescriptor, inside current: NSAppleEventDescriptor,
    title: String, artist: String?, duration: TimeInterval?
  ) -> AppleMusicLyrics {
    if let artist, let duration, AppleMusicProgress.hasKnownDuration(duration) {
      let album = clean(try? get("pAlb", from: target, inside: current).stringValue)
      let identity = AppleMusicCacheLyrics.Track(title: title, artist: artist, duration: duration, album: album)
      let fromCache = AppleMusicCacheLyrics.lyrics(for: identity)
      if case .timed = fromCache { return fromCache }
    }
    return AppleMusicLyrics.parse(try? get("pLyr", from: target, inside: current).stringValue)
  }

  private static func identifier(_ target: NSAppleEventDescriptor, inside current: NSAppleEventDescriptor?) -> String? {
    guard let current else { return nil }
    if let persistentID = clean(try? get("pPIS", from: target, inside: current).stringValue),
      persistentID.contains(where: { $0 != "0" }) { return persistentID }
    if let id = numeric(try? get("ID  ", from: target, inside: current)), id > 0, id <= Double(Int32.max) {
      return "id:\(Int32(id))"
    }
    return nil
  }

  private static func numeric(_ value: NSAppleEventDescriptor?) -> Double? {
    guard let value = value?.coerce(toDescriptorType: typeIEEE64BitFloatingPoint) else { return nil }
    let number = value.doubleValue
    return number.isFinite ? number : nil
  }

  private static func artwork(_ target: NSAppleEventDescriptor, inside track: NSAppleEventDescriptor) -> Data? {
    guard let artwork = specifier(code("cArt"), form: OSType(formAbsolutePosition),
      key: NSAppleEventDescriptor(int32: 1), inside: track),
      let raw = try? get("pRaw", from: target, inside: artwork)
    else { return nil }
    return artworkThumbnail(raw.data)
  }

  static func artworkThumbnail(_ data: Data) -> Data? {
    guard !data.isEmpty, data.count <= 16_000_000,
      let source = CGImageSourceCreateWithData(data as CFData, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0, width <= 36_000_000 / height,
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: 160,
      ] as CFDictionary)
    else { return nil }
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    return CGImageDestinationFinalize(destination) ? output as Data : nil
  }

  static func clean(_ value: String?) -> String? {
    guard let value else { return nil }
    let plain = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return plain.isEmpty ? nil : String(plain.prefix(200))
  }

  static func property(_ keyword: String, inside container: NSAppleEventDescriptor? = nil)
    -> NSAppleEventDescriptor?
  {
    specifier(cProperty, form: OSType(formPropertyID),
      key: NSAppleEventDescriptor(typeCode: code(keyword)), inside: container)
  }

  private static func specifier(
    _ kind: DescType, form: OSType, key: NSAppleEventDescriptor, inside container: NSAppleEventDescriptor?
  ) -> NSAppleEventDescriptor? {
    let record = NSAppleEventDescriptor.record()
    record.setDescriptor(NSAppleEventDescriptor(typeCode: kind), forKeyword: AEKeyword(keyAEDesiredClass))
    record.setDescriptor(NSAppleEventDescriptor(enumCode: form), forKeyword: AEKeyword(keyAEKeyForm))
    record.setDescriptor(key, forKeyword: AEKeyword(keyAEKeyData))
    record.setDescriptor(container ?? NSAppleEventDescriptor.null(), forKeyword: AEKeyword(keyAEContainer))
    return record.coerce(toDescriptorType: typeObjectSpecifier)
  }

  private static func get(
    _ keyword: String, from target: NSAppleEventDescriptor, inside container: NSAppleEventDescriptor? = nil
  ) throws -> NSAppleEventDescriptor {
    guard let object = property(keyword, inside: container) else {
      throw CocoaError(.coderInvalidValue)
    }
    let reply = try send(suite: "core", event: "getd", to: target, directObject: object)
    guard let value = reply.paramDescriptor(forKeyword: keyDirectObject) else {
      throw CocoaError(.coderInvalidValue)
    }
    return value
  }

  private static func send(
    suite: String, event: String, to target: NSAppleEventDescriptor,
    directObject: NSAppleEventDescriptor? = nil, value: NSAppleEventDescriptor? = nil
  ) throws -> NSAppleEventDescriptor {
    let request = NSAppleEventDescriptor(
      eventClass: code(suite), eventID: code(event), targetDescriptor: target,
      returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    if let directObject { request.setParam(directObject, forKeyword: keyDirectObject) }
    if let value { request.setParam(value, forKeyword: AEKeyword(keyAEData)) }
    let noPrompt = NSAppleEventDescriptor.SendOptions(rawValue: UInt(kAEDoNotPromptForUserConsent))
    let reply = try request.sendEvent(options: [.waitForReply, .neverInteract, noPrompt], timeout: 0.75)
    if let error = reply.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value, error != 0 {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(error))
    }
    return reply
  }

  static func code(_ value: String) -> FourCharCode {
    precondition(value.utf8.count == 4)
    return value.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) }
  }
}
