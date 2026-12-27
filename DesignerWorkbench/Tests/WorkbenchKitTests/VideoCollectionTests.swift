import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import WorkbenchKit

@MainActor final class VideoCollectionTests: XCTestCase {
  func testReplaySeeksToTheBeginningOnlyAtPlaybackEndAndRespectsCancellation() async throws {
    let folder = try LibraryVideo.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("replay.mov")
    try await TestVideo.write(to: url)
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let duration = try await LibraryVideo.loadDuration(of: asset)
    let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
    player.isMuted = true
    defer { player.pause(); player.replaceCurrentItem(with: nil) }
    let last = CMTime(value: 89, timescale: 30)
    XCTAssertEqual(VideoPlaybackAction(playing: false, position: last, duration: duration), .play)
    XCTAssertEqual(VideoPlaybackAction(playing: true, position: duration, duration: duration), .pause)
    let reachedEnd = await player.seek(to: duration, toleranceBefore: .zero, toleranceAfter: .zero)
    XCTAssertTrue(reachedEnd)
    let action = VideoPlaybackAction(playing: false, position: player.currentTime(), duration: duration)
    XCTAssertEqual(action, .replay)
    XCTAssertEqual(action.title, "从头播放")
    let cancelled = Task { @MainActor in try await VideoPlaybackAction.replay(player) }
    cancelled.cancel()
    do {
      try await cancelled.value
      XCTFail("A cancelled restart must not play")
    } catch is CancellationError {}
    XCTAssertEqual(player.currentTime(), duration)
    XCTAssertEqual(player.timeControlStatus, .paused)
    try await VideoPlaybackAction.replay(player)
    XCTAssertLessThan(player.currentTime(), last)
    XCTAssertNotEqual(player.timeControlStatus, .paused)
  }

  func testVolumeMuteAndDragToZeroRestoreTheLastAudibleSetting() {
    let player = AVPlayer()
    var volume = VideoPlayerVolume()
    volume.adjust(to: 0.63)
    volume.editingChanged(true)
    volume.adjust(to: 0.01)
    volume.adjust(to: 0)
    volume.editingChanged(false)
    volume.apply(to: player)
    XCTAssertTrue(player.isMuted)
    XCTAssertEqual(volume.sliderValue, 0)
    XCTAssertEqual(volume.muteAction, "取消静音")
    XCTAssertEqual(volume.percentage, "0%")
    XCTAssertEqual(volume.symbol, "speaker.slash")

    volume.toggleMute()
    volume.apply(to: player)
    XCTAssertFalse(player.isMuted)
    XCTAssertEqual(player.volume, 0.63, accuracy: 0.001)
    XCTAssertEqual(volume.percentage, "63%")
    XCTAssertEqual(volume.sliderValue, 0.63)
    XCTAssertEqual(volume.muteAction, "静音")
    volume.toggleMute()
    volume.apply(to: player)
    XCTAssertTrue(player.isMuted)
    volume.adjust(to: 0.2)
    volume.apply(to: player)
    XCTAssertFalse(player.isMuted)
    XCTAssertEqual(player.volume, 0.2, accuracy: 0.001)
    XCTAssertEqual(volume.percentage, "20%")
    volume.adjust(to: .nan)
    XCTAssertEqual(volume.percentage, "20%")
    volume.adjust(to: 1.2)
    XCTAssertEqual(volume.percentage, "100%")
  }

  func testVolumeFollowsNativeControlsWhenReturningFromTrim() {
    let player = AVPlayer()
    var volume = VideoPlayerVolume()
    player.volume = 0.37
    player.isMuted = true
    volume.sync(from: player)
    XCTAssertEqual(volume.sliderValue, 0)
    XCTAssertEqual(volume.muteAction, "取消静音")
    volume.toggleMute()
    volume.apply(to: player)
    XCTAssertEqual(volume.percentage, "37%")
    XCTAssertFalse(player.isMuted)
    player.volume = 0
    volume.sync(from: player)
    XCTAssertTrue(volume.isMuted)
    volume.toggleMute()
    XCTAssertEqual(volume.percentage, "37%")
    player.volume = 0.71
    volume.sync(from: player)
    XCTAssertFalse(volume.isMuted)
    XCTAssertEqual(volume.percentage, "71%")
  }

  func testTrimControlsReportWhySavingIsUnavailableAndKeepValidBoundaries() throws {
    var clip = VideoTrimSelection(duration: CMTime(value: 3, timescale: 1))
    XCTAssertTrue(clip.canTrim)
    XCTAssertEqual(clip.saveIssue, "先调整起点或终点，再另存片段")
    XCTAssertNil(clip.setBoundary(.nan, isStart: true))
    XCTAssertEqual(clip.setBoundary(0.4, isStart: true), 0.4)
    XCTAssertNil(clip.saveIssue)
    XCTAssertEqual(clip.setBoundary(0.2, isStart: false), 0.5)
    XCTAssertEqual(try clip.range().duration.seconds, 0.1, accuracy: 0.000001)
    XCTAssertEqual(clip.setBoundary(1.8, isStart: true), 0.4)
    XCTAssertEqual(clip.setBoundary(-1, isStart: true), 0)
    XCTAssertEqual(clip.setBoundary(5, isStart: false), 3)
    XCTAssertNotNil(clip.saveIssue)
    var short = VideoTrimSelection(duration: CMTime(value: 1, timescale: 10))
    XCTAssertFalse(short.canTrim)
    XCTAssertEqual(short.saveIssue, "视频不超过 0.1 秒，无法再裁剪")
    XCTAssertNil(short.setBoundary(0.02, isStart: true))
    XCTAssertEqual(try short.range().duration.seconds, 0.1, accuracy: 0.000001)
  }

  func testTimeLabelHandlesUnavailableOrInvalidPlayerTimes() {
    XCTAssertEqual(LibraryVideo.timeLabel(CMTime.invalid.seconds, precise: true), "--:--.--")
    XCTAssertEqual(LibraryVideo.timeLabel(.infinity), "--:--")
    XCTAssertEqual(LibraryVideo.timeLabel(.greatestFiniteMagnitude), "--:--")
    XCTAssertEqual(LibraryVideo.timeLabel(-1), "0:00")
    XCTAssertEqual(LibraryVideo.timeLabel(3_725.125, precise: true), "1:02:05.12")
    XCTAssertEqual(LibraryVideo.timeLabel(0.29, precise: true), "0:00.29")
    XCTAssertEqual(LibraryVideo.timeLabel(0.28999, precise: true), "0:00.28")
    XCTAssertEqual(LibraryVideo.TimePrecision.milliseconds.label(3725.125), "1:02:05.125")
    XCTAssertEqual(LibraryVideo.TimePrecision.milliseconds.label(.nan), "--:--.---")
    XCTAssertEqual(LibraryVideo.TimePrecision.milliseconds.label(.greatestFiniteMagnitude), "--:--.---")
  }

  func testPosterBadgesAvoidTheHoverTitleAndItsFadeWithoutChangingOtherPreviews() {
    for inset: CGFloat in [40, 42] {
      for width: CGFloat in [110, 124, 152, 160] {
        let size = CGSize(width: width, height: width * 9 / 16)
        XCTAssertEqual(VideoPosterBadgeLayout(size: size, captionInset: inset), .inline)
      }
      for width in stride(from: CGFloat(178), through: 320, by: 0.5) {
        let size = CGSize(width: width, height: width * 9 / 16)
        let layout = VideoPosterBadgeLayout(size: size, captionInset: inset)
        guard case .centered(let diameter, let offset) = layout else { return XCTFail("Missing play mark") }
        XCTAssertTrue((24...32).contains(diameter))
        XCTAssertTrue((-5...0).contains(offset))
        XCTAssertGreaterThanOrEqual((size.height - diameter) / 2 + offset, 26)
        XCTAssertLessThanOrEqual((size.height + diameter) / 2 + offset, size.height - inset)
        if size.height >= 2 * inset + diameter { XCTAssertEqual(offset, 0) }
      }
    }
    XCTAssertEqual(VideoPosterBadgeLayout(size: CGSize(width: 42, height: 42), captionInset: 0), .thumbnail)
    XCTAssertEqual(VideoPosterBadgeLayout(size: CGSize(width: 84, height: 68), captionInset: 0),
      .centered(diameter: 16, offset: 0))
    XCTAssertEqual(VideoPosterBadgeLayout(size: CGSize(width: 224, height: 166), captionInset: 0),
      .centered(diameter: 32, offset: 0))
  }

  func testPosterKeepsShortClipsVisibleAndShowsExtraPrecisionOnlyWhenNeeded() {
    let short = VideoPosterDuration(0.375)
    XCTAssertEqual(short.label, "0:00.375")
    XCTAssertEqual(short.label, short.detail)
    XCTAssertEqual(VideoPosterDuration(1.0 / 240).label, "0:00.004")
    XCTAssertEqual(VideoPosterDuration(0.0005).detail, "不足 1 毫秒")
    let fractional = VideoPosterDuration(1.5)
    XCTAssertEqual(fractional.label, "0:01")
    XCTAssertEqual(fractional.help, "视频时长 0:01.500")
    let whole = VideoPosterDuration(3701)
    XCTAssertEqual(whole.label, "1:01:41")
    XCTAssertEqual(whole.detail, whole.label)
    XCTAssertEqual(VideoPosterDuration(.nan).label, "--:--")
  }

  func testHighFrameRatePreviewsAndCapturedFilesDistinguishAdjacentSamples() async throws {
    let folder = try LibraryVideo.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    for (rate, secondLabel): (Int32, String) in [(30, "0:00.03"), (120, "0:00.008"), (240, "0:00.004")] {
      let file = folder.appendingPathComponent("rate-\(rate).mov")
      try await TestVideo.write(to: file, frameRate: rate)
      let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
      let precision = await LibraryVideo.framePrecision(in: asset)
      XCTAssertEqual(precision, rate > 100 ? .milliseconds : .centiseconds)
      let start = try await LibraryVideo.captureFrame(at: .zero, in: asset)
      let nextTime = CMTime(value: 1, timescale: rate)
      let next = try await LibraryVideo.captureFrame(at: nextTime, in: asset)
      let preview = try await LibraryVideo.timelinePreview(at: nextTime, in: asset)
      XCTAssertEqual(next.time, preview.time)
      XCTAssertEqual(next.timestamp, secondLabel)
      XCTAssertEqual(next.timestamp, precision.label(preview.time.seconds))
      XCTAssertNotEqual(start.fileName(for: "片段.mov"), next.fileName(for: "片段.mov"))
      let stamps = (0..<90).map { precision.label(CMTime(value: Int64($0), timescale: rate).seconds) }
      XCTAssertEqual(Set(stamps).count, stamps.count)
    }
  }

  func testVideoPosterUsesOrientedSizeAndReusesUnchangedMovieOnFocus() async throws {
    let folder = try LibraryVideo.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("vertical.mov")
    let rotation = CGAffineTransform(translationX: 96, y: 0).rotated(by: .pi / 2)
    try await TestVideo.write(to: file, transform: rotation)
    let first = await VideoPosters.frame(for: file, revision: 1)
    let refreshed = await VideoPosters.frame(for: file, revision: 2)
    XCTAssertEqual(try XCTUnwrap(first?.aspectRatio), 96.0 / 160.0, accuracy: 0.001)
    XCTAssertTrue(first === refreshed)
  }

  func testVideoPosterRejectsStaleFramesWhenTheFileChangesAtTheSamePath() async throws {
    let folder = try LibraryVideo.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let movie = folder.appendingPathComponent("poster.mov")
    try await TestVideo.write(to: movie)
    let original = try Data(contentsOf: movie)
    let initial = await VideoPosters.frame(for: movie, revision: 1)
    XCTAssertNotNil(initial?.image)
    XCTAssertEqual(try XCTUnwrap(initial?.duration), 3, accuracy: 0.05)

    try Data(repeating: 0, count: original.count).write(to: movie, options: .atomic)
    let damaged = await VideoPosters.frame(for: movie, revision: 1)
    XCTAssertNil(damaged)
    try FileManager.default.removeItem(at: movie)
    let missing = await VideoPosters.frame(for: movie, revision: 1)
    XCTAssertNil(missing)
    try await TestVideo.write(to: movie, frameRate: 60)
    let restored = await VideoPosters.frame(for: movie, revision: 1)
    XCTAssertNotNil(restored?.image)
    XCTAssertEqual(try XCTUnwrap(restored?.duration), 1.5, accuracy: 0.05)
    XCTAssertNotEqual(initial?.version, restored?.version)
  }

  func testLargeLocalMovieAllowsFrameExtractionAndVerifiedFormatConversion() async throws {
    let root = try LibraryVideo.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let movie = root.appendingPathComponent("large.mov")
    try await TestVideo.write(to: movie)
    try TestVideo.appendFreeSpace(to: movie)
    let model = WorkbenchModel(root: root.appendingPathComponent("isolated"))
    XCTAssertTrue(model.importFile(movie))
    let item = try XCTUnwrap(model.items.first)
    let file = try XCTUnwrap(model.url(for: item))
    XCTAssertNil(ThumbnailFileVersion.read(file), "The default still protects in-memory image decoding")
    let poster = await VideoPosters.frame(for: file, revision: 0)
    XCTAssertNotNil(poster?.image)
    let asset = AVURLAsset(url: file)
    let duration = try await LibraryVideo.loadDuration(of: asset)
    XCTAssertEqual(duration.seconds, 3, accuracy: 0.05)
    let png = try await LibraryVideo.framePNG(at: .zero, in: asset)
    XCTAssertFalse(png.isEmpty)

    let plan = try await MediaFormatConverter.prepare(file: file, kind: .videos)
    XCTAssertGreaterThan(plan.version.bytes, 100_000_000)
    let output = root.appendingPathComponent("converted.mp4")
    try await MediaFormatConverter.convert(file: file, version: plan.version, to: .video(.mp4), output: output)
    let result = try model.commitFormatConversion(output, item: item, version: plan.version, destination: .copy)
    XCTAssertNotEqual(result.item.id, item.id)
    XCTAssertNotNil(model.url(for: item))
  }

  func testTrimRejectsInvalidTimesAndPreservesFractionalOffsets() throws {
    let duration = CMTime(value: 1800, timescale: 600)
    let invalidTimes: [(Double, Double)] = [(-1, 1), (2, 1), (1, 1), (1, 4), (.nan, 2)]
    for (start, end) in invalidTimes {
      XCTAssertThrowsError(try LibraryVideo.trimRange(start: start, end: end, duration: duration))
    }
    let range = try LibraryVideo.trimRange(start: 0.25, end: 1.5, duration: duration)
    XCTAssertEqual(range.start.seconds, 0.25, accuracy: 0.000001)
    XCTAssertEqual(range.duration.seconds, 1.25, accuracy: 0.000001)
  }

  func testCurrentFramePNGReflectsThePlayheadAndTheFinalFrame() async throws {
    let folder = try LibraryVideo.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let video = folder.appendingPathComponent("fixture.mov")
    let rotation = CGAffineTransform(translationX: 96, y: 0).rotated(by: .pi / 2)
    try await TestVideo.write(to: video, transform: rotation)
    let asset = AVURLAsset(url: video, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let duration = try await LibraryVideo.loadDuration(of: asset)
    let sampler = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
      bytesPerRow: 1, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))

    func brightness(at time: CMTime) async throws -> Int {
      let data = try await LibraryVideo.framePNG(at: time, in: asset)
      let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
      XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.png.identifier)
      let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
      XCTAssertEqual(frame.width, 96)
      XCTAssertEqual(frame.height, 160)
      let pixel = try XCTUnwrap(frame.cropping(to: CGRect(x: 48, y: 80, width: 1, height: 1)))
      sampler.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
      return Int(try XCTUnwrap(sampler.data).load(as: UInt8.self))
    }

    let early = try await brightness(at: CMTime(value: 413, timescale: 1_000))
    let late = try await brightness(at: CMTime(value: 2_251, timescale: 1_000))
    let final = try await brightness(at: duration)
    XCTAssertLessThan(early + 30, late)
    XCTAssertEqual(final, late, accuracy: 2)
  }

  func testTimelineHoverAdvancesDuringMovementAndKeepsOnlyTheNewestQueuedPoint() async throws {
    let sampler = LibraryVideoTimeline.PreviewSampler()
    defer { sampler.cancel() }
    var requested: [Double] = []
    var busy = false
    func draw(_ fraction: Double) async {
      XCTAssertFalse(busy)
      busy = true
      defer { busy = false }
      requested.append(fraction)
      if requested.count == 1 {
        for next in [0.22, 0.45, 0.71, 0.64] {
          sampler.request(next, dragging: false, sample: draw)
          await Task.yield()
        }
      }
    }
    sampler.request(0.1, dragging: false, sample: draw)
    sampler.request(0.2, dragging: false, sample: draw)
    let end = ContinuousClock.now.advanced(by: .seconds(2))
    while requested.count < 2 && ContinuousClock.now < end {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(requested, [0.2, 0.64])
    XCTAssertEqual(sampler.target, 0.64)
  }

  func testTimelineLeaveAndReleaseDiscardPendingWorkWithoutCancellingTheNextHover() async throws {
    let sampler = LibraryVideoTimeline.PreviewSampler()
    defer { sampler.cancel() }
    var drawn: [Double] = []
    func draw(_ fraction: Double) async { drawn.append(fraction) }
    sampler.request(0.35, dragging: false, sample: draw)
    sampler.cancel()
    XCTAssertNil(sampler.target)
    sampler.request(0.65, dragging: true, sample: draw)
    sampler.cancel(keepingTarget: true)
    XCTAssertEqual(sampler.target, 0.65)
    sampler.request(0.15, dragging: false, sample: draw)
    let end = ContinuousClock.now.advanced(by: .seconds(2))
    while drawn.isEmpty && ContinuousClock.now < end {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(drawn, [0.15])
    sampler.cancel()
    XCTAssertNil(sampler.target)
  }

  func testTimelineOnlyShowsNearbySamplesAndRequiresAnExactPositionWhileTracking() {
    let shows = LibraryVideoTimeline.Preview.showsSample
    XCTAssertTrue(shows(0.7, 0.7, 480, true))
    XCTAssertTrue(shows(0.7, 0.74, 480, false))
    XCTAssertFalse(shows(0.7, 0.74, 480, true))
    XCTAssertFalse(shows(0.1, 0.65, 480, false))
    XCTAssertFalse(shows(0.4, 0.58, 124, false))
    XCTAssertFalse(shows(0.6, 0.65, 1000, false))
    XCTAssertFalse(shows(0.3, .nan, 480, false))
    XCTAssertFalse(shows(0.3, 0.3, 0, false))
  }

  func testTimelineThumbnailPreservesFrameShapeAndFitsNarrowTracks() {
    let fit = LibraryVideoTimeline.Preview.size
    let landscape = CGSize(width: 256, height: 144)
    let portrait = CGSize(width: 81, height: 144)
    XCTAssertEqual(fit(landscape, 490), CGSize(width: 168, height: 94.5))
    XCTAssertEqual(fit(portrait, 490), CGSize(width: 74.25, height: 132))
    XCTAssertEqual(fit(.zero, 490), .zero)
    XCTAssertEqual(fit(landscape, .nan), .zero)
    for width: CGFloat in [40, 80, 105, 168, 490] {
      for frame in [portrait, landscape, CGSize(width: 144, height: 144),
        CGSize(width: 256, height: 108), CGSize(width: 192, height: 144), CGSize(width: 65, height: 144)] {
        let size = fit(frame, width)
        XCTAssertGreaterThan(size.height, 0)
        XCTAssertLessThanOrEqual(size.height, 132.001)
        XCTAssertLessThanOrEqual(size.width, min(168, width))
        XCTAssertEqual(size.width / size.height, frame.width / frame.height, accuracy: 0.0001)
      }
    }
  }

  func testTimelinePreviewFindsTheFrameUsedForSavingAndRespectsRotationAndBounds() async throws {
    let folder = try LibraryVideo.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let video = folder.appendingPathComponent("fixture.mov")
    let rotation = CGAffineTransform(translationX: 96, y: 0).rotated(by: .pi / 2)
    try await TestVideo.write(to: video, transform: rotation)
    let asset = AVURLAsset(url: video, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let duration = try await LibraryVideo.loadDuration(of: asset)

    let beforeStart = try await LibraryVideo.timelinePreview(at: CMTime(value: -1, timescale: 1), in: asset)
    let hover = try await LibraryVideo.timelinePreview(at: CMTime(value: 1_510, timescale: 1_000), in: asset)
    let last = try await LibraryVideo.timelinePreview(at: duration, in: asset)

    XCTAssertEqual(beforeStart.time, .zero)
    XCTAssertEqual(hover.time, CMTime(value: 45, timescale: 30))
    XCTAssertEqual(last.time, CMTime(value: 89, timescale: 30))
    let capturedLast = try await LibraryVideo.captureFrame(at: duration, in: asset)
    XCTAssertEqual(capturedLast.time, last.time)
    XCTAssertEqual(capturedLast.timestamp, "0:02.96")
    XCTAssertEqual(capturedLast.fileName(for: "片段.mov"), "片段 - 帧 0-02.96.png")
    let longName = capturedLast.fileName(for: String(repeating: "设计/岛:🤍", count: 50) + ".mp4")
    XCTAssertLessThanOrEqual(longName.utf8.count, 255)
    XCTAssertTrue(longName.hasSuffix(" - 帧 0-02.96.png"))
    XCTAssertFalse(longName.contains("/"))
    XCTAssertFalse(longName.contains(":"))
    let offFrame = try await LibraryVideo.captureFrame(at: CMTime(value: 1510, timescale: 1000), in: asset)
    XCTAssertEqual(offFrame.time, hover.time)
    XCTAssertLessThan(hover.image.width, hover.image.height)
    XCTAssertLessThanOrEqual(hover.image.height, 144)

    let saved = try await LibraryVideo.framePNG(at: hover.time, in: asset)
    let source = try XCTUnwrap(CGImageSourceCreateWithData(saved as CFData, nil))
    let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    XCTAssertEqual(frame.width, 96)
    XCTAssertEqual(frame.height, 160)
    let sampler = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
      bytesPerRow: 1, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
    func brightness(_ image: CGImage) throws -> Int {
      let pixel = try XCTUnwrap(image.cropping(to: CGRect(x: image.width / 2, y: image.height / 2, width: 1, height: 1)))
      sampler.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
      return Int(try XCTUnwrap(sampler.data).load(as: UInt8.self))
    }
    XCTAssertEqual(try brightness(hover.image), try brightness(frame), accuracy: 2)
    XCTAssertLessThan(try brightness(beforeStart.image) + 30, try brightness(hover.image))
  }

  func testFrameSteppingUsesAdjacentSamplesAndClampsAtBothEnds() async throws {
    let folder = try LibraryVideo.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let video = folder.appendingPathComponent("fixture.mov")
    try await TestVideo.write(to: video)
    let asset = AVURLAsset(url: video, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let duration = try await LibraryVideo.loadDuration(of: asset)

    let beforeStart = try await LibraryVideo.frameStepTarget(from: .zero, count: -1, in: asset)
    let firstStep = try await LibraryVideo.frameStepTarget(from: .zero, count: 1, in: asset)
    let offFrameTime = CMTime(value: 51, timescale: 1_000)
    let next = try await LibraryVideo.frameStepTarget(from: offFrameTime, count: 1, in: asset)
    let previous = try await LibraryVideo.frameStepTarget(from: offFrameTime, count: -1, in: asset)
    let several = try await LibraryVideo.frameStepTarget(from: offFrameTime, count: 3, in: asset)
    let afterEnd = try await LibraryVideo.frameStepTarget(from: duration, count: 1, in: asset)
    let nearEnd = try await LibraryVideo.frameStepTarget(from: CMTime(value: 88, timescale: 30), count: 4, in: asset)
    let beforeLast = try await LibraryVideo.frameStepTarget(from: duration, count: -1, in: asset)

    XCTAssertEqual(beforeStart, .boundary)
    XCTAssertEqual(firstStep, .time(CMTime(value: 1, timescale: 30)))
    XCTAssertEqual(next, .time(CMTime(value: 2, timescale: 30)))
    XCTAssertEqual(previous, .time(.zero))
    XCTAssertEqual(several, .time(CMTime(value: 4, timescale: 30)))
    XCTAssertEqual(afterEnd, .boundary)
    XCTAssertEqual(nearEnd, .time(CMTime(value: 89, timescale: 30)))
    XCTAssertEqual(beforeLast, .time(CMTime(value: 88, timescale: 30)))
    let loaded = try await LibraryVideo.frameEdges(in: asset)
    let edges = try XCTUnwrap(loaded)
    XCTAssertEqual(edges.secondFrame, CMTime(value: 1, timescale: 30))
    XCTAssertEqual(edges.lastFrame, CMTime(value: 89, timescale: 30))
    XCTAssertTrue(edges.boundary(at: .zero, direction: -1))
    XCTAssertFalse(edges.boundary(at: .zero, direction: 1))
    XCTAssertFalse(edges.boundary(at: edges.lastFrame, direction: -1))
    XCTAssertTrue(edges.boundary(at: edges.lastFrame, direction: 1))
    XCTAssertTrue(edges.boundary(at: duration, direction: 1))
  }

  func testFrameSteppingMapsAnEditedTrackBackToPlaybackTime() async throws {
    let folder = try LibraryVideo.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let video = folder.appendingPathComponent("fixture.mov")
    let trimmed = folder.appendingPathComponent("trimmed.mov")
    try await TestVideo.write(to: video)
    let original = AVURLAsset(url: video, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let exporter = try XCTUnwrap(AVAssetExportSession(asset: original, presetName: AVAssetExportPresetPassthrough))
    exporter.timeRange = CMTimeRange(start: CMTime(value: 81, timescale: 100), duration: CMTime(value: 1, timescale: 1))
    try await LibraryVideo.write(exporter, as: .mov, to: trimmed)
    let asset = AVURLAsset(url: trimmed, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let target = try await LibraryVideo.frameStepTarget(from: .zero, count: 1, in: asset)
    let firstFullFrame = CMTime(value: 7, timescale: 300)
    XCTAssertEqual(target, .time(firstFullFrame))
    let previous = try await LibraryVideo.frameStepTarget(from: firstFullFrame, count: -1, in: asset)
    XCTAssertEqual(previous, .time(.zero))
    let trimmedStartPreview = try await LibraryVideo.timelinePreview(at: CMTime(value: 1, timescale: 100), in: asset)
    let trimmedFramePreview = try await LibraryVideo.timelinePreview(at: CMTime(value: 3, timescale: 100), in: asset)
    XCTAssertEqual(trimmedStartPreview.time, .zero)
    XCTAssertEqual(trimmedFramePreview.time, firstFullFrame)
    let loaded = try await LibraryVideo.frameEdges(in: asset)
    let edges = try XCTUnwrap(loaded)
    XCTAssertEqual(edges.secondFrame, firstFullFrame)
    XCTAssertTrue(edges.boundary(at: CMTime(value: 1, timescale: 100), direction: -1))
    XCTAssertFalse(edges.boundary(at: firstFullFrame, direction: -1))
    let pastLast = try await LibraryVideo.frameStepTarget(from: edges.lastFrame, count: 1, in: asset)
    XCTAssertEqual(pastLast, .boundary)
  }

  func testFrameEdgesDoNotOfferExtraStepsOnAStillOrAssumeAFixedFrameRate() {
    let still = LibraryVideo.FrameEdges(secondFrame: nil, lastFrame: .zero)
    XCTAssertTrue(still.boundary(at: .zero, direction: 1))
    XCTAssertTrue(still.boundary(at: .zero, direction: -1))
    let edges = LibraryVideo.FrameEdges(secondFrame: CMTime(value: 1, timescale: 15),
      lastFrame: CMTime(value: 93, timescale: 100))
    XCTAssertTrue(edges.boundary(at: CMTime(value: 1, timescale: 30), direction: -1))
    XCTAssertFalse(edges.boundary(at: CMTime(value: 1, timescale: 15), direction: -1))
    XCTAssertFalse(edges.boundary(at: CMTime(value: 92, timescale: 100), direction: 1))
    XCTAssertTrue(edges.boundary(at: CMTime(value: 94, timescale: 100), direction: 1))
    XCTAssertFalse(edges.boundary(at: .invalid, direction: 1))
  }

  func testVideoFrameResaveRetainsTimeAndManualTitlesAcrossReopening() async throws {
    let root = try LibraryVideo.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let original = root.appendingPathComponent("海边.mov")
    try await TestVideo.write(to: original)
    let library = root.appendingPathComponent("library")
    let model = WorkbenchModel(root: library)
    let page = URL(string: "https://example.com/film")
    let video = try XCTUnwrap(model.saveImportedFile(original, sourceURL: page)?.item)
    let stored = try XCTUnwrap(model.url(for: video))
    let version = try XCTUnwrap(ThumbnailFileVersion.read(stored, for: .videos))
    let frame = try await LibraryVideo.captureFrame(at: CMTime(value: 32, timescale: 30), in: AVURLAsset(url: stored))
    model.shelfQuery = "海边"
    let first = try await model.saveVideoFrame(frame, from: video, version: version)
    XCTAssertFalse(first.wasDuplicate)
    XCTAssertEqual(first.item.sourceURL, page)
    XCTAssertEqual(first.item.autoDescribeImage, true)
    XCTAssertEqual(first.item.imageNamePending, false)
    XCTAssertEqual(first.item.title, frame.fileName(for: video.title))
    XCTAssertEqual(first.item.videoFrame?.videoID, video.id)
    XCTAssertEqual(first.item.videoFrame?.seconds, frame.time.seconds)
    XCTAssertEqual(model.shelfQuery, "海边")
    try model.applyImageContentTitles([first.item.id: "手动保留的名称"], replacingExisting: true)
    try model.applyVideoContentTitle("海边的光线", to: video)
    let reopened = WorkbenchModel(root: library)
    let renamed = try XCTUnwrap(reopened.store?.item(withID: video.id))
    let origin = try XCTUnwrap(first.item.videoFrame)
    XCTAssertEqual(CMTime(value: origin.value, timescale: origin.timescale), frame.time)
    XCTAssertFalse(origin.usesMilliseconds)
    XCTAssertEqual(reopened.sourceVideo(for: origin), renamed)
    let same = try await reopened.saveVideoFrame(frame, from: renamed, version: version)
    XCTAssertTrue(same.wasDuplicate)
    XCTAssertEqual(same.item.id, first.item.id)
    XCTAssertEqual(same.item.title, "手动保留的名称.png")
    XCTAssertEqual(reopened.items.count, 2)
    let file = try XCTUnwrap(reopened.url(for: same.item))
    XCTAssertEqual(try Data(contentsOf: file), frame.png)
  }

  func testFrameLinkSurvivesBackupAndRestoreAndNeverOpensAReplacementVideo() async throws {
    let root = try LibraryVideo.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let original = root.appendingPathComponent("慢动作.mov")
    try await TestVideo.write(to: original, frameRate: 240)
    let library = root.appendingPathComponent("local")
    let model = WorkbenchModel(root: library)
    let movie = try XCTUnwrap(model.saveImportedFile(original)?.item)
    let file = try XCTUnwrap(model.url(for: movie))
    let version = try XCTUnwrap(ThumbnailFileVersion.read(file, for: .videos))
    let frame = try await LibraryVideo.captureFrame(at: CMTime(value: 13, timescale: 240), in: AVURLAsset(url: file))
    let stored = try await model.saveVideoFrame(frame, from: movie, version: version)
    let origin = try XCTUnwrap(stored.item.videoFrame)
    XCTAssertTrue(origin.usesMilliseconds)
    XCTAssertEqual(CMTime(value: origin.value, timescale: origin.timescale), frame.time)
    let archive = root.appendingPathComponent("参考.designerpack")
    _ = try LibraryPackage.create(from: library, at: archive)
    let restored = root.appendingPathComponent("restored")
    _ = try LibraryPackage.restore(from: archive, at: restored)
    let reopened = WorkbenchModel(root: restored)
    let recovered = try XCTUnwrap(reopened.store?.item(withID: stored.item.id)?.videoFrame)
    XCTAssertEqual(recovered, origin)
    XCTAssertEqual(reopened.sourceVideo(for: recovered), movie)
    reopened.remove(movie)
    XCTAssertNil(reopened.sourceVideo(for: recovered))
    let deletedID = try XCTUnwrap(reopened.deletedItems.first?.id)
    XCTAssertTrue(reopened.restoreDeleted(deletedID))
    XCTAssertEqual(reopened.sourceVideo(for: recovered), movie)
    let shelf = try XCTUnwrap(reopened.store)
    _ = try shelf.replaceOwnedCopy(movie, with: original, title: movie.title)
    XCTAssertNil(reopened.sourceVideo(for: recovered))
    let saved = try XCTUnwrap(reopened.url(for: stored.item))
    XCTAssertEqual(try Data(contentsOf: saved), frame.png)
  }

  func testVideoFramesKeepDifferentMomentsAndSourcesEvenWhenPixelsAreIdentical() async throws {
    let root = try LibraryVideo.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let original = root.appendingPathComponent("静止片段.mov")
    try await TestVideo.write(to: original)
    let model = WorkbenchModel(root: root.appendingPathComponent("library"))
    let a = try XCTUnwrap(model.saveImportedFile(original)?.item)
    let b = try XCTUnwrap(model.saveImportedFile(original)?.item)
    let file = try XCTUnwrap(model.url(for: a))
    let version = try XCTUnwrap(ThumbnailFileVersion.read(file, for: .videos))
    let versionB = try XCTUnwrap(ThumbnailFileVersion.read(XCTUnwrap(model.url(for: b)), for: .videos))
    let still = try await LibraryVideo.captureFrame(at: .zero, in: AVURLAsset(url: file))
    let later = LibraryVideo.CapturedFrame(png: still.png, time: CMTime(value: 1, timescale: 2),
      precision: .centiseconds)
    let task = Task { try await model.saveVideoFrame(still, from: a, version: version) }
    let other = try await model.saveVideoFrame(still, from: a, version: version)
    let first = try await task.value
    XCTAssertNotEqual(first.wasDuplicate, other.wasDuplicate)
    XCTAssertEqual(first.item.id, other.item.id)
    let second = try await model.saveVideoFrame(later, from: a, version: version)
    let third = try await model.saveVideoFrame(still, from: b, version: versionB)
    XCTAssertFalse(second.wasDuplicate)
    XCTAssertFalse(third.wasDuplicate)
    XCTAssertEqual(Set([first.item.id, second.item.id, third.item.id]).count, 3)
    XCTAssertEqual(model.items.count, 5)
    let previous = try XCTUnwrap(model.url(for: first.item))
    let modified = try await LibraryVideo.captureFrame(at: CMTime(value: 2, timescale: 1), in: AVURLAsset(url: file))
    XCTAssertNotEqual(still.png, modified.png)
    try modified.png.write(to: previous, options: .atomic)
    let resaved = try await model.saveVideoFrame(still, from: a, version: version)
    XCTAssertFalse(resaved.wasDuplicate)
    XCTAssertEqual(try Data(contentsOf: previous), modified.png)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(model.url(for: resaved.item))), still.png)
  }

  func testVideoFrameRejectsChangedSourceAndCancelledSaveWithoutLeavingRecords() async throws {
    let root = try LibraryVideo.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let original = root.appendingPathComponent("原视频.mov")
    try await TestVideo.write(to: original)
    let model = WorkbenchModel(root: root.appendingPathComponent("library"))
    let item = try XCTUnwrap(model.saveImportedFile(original)?.item)
    let file = try XCTUnwrap(model.url(for: item))
    let version = try XCTUnwrap(ThumbnailFileVersion.read(file, for: .videos))
    let still = try await LibraryVideo.captureFrame(at: .zero, in: AVURLAsset(url: file))
    let task = Task { try await model.saveVideoFrame(still, from: item, version: version) }
    task.cancel()
    do { _ = try await task.value; XCTFail("Cancelled frame was saved") } catch is CancellationError {}
    try Data(contentsOf: file).write(to: file, options: .atomic)
    do {
      _ = try await model.saveVideoFrame(still, from: item, version: version)
      XCTFail("Saved a frame from the superseded file")
    } catch {}
    XCTAssertEqual(model.items, [item])
    XCTAssertEqual(model.store?.items, [item])
  }

  func testImportedVideoAndExportedClipAreSeparatePlayableAssets() async throws {
    let root = try LibraryVideo.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let original = root.appendingPathComponent("fixture.mov")
    try await TestVideo.write(to: original)
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    let importResult = try XCTUnwrap(model.saveImportedFile(original))
    let imported = try XCTUnwrap(model.url(for: importResult.item))
    let asset = AVURLAsset(url: imported, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let duration = try await LibraryVideo.loadDuration(of: asset)
    XCTAssertEqual(duration.seconds, 3, accuracy: 0.05)
    XCTAssertNil(importResult.item.autoDescribeImage)
    XCTAssertEqual(importResult.item.autoDescribeVideo, true)
    XCTAssertEqual(importResult.item.title, "fixture.mov")
    XCTAssertEqual(WorkbenchModel(root: model.root).items.first?.autoDescribeVideo, true)
    XCTAssertFalse(model.canPin(importResult.item))

    let selection = try LibraryVideo.trimRange(start: 0.5, end: 1.5, duration: duration)
    let output = root.appendingPathComponent("clip.mp4")
    try await LibraryVideo.export(asset, range: selection, to: output)
    let clip = try XCTUnwrap(model.saveImportedFile(output, editedCopy: true))
    XCTAssertNil(clip.item.autoDescribeVideo)
    let clipURL = try XCTUnwrap(model.url(for: clip.item))
    let clippedDuration = try await LibraryVideo.loadDuration(of: AVURLAsset(url: clipURL))
    XCTAssertEqual(clippedDuration.seconds, 1, accuracy: 0.05)
    XCTAssertEqual(model.filteredItems(in: .videos).map(\.id), [clip.item.id, importResult.item.id])
    XCTAssertEqual(try Data(contentsOf: imported), try Data(contentsOf: original))
  }

  func testFullDurationVideoConversionProducesMP4() async throws {
    let root = try LibraryVideo.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let movie = root.appendingPathComponent("fixture.mov")
    try await TestVideo.write(to: movie)
    let plan = try await MediaFormatConverter.prepare(file: movie, kind: .videos)
    XCTAssertTrue(plan.formats.contains(.video(.mp4)))
    XCTAssertFalse(plan.formats.contains(.video(.mov)))
    let output = root.appendingPathComponent("converted.mp4")
    try await MediaFormatConverter.convert(file: movie, version: plan.version, to: .video(.mp4), output: output)
    let duration = try await LibraryVideo.loadDuration(of: AVURLAsset(url: output))
    XCTAssertEqual(duration.seconds, 3, accuracy: 0.05)
    XCTAssertTrue(FileManager.default.fileExists(atPath: movie.path))
  }

  func testChromeSeparateTracksImportAsOneVideoWithAudio() async throws {
    let workspace = try LibraryVideo.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: workspace) }
    let model = WorkbenchModel(root: workspace.appendingPathComponent("state"))
    let video = workspace.appendingPathComponent("video.mov")
    let audio = workspace.appendingPathComponent("audio.m4a")
    let rotation = CGAffineTransform(translationX: 96, y: 0).rotated(by: .pi / 2)
    try await TestVideo.write(to: video, transform: rotation)
    try writeAudio(to: audio)
    let videoData = try Data(contentsOf: video)
    let audioData = try Data(contentsOf: audio)
    let job = try ChromeCaptureInbox(root: model.root).makeJob()
    try (videoData + audioData).write(to: job.payload)
    let page = try XCTUnwrap(URL(string: "https://example.invalid/clip"))
    try job.publish(.init(kind: .video, title: "双轨视频", source: nil, referer: page, mime: "video/mp4",
      byteCount: videoData.count + audioData.count, audioByteCount: audioData.count))
    let importer = ChromeCaptureImport(model: model)
    importer.start()
    defer { importer.stop() }
    var reply: ChromeCaptureReply?
    for _ in 0..<200 {
      reply = try job.reply()
      if reply != nil { break }
      try await Task.sleep(for: .milliseconds(30))
    }
    let received = try XCTUnwrap(reply)
    XCTAssertTrue(received.ok, received.error ?? "")
    XCTAssertEqual(model.items.count, 1)
    let saved = try XCTUnwrap(model.items.first)
    XCTAssertEqual(saved.autoDescribeVideo, true)
    XCTAssertEqual(saved.sourceURL, page)
    XCTAssertEqual(saved.title, "双轨视频.mp4")
    let asset = AVURLAsset(url: try XCTUnwrap(model.url(for: saved)))
    let videoTracks = try await asset.loadTracks(withMediaType: .video)
    let audioTracks = try await asset.loadTracks(withMediaType: .audio)
    XCTAssertEqual(videoTracks.count, 1)
    XCTAssertEqual(audioTracks.count, 1)
    let duration = try await LibraryVideo.loadDuration(of: asset)
    XCTAssertEqual(duration.seconds, 3, accuracy: 0.1)
    let track = try XCTUnwrap(videoTracks.first)
    let savedTransform = try await track.load(.preferredTransform)
    XCTAssertEqual(savedTransform.b, 1, accuracy: 0.001)
    XCTAssertFalse(FileManager.default.fileExists(atPath: job.payload.path))
  }

  func testVideoPromptFramesPreserveChronologicalOrderAndTrackRotation() async throws {
    let folder = try LibraryVideo.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let video = folder.appendingPathComponent("fixture.mov")
    let rotation = CGAffineTransform(translationX: 96, y: 0).rotated(by: .pi / 2)
    try await TestVideo.write(to: video, transform: rotation)
    let id = UUID()
    let input = try await PromptImageSnapshot.makeVideo(id: id, source: video, directory: folder)

    XCTAssertEqual(input.id, id.uuidString)
    XCTAssertEqual(input.width, 96)
    XCTAssertEqual(input.height, 160)
    let paths = [input.path] + (input.additionalVideoFramePaths ?? [])
    XCTAssertEqual(paths.count, 4)
    XCTAssertEqual(Set(paths).count, paths.count)
    let sampler = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
      bytesPerRow: 1, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
    let brightness = try paths.map { path in
      let frame = try XCTUnwrap(ThumbnailLoader.load(URL(fileURLWithPath: path), maxPixelSize: 1280))
      XCTAssertEqual(frame.width, input.width)
      XCTAssertEqual(frame.height, input.height)
      let pixel = try XCTUnwrap(frame.cropping(to: CGRect(x: 48, y: 80, width: 1, height: 1)))
      sampler.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
      return Int(try XCTUnwrap(sampler.data).load(as: UInt8.self))
    }
    XCTAssertLessThan(try XCTUnwrap(brightness.first) + 30, try XCTUnwrap(brightness.last))
  }

  private func writeAudio(to file: URL) throws {
    let settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatMPEG4AAC,
      AVSampleRateKey: 48_000,
      AVNumberOfChannelsKey: 1,
    ]
    let output = try AVAudioFile(forWriting: file, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: 144_000))
    let samples = try XCTUnwrap(buffer.floatChannelData?[0])
    buffer.frameLength = 144_000
    for index in 0..<Int(buffer.frameLength) {
      samples[index] = 0.4 * sin(Float(index) * 2 * .pi * 440 / 48_000)
    }
    try output.write(from: buffer)
  }

}
