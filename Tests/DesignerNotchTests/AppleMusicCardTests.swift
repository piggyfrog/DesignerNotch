import ApplicationServices
import ImageIO
import IslandCore
import SwiftUI
import UniformTypeIdentifiers
import XCTest

@testable import DesignerNotch

final class AppleMusicCardTests: XCTestCase {
  func testMusicProgressAdvancesOnlyWhilePlayingAndStaysWithinTheTrack() throws {
    let progress = try XCTUnwrap(AppleMusicProgress(position: 10.5, duration: 12, sampledAt: 101))
    XCTAssertEqual(progress.displayedPosition(at: 102, playing: true), 11.5)
    XCTAssertEqual(progress.displayedPosition(at: 111, playing: true), 12)
    XCTAssertEqual(progress.displayedPosition(at: 111, playing: false), 10.5)
    let older = try XCTUnwrap(AppleMusicProgress(position: 1, duration: 120, sampledAt: 101))
    XCTAssertEqual(older.displayedPosition(at: 111, playing: true), 3)
    XCTAssertNil(AppleMusicProgress(position: 0, duration: 0, sampledAt: 101))
    XCTAssertNil(AppleMusicProgress(position: 0, duration: .infinity, sampledAt: 101))
    XCTAssertNil(AppleMusicProgress(position: .nan, duration: 120, sampledAt: 101))
  }

  func testProgressHoverShowsConsistentRemainingTimeAcrossDigitBoundaries() {
    let initial = MusicProgressTimes(position: 0, duration: 184.98)
    XCTAssertEqual(initial.elapsed, "0:00")
    XCTAssertEqual(initial.total, "3:04")
    XCTAssertEqual(initial.remaining, initial.total)
    let underHour = MusicProgressTimes(position: 1.6, duration: 3600.1)
    XCTAssertEqual(underHour.remaining, "59:59")
    XCTAssertEqual(underHour.accessibilityValue, "0:01 / 1:00:00，剩余 59:59")
    XCTAssertEqual(MusicProgressTimes(position: 3723, duration: 7446).remaining, "1:02:03")
    XCTAssertEqual(MusicProgressTimes(position: 7446, duration: 7446).remaining, "0:00")
    XCTAssertEqual(MusicProgressTimes(position: 240, duration: 120).elapsed, "2:00")
  }

  @MainActor func testMusicProgressReservesTheSameSpaceWhileDetailsLoad() throws {
    let progress = try XCTUnwrap(AppleMusicProgress(position: 3601, duration: 7302, sampledAt: 1))
    func height(_ sample: AppleMusicProgress?, trackID: String?, interaction: AppleMusicInteraction? = nil) -> CGFloat {
      let bar = AppleMusicProgressBar(progress: sample, trackID: trackID, playing: false,
        interaction: interaction, seek: { _, _ in XCTFail("Measuring must not seek") })
      return NSHostingView(rootView: bar.frame(width: 156)).fittingSize.height
    }
    let ready = height(progress, trackID: "track")
    XCTAssertGreaterThan(ready, MusicCardMetrics.progressTrackHeight)
    XCTAssertEqual(height(progress, trackID: nil), ready)
    XCTAssertEqual(height(nil, trackID: "track"), ready)
    XCTAssertEqual(height(progress, trackID: "track", interaction: .updating), ready)
    XCTAssertEqual(height(progress, trackID: "track", interaction: .seeking(5900, trackID: "track")), ready)
  }

  func testPendingMusicSeekUsesTheValidatedPositionOnlyForTheOriginalTrack() {
    let seek = AppleMusicInteraction.seeking(91.75, trackID: "A")
    XCTAssertEqual(seek.seekTarget(for: "A", duration: 125), 91.75)
    XCTAssertEqual(seek.seekTarget(for: "A", duration: 90), 89.5)
    XCTAssertNil(seek.seekTarget(for: "B", duration: 125))
    XCTAssertNil(seek.seekTarget(for: nil, duration: 125))
    XCTAssertNil(seek.seekTarget(for: "A", duration: 0))
    XCTAssertNil(AppleMusicInteraction.updating.seekTarget(for: "A", duration: 125))
  }

  func testMusicSeekRequiresTheSameTrackAndAKnownDuration() {
    XCTAssertEqual(AppleMusicEvents.validatedSeek(42.25, expectedTrackID: "track-a",
      currentTrackID: "track-a", duration: 120), 42.25)
    XCTAssertEqual(AppleMusicEvents.validatedSeek(120, expectedTrackID: "track-a",
      currentTrackID: "track-a", duration: 120), 119.5)
    XCTAssertNil(AppleMusicEvents.validatedSeek(42, expectedTrackID: "track-a",
      currentTrackID: "track-b", duration: 120))
    XCTAssertNil(AppleMusicEvents.validatedSeek(42, expectedTrackID: "track-a",
      currentTrackID: "track-a", duration: 0))
  }

  func testArtworkDecodingIsBoundedAndRejectsMissingOrInvalidData() throws {
    let bitmap = try XCTUnwrap(CGContext(data: nil, width: 480, height: 320,
      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    bitmap.setFillColor(red: 1, green: 0.1, blue: 0.1, alpha: 1)
    bitmap.fill(CGRect(x: 0, y: 0, width: 480, height: 320))
    let raw = NSMutableData()
    let writer = try XCTUnwrap(CGImageDestinationCreateWithData(raw, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(writer, try XCTUnwrap(bitmap.makeImage()), nil)
    XCTAssertTrue(CGImageDestinationFinalize(writer))
    let data = try XCTUnwrap(AppleMusicEvents.artworkThumbnail(raw as Data))
    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    XCTAssertEqual(image.width, 160)
    XCTAssertEqual(image.height, 107, accuracy: 1)
    XCTAssertNil(AppleMusicEvents.artworkThumbnail(Data()))
    XCTAssertNil(AppleMusicEvents.artworkThumbnail(Data([0xFF, 0xD8, 0xFF])))
  }

  func testLyricTintUsesTheLeadingArtworkHueAndKeepsTextLight() throws {
    let warm = try artworkFixture { bitmap in
      bitmap.setFillColor(red: 0.80, green: 0.26, blue: 0.09, alpha: 1)
      bitmap.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
      bitmap.setFillColor(red: 0.09, green: 0.60, blue: 0.80, alpha: 1)
      bitmap.fill(CGRect(x: 24, y: 0, width: 8, height: 32))
    }
    let tint = try XCTUnwrap(LyricArtworkTint(thumbnail: warm))
    XCTAssertGreaterThan(tint.red, tint.green)
    XCTAssertGreaterThan(tint.green, tint.blue)
    XCTAssertTrue([tint.red, tint.green, tint.blue].allSatisfy { (0.82...1).contains($0) })

    let gray = try artworkFixture { bitmap in
      bitmap.setFillColor(red: 0.54, green: 0.54, blue: 0.54, alpha: 1)
      bitmap.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
    }
    let transparent = try artworkFixture { bitmap in
      bitmap.setFillColor(red: 0.2, green: 0.85, blue: 0.6, alpha: 0.2)
      bitmap.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
    }
    XCTAssertNil(LyricArtworkTint(thumbnail: gray))
    XCTAssertNil(LyricArtworkTint(thumbnail: transparent))
    XCTAssertNil(LyricArtworkTint(thumbnail: Data()))
  }

  func testLyricTintFollowsTheCachedArtForTheSameTrackOnly() throws {
    let data = try artworkFixture { bitmap in
      bitmap.setFillColor(red: 0.18, green: 0.45, blue: 0.84, alpha: 1)
      bitmap.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
    }
    func details(_ id: String?, _ result: (sample: AppleMusicArtwork?, readAt: TimeInterval))
      -> AppleMusicDetails
    {
      AppleMusicDetails(trackID: id, progress: nil, artworkSample: result.sample,
        artworkReadAt: result.readAt, lyrics: nil, lyricsReadAt: 0)
    }
    let first = AppleMusicArtwork.load(trackID: "a", cached: nil, now: 1) { data }
    let trackA = details("a", first)
    let tint = try XCTUnwrap(trackA.lyricTint)
    XCTAssertGreaterThan(tint.blue, tint.red)
    XCTAssertNil(details(nil, first).lyricTint)

    let cached = AppleMusicArtwork.load(trackID: "a", cached: trackA, now: 22) {
      XCTFail("A repeat poll should use the decoded artwork and tint.")
      return nil
    }
    XCTAssertEqual(cached.sample, first.sample)
    XCTAssertEqual(cached.readAt, first.readAt)

    let missing = AppleMusicArtwork.load(trackID: "b", cached: trackA, now: 23) { nil }
    let trackB = details("b", missing)
    XCTAssertNil(trackB.artwork)
    XCTAssertNil(trackB.lyricTint)
    let waiting = AppleMusicArtwork.load(trackID: "b", cached: trackB, now: 24) {
      XCTFail("A missing cover should wait for the next retry.")
      return nil
    }
    XCTAssertNil(waiting.sample)
    let arrived = AppleMusicArtwork.load(trackID: "b", cached: trackB, now: 38) { data }
    XCTAssertNotNil(details("b", arrived).lyricTint)
  }

  private func artworkFixture(draw: (CGContext) -> Void) throws -> Data {
    let bitmap = try XCTUnwrap(CGContext(data: nil, width: 32, height: 32,
      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    draw(bitmap)
    let output = NSMutableData()
    let writer = try XCTUnwrap(CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(writer, try XCTUnwrap(bitmap.makeImage()), nil)
    XCTAssertTrue(CGImageDestinationFinalize(writer))
    return output as Data
  }

  @MainActor func testLyricFlipBlursAndFadesBothLinesWhileTheirVerticalPositionsChange() {
    for inserting in [true, false] {
      let rest = CompactLyricFlip(isInsertion: inserting, progress: 0).appearance
      let moving = CompactLyricFlip(isInsertion: inserting, progress: 0.5).appearance
      let edge = CompactLyricFlip(isInsertion: inserting, progress: 1).appearance
      XCTAssertEqual(rest.offset, 0)
      XCTAssertEqual(rest.blur, 0)
      XCTAssertEqual(rest.opacity, 1)
      XCTAssertEqual(moving.offset, inserting ? 4.5 : -4.5)
      XCTAssertGreaterThanOrEqual(moving.blur, 3)
      XCTAssertEqual(moving.opacity, 0.5)
      XCTAssertGreaterThan(edge.blur, moving.blur)
      XCTAssertEqual(edge.opacity, 0)
    }
  }

  func testPassiveReadsSeparatePlaybackFromMissingTrackAndAuthorization() {
    let track = AppleMusicTrack(title: "Fixture track", artist: "Fixture artist")
    XCTAssertEqual(AppleMusicEvents.resolve(
      permission: noErr, readPlayback: { .playing }, readTrack: { track }).state,
      .player(.playing, track))
    XCTAssertEqual(AppleMusicEvents.resolve(
      permission: noErr, readPlayback: { .paused }, readTrack: { nil }).state,
      .player(.paused, nil))
    XCTAssertEqual(AppleMusicEvents.resolve(
      permission: noErr, readPlayback: { .stopped }, readTrack: {
        XCTFail("Stopped music does not access stale queue metadata")
        return track
      }).state, .player(.stopped, nil))
    XCTAssertFalse(AppleMusicState.notRunning.showsActivity)

    for (error, expected): (OSStatus, AppleMusicState) in [
      (OSStatus(errAEEventWouldRequireUserConsent), .needsPermission),
      (OSStatus(errAEEventNotPermitted), .denied),
      (-600, .unavailable),
    ] {
      let snapshot = AppleMusicEvents.resolve(permission: error, readPlayback: {
        XCTFail("Permission failure must not send an Apple event")
        return .playing
      }, readTrack: { track })
      XCTAssertEqual(snapshot.state, expected)
      XCTAssertFalse(snapshot.state.canControl)
    }
  }

  func testInteractiveCommandIsSentOnceToAnActiveQueueAndUsesFreshState() {
    var playback: AppleMusicPlayback? = .playing
    var sent = 0
    let result = AppleMusicEvents.resolve(permission: noErr, readPlayback: { playback }, readTrack: {
      AppleMusicTrack(title: "Fixture track", artist: nil)
    }, command: {
      sent += 1
      playback = .paused
    })
    XCTAssertEqual(sent, 1)
    XCTAssertEqual(result.state.playback, .paused)
    XCTAssertNil(result.state.track?.artist)

    playback = .stopped
    XCTAssertTrue(AppleMusicEvents.resolve(
      permission: noErr, readPlayback: { playback }, readTrack: { nil },
      command: { sent += 1 }).commandFailed)
    XCTAssertEqual(sent, 1)

    playback = .playing
    XCTAssertEqual(AppleMusicEvents.resolve(
      permission: noErr, readPlayback: { playback }, readTrack: { nil },
      command: { playback = nil }).state, .unavailable)
  }

  func testMusicEventCodesAndTrackPropertyDescriptorsMatchMusicScriptingDictionary() throws {
    XCTAssertEqual(AppleMusicPlayback(rawValue: AppleMusicEvents.code("kPSP")), .playing)
    XCTAssertEqual(AppleMusicPlayback(rawValue: AppleMusicEvents.code("kPSp")), .paused)
    XCTAssertEqual(AppleMusicPlayback(rawValue: AppleMusicEvents.code("kPSS")), .stopped)
    XCTAssertNil(AppleMusicPlayback(rawValue: AppleMusicEvents.code("kPSF")))
    XCTAssertEqual([AppleMusicControl.previous, .playPause, .next].map(\.rawValue), ["Prev", "PlPs", "Next"])

    let current = try XCTUnwrap(AppleMusicEvents.property("pTrk"))
    let name = try XCTUnwrap(AppleMusicEvents.property("pnam", inside: current))
    XCTAssertEqual(current.descriptorType, typeObjectSpecifier)
    XCTAssertEqual(name.descriptorType, typeObjectSpecifier)
    XCTAssertEqual(AppleMusicEvents.clean("  \n "), nil)
    XCTAssertEqual(AppleMusicEvents.clean(" fixture\n title "), "fixture title")
  }

  func testMusicCardClosesToPinsAndDoesNotDismissWithPointerExit() {
    var state = IslandInteractionState(hasImages: false)
    state.openMusic()
    state.pointerExited(at: 10)
    XCTAssertFalse(state.advance(to: 12))
    XCTAssertEqual(state.mode, .music)
    state.closeMusic()
    XCTAssertEqual(state.mode, .strip)
    XCTAssertTrue(state.toolbarShown)
    XCTAssertFalse(state.hasImages)
    state.openMusic()
    state.dragEntered()
    XCTAssertEqual(state.mode, .strip)
  }

  func testToolbarCollapseRestoresIdleAndPreservesPins() {
    var state = IslandInteractionState(hasImages: true)
    for mode in [IslandInteractionMode.music, .musicCompact, .strip, .expanded] {
      switch mode {
      case .closed: XCTFail("This test requires visible content")
      case .music: state.openMusic()
      case .musicCompact: state.openMusic(); state.toggleMusicSize()
      case .strip: state.pointerEntered()
      case .expanded: state.openMain()
      }
      XCTAssertEqual(state.mode, mode)
      XCTAssertTrue(state.foldFromToolbar())
      XCTAssertEqual(state.mode, .closed)
      XCTAssertFalse(state.toolbarShown)
      XCTAssertTrue(state.hasImages)
    }
    XCTAssertFalse(state.foldFromToolbar())
  }

  func testCompactMusicKeepsTheSameWidthAndGlassAndRestoresExpandedPlayback() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    for hasNotch in [true, false] {
      var layout = NotchLayout(screen: screen, visible: screen.insetBy(dx: 0, dy: 24),
        safeTop: hasNotch ? 38 : 0, hardwareWidth: hasNotch ? 185 : 0)
      layout.showsFoldControl = true
      layout.showsMusicActivity = true
      let expanded = IslandVisualState(layout: layout, presentation: .musicCard,
        pinnedCount: 3, toolbarShown: true, actionsShown: false)
      let small = IslandVisualState(layout: layout, presentation: .musicCompact,
        pinnedCount: 3, toolbarShown: true, actionsShown: false, compactPinsVisible: true)
      let resting = IslandVisualState(layout: layout, presentation: .musicCompact,
        pinnedCount: 12, toolbarShown: true, actionsShown: true)
      XCTAssertEqual(small.bodyCanvas.width, expanded.bodyCanvas.width)
      XCTAssertEqual(small.bodyCanvas.width, small.outline.header.width)
      XCTAssertEqual(small.bodyCanvas.height,
        layout.compactPinStripInset + layout.recoveryBandHeight + PinnedStripMetrics.height)
      XCTAssertEqual(small.bodyCanvas.maxY, small.outline.header.minY)
      XCTAssertEqual(small.musicOpacity, 1)
      XCTAssertEqual(small.expandedMusicOpacity, 0)
      let inset = layout.canFitMusicBesideEyedropper ? layout.musicActionSpacing : 0
      let slot = layout.musicActionFrame(in: small.outline.header, trailingInset: inset)
      XCTAssertGreaterThanOrEqual(slot.minX, small.bodyCanvas.minX)
      XCTAssertEqual(slot.maxX + inset, layout.toolbarFrame(left: true).maxX, accuracy: 0.001)
      XCTAssertEqual(slot.height, layout.toolbarHeight)
      let imageRow = small.pinStripFrame(in: layout, pinnedCount: 3)
      XCTAssertEqual(imageRow.maxY, small.bodyCanvas.maxY - layout.compactPinStripInset - layout.recoveryBandHeight)
      XCTAssertEqual(layout.toolbarHeight - layout.compactPinStripInset, 8)
      XCTAssertGreaterThan(PinnedStripMetrics.inset, layout.toolbarHeight - layout.compactPinStripInset)
      XCTAssertEqual(imageRow.minY, small.bodyCanvas.minY)
      XCTAssertEqual(small.pinStripOpacity, 1)
      XCTAssertEqual(resting.bodyCanvas.height, layout.toolbarHeight)
      XCTAssertEqual(resting.bodyCanvas.width, resting.outline.header.width)
      XCTAssertEqual(resting.pinStripOpacity, 0)
      XCTAssertEqual(resting.actionsOpacity, 0)
      XCTAssertEqual(expanded.pinStripOpacity, 0)
      let wide = IslandVisualState(layout: layout, presentation: .musicCompact,
        pinnedCount: 12, toolbarShown: true, actionsShown: true, compactPinsVisible: true)
      XCTAssertGreaterThan(wide.bodyCanvas.width, wide.outline.header.width)
      XCTAssertEqual(wide.bodyCanvas.width, layout.frame(presentation: .pinnedStrip, pinnedCount: 12).width)
      let actions = layout.stripActionFrames(pinnedCount: 12, belowLyrics: true)
      XCTAssertEqual(wide.rightActions, actions.right)
      XCTAssertEqual(wide.actionsOpacity, 1)
      let widePins = wide.pinStripFrame(in: layout, pinnedCount: 12)
      XCTAssertEqual(widePins.minX, wide.bodyCanvas.minX)
      XCTAssertEqual(widePins.maxX, wide.bodyCanvas.maxX)
      let resizing = wide.interpolated(to: resting, progress: 0.5)
      XCTAssertEqual(resizing.bodyCanvas.midX, wide.bodyCanvas.midX, accuracy: 0.001)
      XCTAssertEqual(resizing.bodyCanvas.width, (wide.bodyCanvas.width + resting.bodyCanvas.width) / 2)
      XCTAssertEqual(resizing.compactMusicOpacity, 1)
      XCTAssertEqual(resizing.pinStripOpacity, 0.5)
      for phase in [wide, resizing, resting] {
        let header = phase.outline.header
        let artworkSlot = layout.musicActionFrame(in: header, trailingInset: inset)
        XCTAssertEqual(artworkSlot.midX, slot.midX, accuracy: 0.001)
        XCTAssertEqual(artworkSlot.minX - header.minX, slot.minX - small.outline.header.minX)
        let row = phase.bodyCanvas
        let painted = phase.outline.path(relativeTo: .zero)
        XCTAssertEqual(row.maxY, header.minY)
        for x in [row.minX + phase.outline.bottomRadius + 1, row.maxX - phase.outline.bottomRadius - 1] {
          XCTAssertTrue(painted.contains(CGPoint(x: x, y: row.maxY - 0.25)))
          if x < header.minX || x > header.maxX {
            XCTAssertFalse(painted.contains(CGPoint(x: x, y: row.maxY + 0.25)))
          }
        }
      }
      let inFlight = expanded.interpolated(to: small, progress: 0.5)
      XCTAssertEqual(inFlight.musicOpacity, 1)
      XCTAssertEqual(inFlight.expandedMusicOpacity, 0.5)
      XCTAssertEqual(inFlight.compactMusicOpacity, 0.5)
      XCTAssertEqual(inFlight.pinStripOpacity, 0.5)
    }

    var state = IslandInteractionState(hasImages: true)
    state.openMusic()
    state.toggleMusicSize()
    state.pointerExited(at: 10)
    XCTAssertTrue(state.advance(to: 12))
    XCTAssertEqual(state.mode, .musicCompact)
    state.imageAdded(hasImages: true)
    XCTAssertEqual(state.mode, .musicCompact)
    state.toggleMusicSize()
    XCTAssertEqual(state.mode, .music)
    state.toggleMusicSize()
    XCTAssertFalse(state.closeOnOutsideClick())
    XCTAssertEqual(state.mode, .musicCompact)
  }

  func testPinnedLyricsStayVisibleAcrossHoverDropsAndOutsideClicks() {
    var state = IslandInteractionState()
    state.openMusic()
    state.toggleMusicSize()
    XCTAssertTrue(state.compactMusicPinned)
    XCTAssertTrue(state.needsIdleTransition)
    state.pointerExited(at: 1)
    XCTAssertFalse(state.advance(to: 1.149))
    XCTAssertTrue(state.compactPinsVisible)
    state.pointerEntered()
    XCTAssertFalse(state.advance(to: 4))
    state.pointerExited(at: 4)
    XCTAssertTrue(state.advance(to: 4.15))
    XCTAssertFalse(state.compactPinsVisible)
    XCTAssertFalse(state.needsIdleTransition)
    XCTAssertTrue(state.toolbarShown)
    state.pointerEntered()
    XCTAssertTrue(state.compactPinsVisible)
    state.dragEntered()
    state.imageAdded(hasImages: true)
    XCTAssertFalse(state.closeOnOutsideClick())
    XCTAssertEqual(state.mode, .musicCompact)
    XCTAssertTrue(state.toolbarShown)
    XCTAssertTrue(state.hasImages)
  }

  func testCompactLyricsRevealPinsForADropOrClipboardOffer() {
    var state = IslandInteractionState()
    state.openMusic()
    state.toggleMusicSize()
    state.pointerExited(at: 1)
    XCTAssertTrue(state.advance(to: 3))
    XCTAssertFalse(state.compactPinsVisible)
    state.dragEntered()
    XCTAssertTrue(state.compactPinsVisible)
    XCTAssertTrue(state.cameraSingleClick())
    state.pointerExited(at: 4)
    XCTAssertTrue(state.advance(to: 6))
    XCTAssertFalse(state.showsStripActions)
    XCTAssertTrue(state.revealClipboardOffer(at: 7))
    XCTAssertTrue(state.compactPinsVisible)
    state.pointerExited(at: 7)
    XCTAssertFalse(state.advance(to: 9))
    XCTAssertTrue(state.advance(to: 11))
    XCTAssertFalse(state.compactPinsVisible)
    XCTAssertEqual(state.mode, .musicCompact)
  }

  func testPinnedLyricsReturnFromExpandedMusicAndWorkbenchAndClearOnFullFold() {
    var state = IslandInteractionState(hasImages: true)
    state.openMusic()
    state.toggleMusicSize()
    state.toggleMusicSize()
    XCTAssertEqual(state.mode, .music)
    XCTAssertTrue(state.closeOnOutsideClick())
    XCTAssertEqual(state.mode, .musicCompact)
    state.openMain()
    state.pointerExited(at: 4)
    XCTAssertTrue(state.advance(to: 6))
    XCTAssertEqual(state.mode, .musicCompact)
    state.cameraDoubleClick()
    XCTAssertEqual(state.mode, .closed)
    XCTAssertFalse(state.compactMusicPinned)
    XCTAssertTrue(state.waitsForPointerExit)
    state.pointerEntered()
    XCTAssertEqual(state.mode, .closed)
    state.cameraDoubleClick()
    XCTAssertEqual(state.mode, .expanded)
    XCTAssertTrue(state.hasImages)
  }

  func testCompactMusicUsesPlaybackInTheSlotAfterScreenshot() {
    XCTAssertEqual(NotchToolbarAction.visible(left: false, expanded: false, availableWidth: 76,
      buttonWidth: 32, showsCollapse: true, compactMusic: true), [.screenshot, .playPause])
    XCTAssertEqual(NotchToolbarAction.visible(left: false, expanded: false, availableWidth: 76,
      buttonWidth: 32, showsCollapse: true), [.screenshot, .collapse])
  }

  @MainActor func testInvalidLyricReplacementRestoresTimedLyricsAndNeverLabelsAnotherTrack() async throws {
    let monitor = AppleMusicMonitor()
    let previous = "[00:01.00]第一行"
    monitor.importLyricData(Data(previous.utf8), for: "A")
    monitor.importLyricData(Data("没有时间戳".utf8), for: "A", feedbackDuration: .zero)
    XCTAssertEqual(monitor.lyricImportMessage(for: "A"), "未找到有效的同步歌词")
    XCTAssertNil(monitor.lyricImportMessage(for: "B"))
    XCTAssertNil(monitor.lyricImportMessage(for: nil))
    for _ in 0..<100 where monitor.lyricImportMessage(for: "A") != nil {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertNil(monitor.lyricImportMessage(for: "A"))
    XCTAssertEqual(monitor.importedLyrics["A"], AppleMusicLyrics.parse(previous))
  }

  @MainActor func testLyricRetryReplacesOnlyItsOwnNoticeAndSuccessfulImportClearsIt() async throws {
    let monitor = AppleMusicMonitor()
    monitor.importLyricData(nil, for: "A", feedbackDuration: .zero)
    XCTAssertEqual(monitor.lyricImportMessage(for: "A"), "无法读取歌词文件")
    monitor.importLyricData(Data(count: AppleMusicLyrics.maximumBytes + 1), for: "B")
    await Task.yield()
    XCTAssertNil(monitor.lyricImportMessage(for: "A"))
    XCTAssertEqual(monitor.lyricImportMessage(for: "B"), "歌词文件超过 256 KB")
    XCTAssertTrue(monitor.importedLyrics.isEmpty)
    let valid = "[00:01.00]第二首"
    monitor.importLyricData(try XCTUnwrap(valid.data(using: .utf16)), for: "B")
    XCTAssertNil(monitor.lyricImportMessage(for: "B"))
    XCTAssertEqual(monitor.importedLyrics["B"], AppleMusicLyrics.parse(valid))
    monitor.importLyricData(nil, for: "B")
    monitor.stop()
    XCTAssertNil(monitor.lyricImportMessage(for: "B"))
  }

  func testLyricsRequireRealTimestampsAndFollowThePlayerAfterSeeking() throws {
    XCTAssertEqual(AppleMusicLyrics.parse(nil), .unavailable)
    XCTAssertEqual(AppleMusicLyrics.parse("[ar:Fixture]\n\n"), .unavailable)
    XCTAssertEqual(AppleMusicLyrics.parse("短句\n这是一整段没有时间戳的文本。"), .untimed)
    XCTAssertEqual(AppleMusicLyrics.parse("[00:69]Invalid time"), .untimed)

    let long = String(repeating: "这是一句用于测试单行溢出的歌词。", count: 8)
    let source = "\u{FEFF}[offset:+500]\r\n[00:03.00][00:09.000]短句\r\n[00:04.50]<00:04.50>\(long)\r\n[00:07.00]\r\n"
    guard case .timed(let lines) = AppleMusicLyrics.parse(source) else { return XCTFail("Expected timed cues") }
    XCTAssertEqual(lines.map(\.time), [2.5, 4, 6.5, 8.5])
    XCTAssertNil(AppleMusicLyrics.activeLine(in: lines, at: 2.49))
    XCTAssertEqual(AppleMusicLyrics.activeLine(in: lines, at: 2.5)?.text, "短句")
    XCTAssertEqual(AppleMusicLyrics.activeLine(in: lines, at: 4)?.text, long)
    XCTAssertNil(AppleMusicLyrics.activeLine(in: lines, at: 6.5))
    XCTAssertEqual(AppleMusicLyrics.activeLine(in: lines, at: 8.5)?.text, "短句")
    XCTAssertEqual(AppleMusicLyrics.activeLine(in: lines, at: 4.1)?.text, long)
  }

  func testLongLRCLinesReachTheirEndBeforeTheNextCueSilenceOrTrackEnd() throws {
    let source = "[offset:+500]\n[00:11.50]结尾\n[00:00]首句\n[00:02.50]中间\n[00:02.50]翻译\n[00:04.00]\n[00:05.50]长间奏前"
    guard case .timed(let lines) = AppleMusicLyrics.parse(source) else { return XCTFail("Expected timed cues") }
    let ranges = lines.map { CompactLyricMotion.interval(for: $0, trackDuration: 12) }
    XCTAssertEqual(ranges, [0...2, 2...3.5, 3.5...5, 5...9, 11...12])
    XCTAssertNil(AppleMusicLyrics.activeLine(in: lines, at: 4))
    XCTAssertEqual(AppleMusicLyrics.activeLine(in: lines, at: 10)?.text, "长间奏前")
    XCTAssertEqual(AppleMusicLyrics.activeLine(in: lines, at: 2)?.text, "中间 · 翻译")
    for cue in ranges {
      let duration = cue.upperBound - cue.lowerBound
      XCTAssertEqual(CompactLyricMotion.distance(overflow: 180, elapsed: 0, duration: duration), 0)
      XCTAssertEqual(CompactLyricMotion.distance(overflow: 180, elapsed: duration - 0.1, duration: duration), 180)
    }
    let explicit = AppleMusicLyrics.Line(time: 5, text: "同步", end: 11)
    XCTAssertEqual(CompactLyricMotion.interval(for: explicit, trackDuration: 12), 5...11)
    XCTAssertEqual(CompactLyricMotion.interval(for: explicit, trackDuration: 10), 5...10)
    XCTAssertEqual(CompactLyricMotion.interval(for: explicit, trackDuration: 4), 5...5)
  }

  func testCompactLyricDistanceKeepsShortTextStillAndEasesLongTextAcrossItsCue() {
    XCTAssertEqual(CompactLyricMotion.overflow(textWidth: 180, viewportWidth: 250), 0)
    XCTAssertEqual(CompactLyricMotion.overflow(textWidth: 250.3, viewportWidth: 250), 0)
    let overflow = CompactLyricMotion.overflow(textWidth: 410, viewportWidth: 250)
    XCTAssertEqual(overflow, 160)
    func distance(_ time: TimeInterval) -> CGFloat {
      CompactLyricMotion.distance(overflow: overflow, elapsed: time, duration: 4)
    }
    XCTAssertEqual(distance(0.4), 0)
    XCTAssertGreaterThan(distance(1), 0)
    XCTAssertLessThan(distance(1), distance(2))
    XCTAssertLessThan(distance(2), distance(3))
    XCTAssertEqual(distance(3.8), overflow)
    XCTAssertEqual(distance(8), overflow)
    XCTAssertEqual(distance(0), 0)
    XCTAssertEqual(CompactLyricMotion.distance(overflow: 0, elapsed: 2, duration: 4), 0)
  }

  func testShortLyricCentersOnIslandAndLongerTextNeverIntrudesIntoCover() {
    for height: CGFloat in [28, 32, 38, 40] {
      let metrics = CompactMusicRowMetrics(height: height, columnWidth: height, coverLeading: 4)
      let left = metrics.coverColumnSpan + CompactMusicRowMetrics.spacing
      let layout = metrics.lyricPlacement
      for width: CGFloat in [252, 300, 332, 492, 732] {
        let viewport = width - left - metrics.edgeInset
        for text: CGFloat in [40, 120, width - left * 2, viewport - 3, viewport, 980] {
          let x = left + layout.start(for: text, in: viewport)
          XCTAssertGreaterThanOrEqual(x, left)
          if text <= width - left * 2 {
            XCTAssertEqual(x + text / 2, width / 2)
          } else {
            XCTAssertEqual(x, left)
          }
          if text <= viewport { XCTAssertLessThanOrEqual(x + text, width - metrics.edgeInset) }
        }
      }
    }
  }

  func testShortMenuBarsPreserveArtworkAndLyricAlignment() {
    for height in stride(from: CGFloat(24), through: 32, by: 0.5) {
      let metrics = CompactMusicRowMetrics(height: height, columnWidth: height, coverLeading: 4)
      XCTAssertEqual(metrics.coverSize, 14)
      XCTAssertGreaterThanOrEqual((height - metrics.coverSize) / 2, 5)
      XCTAssertEqual(metrics.coverTarget, CGRect(x: 0, y: 0, width: height, height: height))
      XCTAssertEqual(metrics.coverColumnSpan, height + 4)
      XCTAssertEqual(metrics.edgeInset, 9)
      XCTAssertEqual(metrics.lyricHeight, height - 8)
    }
    for width in stride(from: CGFloat(1), through: 24, by: 1) {
      let metrics = CompactMusicRowMetrics(height: 24, columnWidth: width, coverLeading: 0)
      XCTAssertLessThanOrEqual(metrics.coverSize, metrics.coverTarget.width)
      XCTAssertLessThanOrEqual(metrics.coverTarget.maxX, metrics.coverColumnSpan)
    }
  }

  func testCompactMusicMatchesCoverInsetsWithoutMovingTheLyricColumn() {
    for height: CGFloat in [32, 38, 40] {
      let leading: CGFloat = 4
      let metrics = CompactMusicRowMetrics(height: height, columnWidth: height, coverLeading: leading)
      let verticalInset = (height - metrics.coverSize) / 2
      let leadingInset = metrics.coverTarget.midX - metrics.coverSize / 2
      XCTAssertEqual(verticalInset, 9)
      XCTAssertEqual(leadingInset, verticalInset)
      XCTAssertEqual(metrics.coverTarget, CGRect(x: 0, y: 0, width: height, height: height))
      XCTAssertEqual(metrics.coverColumnSpan, height + leading)
      XCTAssertEqual(metrics.lyricHeight, height - 8)
      XCTAssertEqual(metrics.edgeInset, 9)
    }
    let outside = CompactMusicRowMetrics(height: 32, columnWidth: 32, coverLeading: 90)
    XCTAssertEqual(outside.coverSize, 8)
    XCTAssertEqual(outside.coverTarget, CGRect(x: 0, y: 0, width: 32, height: 32))
    XCTAssertFalse(outside.coverTarget.contains(CGPoint(x: 106, y: 16)))
    XCTAssertEqual(outside.coverColumnSpan, 122)
    XCTAssertEqual(outside.lyricHeight, 24)
    XCTAssertEqual(outside.edgeInset, 12)
    let narrow = CompactMusicRowMetrics(height: 32, columnWidth: 20, coverLeading: 4)
    XCTAssertEqual(narrow.coverSize, 16)
    XCTAssertEqual(narrow.coverTarget.midX, 16)
    XCTAssertLessThanOrEqual(narrow.coverTarget.maxX, narrow.coverColumnSpan)
    XCTAssertEqual(narrow.lyricHeight, 24)
  }

  @MainActor func testBlackCoverHasAnInsideEdgeWithoutPaintingTheLargerHitArea() throws {
    let black = try artworkFixture { bitmap in
      bitmap.setFillColor(gray: 0, alpha: 1)
      bitmap.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
    }
    for (size, target): (CGFloat, CGFloat) in [(14, 24), (16, 28), (52, 52), (102, 102)] {
      let cover = AppleMusicCoverButton(data: black, size: size, targetSize: target,
        compact: size < 24, action: {})
      let renderer = ImageRenderer(content: cover.background(.black))
      renderer.scale = 2
      let pixels = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
      XCTAssertEqual(pixels.pixelsWide, Int(target * 2))
      let y = pixels.pixelsHigh / 2
      let edge = Int(target - size)
      func brightness(at x: Int) throws -> CGFloat {
        try XCTUnwrap(pixels.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.redComponent)
      }
      XCTAssertGreaterThan(try brightness(at: edge), 0.04)
      XCTAssertLessThan(try brightness(at: pixels.pixelsWide / 2), 0.02)
      if edge > 0 { XCTAssertLessThan(try brightness(at: edge - 1), 0.02) }
    }
  }

  func testCoverInteractionContainsArtworkAndDoesNotExtendIntoLyrics() {
    for width in stride(from: CGFloat(1), through: 32, by: 1) {
      for leading: CGFloat in [0, 4, 34, 54, 90] {
        let metrics = CompactMusicRowMetrics(height: 32, columnWidth: width, coverLeading: leading)
        let target = metrics.coverTarget
        XCTAssertGreaterThanOrEqual(target.minX, 0)
        XCTAssertGreaterThanOrEqual(target.width, metrics.coverSize)
        XCTAssertEqual(target.midY, 16)
        XCTAssertLessThanOrEqual(target.maxX, metrics.coverColumnSpan)
        XCTAssertEqual(metrics.coverColumnSpan, width + leading)
      }
    }
  }

  func testRealMusicActivityExtendsHeaderWithoutShowingCaptureTools() {
    var layout = NotchLayout(screen: CGRect(x: 0, y: 0, width: 1512, height: 982),
      visible: CGRect(x: 0, y: 24, width: 1512, height: 918), safeTop: 40, hardwareWidth: 180)
    layout.showsMusicActivity = true
    let idle = IslandVisualState(layout: layout, presentation: .compact, pinnedCount: 4,
      toolbarShown: false, actionsShown: false, idleMusicShown: true)
    XCTAssertEqual(idle.toolbarOpacity, 1)
    XCTAssertEqual(idle.toolsOpacity, 0)
    XCTAssertEqual(idle.outline.header.width, layout.hardwareWidth + 2 * (layout.toolbarActionWidth + 4))
    XCTAssertEqual(idle.outline.header.height, layout.toolbarHeight)
    XCTAssertGreaterThanOrEqual(layout.wingWidth, 2 * layout.toolbarActionWidth + NotchToolbarAction.spacing)
    let playback = CGPoint(x: layout.toggleHandleFrame.maxX + layout.toolbarActionWidth / 2,
      y: idle.outline.header.midY)
    XCTAssertTrue(idle.outline.header.contains(playback))
    XCTAssertFalse(layout.musicToolsHoverRegion.contains(playback))
    XCTAssertTrue(layout.musicToolsHoverRegion.contains(CGPoint(x: layout.centerX, y: idle.outline.header.midY)))
    XCTAssertTrue(layout.musicToolsHoverRegion.contains(CGPoint(x: layout.centerX, y: layout.contentTop - 1)))
    XCTAssertFalse(layout.musicToolsHoverRegion.contains(CGPoint(x: playback.x, y: layout.contentTop - 1)))
    XCTAssertFalse(layout.musicToolsHoverRegion.contains(CGPoint(x: layout.centerX, y: layout.contentTop - 9)))
    XCTAssertEqual(AppleMusicPlayback.playing.playPauseSymbol.rawValue, "pause.fill")
    XCTAssertEqual(AppleMusicPlayback.paused.playPauseSymbol.rawValue, "play.fill")
    let hover = IslandVisualState(layout: layout, presentation: .pinnedStrip, pinnedCount: 4,
      toolbarShown: true, actionsShown: false)
    XCTAssertEqual(hover.toolsOpacity, 1)
    XCTAssertEqual(hover.musicOpacity, 0)
    XCTAssertGreaterThan(hover.outline.header.width, idle.outline.header.width)
    let detail = IslandVisualState(layout: layout, presentation: .musicCard, pinnedCount: 4,
      toolbarShown: true, actionsShown: true)
    XCTAssertEqual(detail.musicOpacity, 1)
    XCTAssertEqual(detail.actionsOpacity, 0)
    XCTAssertGreaterThan(detail.outline.body.height, hover.outline.body.height)
    XCTAssertEqual(detail.outline.header, hover.outline.header)
    for outline in [detail.outline, idle.outline.interpolated(to: detail.outline, progress: 0.5)] {
      let contour = outline.path(relativeTo: .zero)
      let seam = outline.header.minY
      for y in [seam + 0.25, seam - 0.25] {
        XCTAssertTrue(contour.contains(CGPoint(x: layout.centerX, y: y)))
        XCTAssertTrue(contour.contains(CGPoint(x: outline.header.maxX - 1, y: y)))
      }
    }
  }

  func testMusicCardJoinsBothToolbarEdgesWithAndWithoutPlayback() {
    for (width, notchHeight, notchWidth): (CGFloat, CGFloat, CGFloat) in [(1512, 32, 185), (1280, 0, 0), (320, 32, 185)] {
      let screen = CGRect(x: -width, y: 0, width: width, height: 920)
      var layout = NotchLayout(screen: screen, visible: screen.insetBy(dx: 0, dy: 24),
        safeTop: notchHeight, hardwareWidth: notchWidth,
        hardwareMidX: notchWidth > 0 ? screen.midX + 8 : nil, backingScale: 2)
      for showsActivity in [false, true] {
        layout.showsMusicActivity = showsActivity
        layout.showsFoldControl = true
        let detail = IslandVisualState(layout: layout, presentation: .musicCard, pinnedCount: 12,
          toolbarShown: true, actionsShown: false)
        let upper = detail.outline.header
        let lower = detail.outline.body
        XCTAssertEqual(lower.minX, upper.minX, accuracy: 0.001)
        XCTAssertEqual(lower.maxX, upper.maxX, accuracy: 0.001)
        XCTAssertEqual(lower.maxY, upper.minY, accuracy: 0.001)
        let usesHorizontal = width == 1512
        XCTAssertEqual(layout.usesHorizontalMusicCard, usesHorizontal)
        let panelHeight: CGFloat = showsActivity ? (usesHorizontal ? 130 : 170) : 96
        XCTAssertEqual(lower.height, panelHeight + layout.recoveryBandHeight, accuracy: 0.001)
        if usesHorizontal {
          let controlsWidth = layout.toolbarWidth - 2 * MusicCardMetrics.inset - MusicCardMetrics.columnGap
            - MusicCardMetrics.coverSize
          XCTAssertGreaterThanOrEqual(controlsWidth,
            MusicCardMetrics.playbackButtonSize * 3 + MusicCardMetrics.playbackButtonGap * 2)
        }
        var failedLayout = layout
        failedLayout.musicCommandFailed = true
        let failedCard = failedLayout.frame(presentation: .musicCard)
        XCTAssertEqual(failedCard.height - lower.height, 24, accuracy: 0.001)
        XCTAssertEqual(failedCard.width, lower.width, accuracy: 0.001)
        // The screenshot button retains its own slot; the fold icon stays outside the notch.
        XCTAssertGreaterThanOrEqual(layout.rightWingWidth + 0.001,
          2 * layout.toolbarActionWidth + NotchToolbarAction.spacing)
      }
    }
  }
}
