import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import WorkbenchKit

@MainActor final class VideoCollectionTests: XCTestCase {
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
