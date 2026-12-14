import AVFoundation
import XCTest

@MainActor enum TestVideo {
  static func write(to file: URL, transform: CGAffineTransform = .identity) async throws {
    let writer = try AVAssetWriter(url: file, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 96,
    ])
    input.transform = transform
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
