import AVFoundation
import XCTest
@testable import WorkbenchKit

@MainActor final class LibraryMediaMetadataTests: XCTestCase {
  func testRotatedDimensionsDurationAndNominalRateComeFromTheMovie() async throws {
    let folder = try LibraryVideo.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let video = folder.appendingPathComponent("portrait.mov")
    try await TestVideo.write(to: video, transform: .init(translationX: 96, y: 0).rotated(by: .pi / 2),
      frameRate: 60)
    let request = ThumbnailRequest(file: video, kind: .videos)
    let facts = await LibraryMediaMetadata.load(request, kind: .videos)
    XCTAssertEqual(facts?.sizeLabel, "96 × 160 px")
    XCTAssertEqual(facts?.rateLabel, "60 fps")
    XCTAssertEqual(try XCTUnwrap(facts?.duration), 1.5, accuracy: 0.05)
    XCTAssertTrue(request.sameFile(as: .init(file: video, revision: 2, kind: .videos)))
    try Data("replaced".utf8).write(to: video, options: .atomic)
    let stale = await LibraryMediaMetadata.load(request, kind: .videos)
    XCTAssertNil(stale)
    XCTAssertFalse(request.sameFile(as: .init(file: video, revision: 2, kind: .videos)))
  }

  func testNoInventedFrameRateAndInvalidDimensionsAreIgnored() {
    let size = CGSize(width: 1920, height: 1080)
    for rate in [nil, Double.nan, 0, -1, .infinity] {
      let info = LibraryMediaMetadata.video(size: size, transform: .identity, duration: 5, rate: rate)
      XCTAssertEqual(info?.sizeLabel, "1920 × 1080 px")
      XCTAssertNil(info?.rateLabel)
    }
    for bad in [CGSize.zero, .init(width: -1, height: 12), .init(width: CGFloat.infinity, height: 24)] {
      XCTAssertNil(LibraryMediaMetadata.video(size: bad, transform: .identity, duration: 5, rate: 30))
    }
    XCTAssertNil(LibraryMediaMetadata.video(size: size, transform: .identity, duration: .nan, rate: 30))
    XCTAssertEqual(LibraryMediaMetadata.fileSize(0), "0 B")
    XCTAssertEqual(LibraryMediaMetadata.fileSize(672), "672 B")
    XCTAssertNotEqual(LibraryMediaMetadata.fileSize(100_000), LibraryMediaMetadata.fileSize(4_000_000))
  }

  func testPhotoHasNoVideoRowsAndMissingFilesDoNotKeepCachedMetadata() async throws {
    let folder = try LibraryVideo.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("portrait.png")
    try TestRaster.writePNG(to: file, width: 20, height: 40)
    let request = ThumbnailRequest(file: file)
    let facts = await LibraryMediaMetadata.load(request, kind: .images)
    XCTAssertEqual(facts?.sizeLabel, "20 × 40 px")
    XCTAssertNil(facts?.duration)
    XCTAssertNil(facts?.nominalFrameRate)
    try FileManager.default.removeItem(at: file)
    let missing = await LibraryMediaMetadata.load(request, kind: .images)
    XCTAssertNil(missing)
  }
}
