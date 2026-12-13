import AVFoundation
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

  func testImportedVideoAndExportedClipAreSeparatePlayableAssets() async throws {
    let root = try LibraryVideo.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let original = root.appendingPathComponent("fixture.mov")
    try await writeVideo(to: original)
    let model = WorkbenchModel(root: root.appendingPathComponent("state"))
    let importResult = try XCTUnwrap(model.saveImportedFile(original))
    let imported = try XCTUnwrap(model.url(for: importResult.item))
    let asset = AVURLAsset(url: imported, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let duration = try await LibraryVideo.loadDuration(of: asset)
    XCTAssertEqual(duration.seconds, 3, accuracy: 0.05)
    XCTAssertNil(importResult.item.autoDescribeImage)
    XCTAssertFalse(model.canPin(importResult.item))

    let selection = try LibraryVideo.trimRange(start: 0.5, end: 1.5, duration: duration)
    let output = root.appendingPathComponent("clip.mp4")
    try await LibraryVideo.export(asset, range: selection, to: output)
    let clip = try XCTUnwrap(model.saveImportedFile(output))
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
    try await writeVideo(to: movie)
    let plan = try await MediaFormatConverter.prepare(file: movie, kind: .videos)
    XCTAssertTrue(plan.formats.contains(.video(.mp4)))
    XCTAssertFalse(plan.formats.contains(.video(.mov)))
    let output = root.appendingPathComponent("converted.mp4")
    try await MediaFormatConverter.convert(file: movie, version: plan.version, to: .video(.mp4), output: output)
    let duration = try await LibraryVideo.loadDuration(of: AVURLAsset(url: output))
    XCTAssertEqual(duration.seconds, 3, accuracy: 0.05)
    XCTAssertTrue(FileManager.default.fileExists(atPath: movie.path))
  }

  private func writeVideo(to file: URL) async throws {
    let writer = try AVAssetWriter(url: file, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 96,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      kCVPixelBufferWidthKey as String: 160, kCVPixelBufferHeightKey as String: 96,
    ])
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    writer.startSession(atSourceTime: .zero)
    let pool = try XCTUnwrap(adaptor.pixelBufferPool)
    for index in 0..<90 {
      for _ in 0..<100 where !input.isReadyForMoreMediaData {
        try await Task.sleep(for: .milliseconds(5))
      }
      guard input.isReadyForMoreMediaData else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
      var buffer: CVPixelBuffer?
      CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
      let pixelBuffer = try XCTUnwrap(buffer)
      CVPixelBufferLockBaseAddress(pixelBuffer, [])
      if let pixels = CVPixelBufferGetBaseAddress(pixelBuffer) {
        memset(pixels, index < 45 ? 70 : 155, CVPixelBufferGetDataSize(pixelBuffer))
      }
      CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
      let time = CMTime(value: Int64(index), timescale: 30)
      guard adaptor.append(pixelBuffer, withPresentationTime: time) else {
        throw writer.error ?? CocoaError(.fileWriteUnknown)
      }
    }
    writer.endSession(atSourceTime: CMTime(value: 3, timescale: 1))
    input.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
  }
}
