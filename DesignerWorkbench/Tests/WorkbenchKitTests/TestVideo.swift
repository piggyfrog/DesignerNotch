import AVFoundation
import XCTest

@MainActor enum TestVideo {
  /// A valid, sparse QuickTime free-space atom exercises large local files without a long encode.
  static func appendFreeSpace(to file: URL, atomSize: UInt32 = 100_000_008) throws {
    let handle = try FileHandle(forWritingTo: file)
    defer { try? handle.close() }
    let offset = try handle.seekToEnd()
    var length = atomSize.bigEndian
    try handle.write(contentsOf: withUnsafeBytes(of: &length) { Data($0) })
    try handle.write(contentsOf: Data("free".utf8))
    try handle.truncate(atOffset: offset + UInt64(atomSize))
  }

  static func write(to file: URL, transform: CGAffineTransform = .identity, frameRate: Int32 = 30) async throws {
    let writer = try AVAssetWriter(url: file, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 96,
    ])
    input.transform = transform
    if frameRate > 100 { input.mediaTimeScale = frameRate * 10 }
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
      let time = CMTime(value: Int64(index), timescale: frameRate)
      guard adaptor.append(pixelBuffer, withPresentationTime: time) else {
        throw writer.error ?? CocoaError(.fileWriteUnknown)
      }
    }
    writer.endSession(atSourceTime: CMTime(value: 90, timescale: frameRate))
    input.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
  }
}
