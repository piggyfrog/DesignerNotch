import Foundation
import ImageIO
import IslandCore
import XCTest

@testable import WorkbenchKit

private final class DecodeCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var total = 0
  private var active = 0
  private var peak = 0
  func begin() {
    lock.withLock {
      total += 1
      active += 1
      peak = max(peak, active)
    }
  }
  func end() { lock.withLock { active -= 1 } }
  var calls: Int { lock.withLock { total } }
  var maximum: Int { lock.withLock { peak } }
}
private final class DecodeGate: @unchecked Sendable {
  private let condition = NSCondition()
  private var open = false
  func wait() {
    condition.lock()
    defer { condition.unlock() }
    let deadline = Date().addingTimeInterval(2)
    while !open { if !condition.wait(until: deadline) { break } }
  }
  func release() {
    condition.lock()
    open = true
    condition.broadcast()
    condition.unlock()
  }
}
final class ThumbnailPipelineTests: XCTestCase {
  func testMissingMediaWarningFitsAboveTitleOrMovesIntoItsCaption() {
    for inset: CGFloat in [40, 42] {
      for height: CGFloat in [40, 46, 62, 69] {
        XCTAssertEqual(GalleryWarningPlacement(height: height, captionInset: inset), .caption)
      }
      for height: CGFloat in [72, 85, 97, 110, 140, 400] {
        let placement = GalleryWarningPlacement(height: height, captionInset: inset)
        guard case .symbol(let center) = placement else { return XCTFail("Missing media symbol") }
        XCTAssertGreaterThanOrEqual(center, 15)
        XCTAssertLessThanOrEqual(center + 15, height - inset)
        XCTAssertLessThanOrEqual(center, height / 2)
      }
    }
    XCTAssertEqual(GalleryWarningPlacement(height: 42, captionInset: 0), .symbol(center: 21))
    XCTAssertEqual(GalleryWarningPlacement(height: 160, captionInset: 42), .symbol(center: 80))
  }

  private func fixture(_ root: URL, name: String = "TEST.png") throws -> URL {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent(name)
    try TestRaster.writePNG(to: file)
    return file
  }

  func testMovieLimitAppliesOnlyToExplicitMoviesAndChangesInvalidateVersions() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = try fixture(root, name: "local.mov")
    let handle = try FileHandle(forWritingTo: file)
    defer { try? handle.close() }
    let imageLimit = UInt64(ShelfLimits().maxFileBytes)
    let movieLimit = UInt64(ShelfLimits.library.maxFileBytes)
    XCTAssertEqual(LibraryMediaIssue.check(nil, kind: .images), .unreadable)
    XCTAssertEqual(LibraryMediaIssue.check(nil, kind: .videos), .unreadable)
    XCTAssertEqual(LibraryMediaIssue.check(nil, kind: .files), .unreadable)
    XCTAssertNil(LibraryMediaIssue.check(nil, kind: .notes))
    try handle.truncate(atOffset: 0)
    XCTAssertEqual(LibraryMediaIssue.check(file, kind: .videos), .unreadable)
    XCTAssertNil(LibraryMediaIssue.check(file, kind: .files))
    try handle.truncate(atOffset: imageLimit)
    let imageVersion = try XCTUnwrap(ThumbnailFileVersion.read(file))
    XCTAssertTrue(imageVersion.matches(file))

    try handle.truncate(atOffset: imageLimit + 1)
    XCTAssertFalse(imageVersion.matches(file))
    XCTAssertNil(ThumbnailFileVersion.read(file))
    XCTAssertNil(ThumbnailFileVersion.read(file, for: .files))
    XCTAssertNotNil(ThumbnailFileVersion.read(file, for: .videos))
    let link = root.appendingPathComponent("link.mov")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    XCTAssertNil(ThumbnailFileVersion.read(link, for: .videos))
    XCTAssertEqual(LibraryMediaIssue.check(link, kind: .videos), .unreadable)

    try handle.truncate(atOffset: movieLimit)
    let movieVersion = try XCTUnwrap(ThumbnailFileVersion.read(file, for: .videos))
    XCTAssertTrue(movieVersion.matches(file))
    XCTAssertNil(LibraryMediaIssue.check(file, kind: .videos))
    try handle.truncate(atOffset: movieLimit + 1)
    XCTAssertFalse(movieVersion.matches(file))
    XCTAssertNil(ThumbnailFileVersion.read(file, for: .videos))
    XCTAssertEqual(LibraryMediaIssue.check(file, kind: .videos), .tooLarge(.videos))
    XCTAssertNil(LibraryMediaIssue.check(file, kind: .files))
  }

  func testSameVersionCoalescesAndReopeningUsesCache() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = try fixture(root)
    let image = try XCTUnwrap(ThumbnailLoader.load(file))
    let counter = DecodeCounter()
    let pipeline = ThumbnailPipeline { _, _ in
      counter.begin()
      defer { counter.end() }
      Thread.sleep(forTimeInterval: 0.03)
      return image
    }
    let values = await withTaskGroup(of: Bool.self) { group in
      for _ in 0..<20 { group.addTask { await pipeline.load(file) != nil } }
      var values: [Bool] = []
      for await value in group { values.append(value) }
      return values
    }
    XCTAssertTrue(values.allSatisfy { $0 })
    XCTAssertEqual(counter.calls, 1)
    let reopened = await pipeline.load(file)
    XCTAssertNotNil(reopened)
    XCTAssertEqual(counter.calls, 1)
  }
  func testConcurrentDecodesAreBounded() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let files = try (0..<10).map { try fixture(root, name: "TEST-\($0).png") }
    let image = try XCTUnwrap(ThumbnailLoader.load(files[0]))
    let counter = DecodeCounter()
    let pipeline = ThumbnailPipeline { _, _ in
      counter.begin()
      defer { counter.end() }
      Thread.sleep(forTimeInterval: 0.02)
      return image
    }
    await withTaskGroup(of: Void.self) { group in
      for file in files { group.addTask { _ = await pipeline.load(file) } }
    }
    XCTAssertEqual(counter.calls, 10)
    XCTAssertLessThanOrEqual(counter.maximum, 2)
  }
  func testOnlyTheSameVersionCanReuseALargerGalleryThumbnail() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = try fixture(root)
    func request(_ pixels: Int, revision: UInt64 = 0) -> GalleryThumbnail.Request {
      .init(source: ThumbnailRequest(file: file, revision: revision), pixels: pixels)
    }
    let loaded = request(512)
    XCTAssertTrue(loaded.canSatisfy(request(240)))
    XCTAssertTrue(loaded.canSatisfy(request(512)))
    XCTAssertFalse(loaded.canSatisfy(request(720)))
    XCTAssertFalse(loaded.canSatisfy(request(96, revision: 1)))
    XCTAssertTrue(loaded.canDisplay(whileLoading: request(720, revision: 1)))

    let replacement = try fixture(root, name: "replacement.png")
    try TestRaster.writePNG(to: replacement, variant: 75, width: 6, height: 12)
    try Data(contentsOf: replacement).write(to: file, options: .atomic)
    XCTAssertNotEqual(loaded.source, request(512).source)
    XCTAssertFalse(loaded.canSatisfy(request(96)))
    XCTAssertFalse(loaded.canDisplay(whileLoading: request(96, revision: 1)))
    try FileManager.default.removeItem(at: file)
    XCTAssertFalse(loaded.canSatisfy(request(240)))
    XCTAssertFalse(request(512).canSatisfy(request(96)))
    XCTAssertFalse(loaded.canDisplay(whileLoading: request(96)))
    XCTAssertFalse(request(512).canDisplay(whileLoading: request(96)))
  }

  func testFileChangesInvalidateCacheAndLinksAreRejected() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = try fixture(root)
    let image = try XCTUnwrap(ThumbnailLoader.load(file))
    let counter = DecodeCounter()
    let pipeline = ThumbnailPipeline { _, _ in
      counter.begin()
      counter.end()
      return image
    }
    _ = await pipeline.load(file)
    var changed = try Data(contentsOf: file)
    changed.append(0)
    try changed.write(to: file)
    _ = await pipeline.load(file)
    XCTAssertEqual(counter.calls, 2)
    let outside = try fixture(root, name: "TEST-outside.png")
    let bytes = try Data(contentsOf: outside)
    try FileManager.default.removeItem(at: file)
    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
    let linked = await pipeline.load(file)
    XCTAssertNil(linked)
    XCTAssertNil(ThumbnailLoader.load(file))
    XCTAssertEqual(counter.calls, 2)
    XCTAssertEqual(try Data(contentsOf: outside), bytes)
  }
  func testCacheEvictsWithinByteBudget() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let first = try fixture(root, name: "TEST-1.png")
    let second = try fixture(root, name: "TEST-2.png")
    let image = try XCTUnwrap(ThumbnailLoader.load(first))
    let cost = image.bytesPerRow * image.height
    let counter = DecodeCounter()
    let pipeline = ThumbnailPipeline(byteLimit: cost, countLimit: 1) { _, _ in
      counter.begin()
      counter.end()
      return image
    }
    _ = await pipeline.load(first)
    _ = await pipeline.load(second)
    _ = await pipeline.load(first)
    let used = await pipeline.cachedBytes
    XCTAssertLessThanOrEqual(used, cost)
    XCTAssertEqual(counter.calls, 3)
  }
  func testCancellingOneConsumerDoesNotCancelSharedImage() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = try fixture(root)
    let image = try XCTUnwrap(ThumbnailLoader.load(file))
    let counter = DecodeCounter()
    let gate = DecodeGate()
    defer { gate.release() }
    let pipeline = ThumbnailPipeline { _, _ in
      counter.begin()
      defer { counter.end() }
      gate.wait()
      return image
    }
    let first = Task { await pipeline.load(file) }
    let second = Task { await pipeline.load(file) }
    for _ in 0..<200 {
      if await pipeline.inFlightSubscribers == 2 { break }
      try await Task.sleep(for: .milliseconds(2))
    }
    first.cancel()
    for _ in 0..<200 {
      if await pipeline.inFlightSubscribers == 1 { break }
      try await Task.sleep(for: .milliseconds(2))
    }
    gate.release()
    let abandoned = await first.value
    let retained = await second.value
    XCTAssertNil(abandoned)
    XCTAssertNotNil(retained)
    XCTAssertEqual(counter.calls, 1)
  }
  func testVisibleAndNewlyVisibleImagesOvertakeQueuedPreloadsWithoutRestarting() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let files = try (0..<10).map { try fixture(root, name: "TEST-\($0).png") }
    let image = try XCTUnwrap(ThumbnailLoader.load(files[0]))
    let active = DecodeCounter(), visible = DecodeCounter(), preloaded = DecodeCounter()
    let start = DecodeGate(), finish = DecodeGate()
    defer { start.release(); finish.release() }
    let pipeline = ThumbnailPipeline { url, _ in
      switch url.lastPathComponent {
      case "TEST-0.png", "TEST-1.png":
        active.begin()
        start.wait()
        active.end()
      case "TEST-8.png", "TEST-9.png":
        visible.begin()
        finish.wait()
        visible.end()
      default:
        preloaded.begin()
        preloaded.end()
      }
      return image
    }
    let running = files.prefix(2).map { file in Task { await pipeline.load(file, maxPixelSize: 360) } }
    for _ in 0..<250 {
      if active.calls == 2 { break }
      try await Task.sleep(for: .milliseconds(2))
    }
    XCTAssertEqual(active.calls, 2)
    let queued = files.dropFirst(2).map { file in
      Task { await pipeline.load(file, maxPixelSize: 360, priority: .nearby) }
    }
    for _ in 0..<250 {
      if await pipeline.inFlightSubscribers == 10 { break }
      try await Task.sleep(for: .milliseconds(2))
    }
    // #8 enters the viewport. #9 is simultaneously requested by another view.
    await pipeline.bringForward(ThumbnailRequest(file: files[8]), maxPixelSize: 360)
    let shared = Task { await pipeline.load(files[9], maxPixelSize: 360) }
    for _ in 0..<250 {
      if await pipeline.inFlightSubscribers == 11 { break }
      try await Task.sleep(for: .milliseconds(2))
    }
    let subscribers = await pipeline.inFlightSubscribers
    XCTAssertEqual(subscribers, 11)
    start.release()
    for _ in 0..<250 {
      if visible.calls == 2 { break }
      try await Task.sleep(for: .milliseconds(2))
    }
    XCTAssertEqual(visible.calls, 2)
    XCTAssertEqual(preloaded.calls, 0)
    finish.release()
    for task in running + queued + [shared] {
      let result = await task.value
      XCTAssertNotNil(result)
    }
    XCTAssertEqual(visible.calls, 2)
    XCTAssertEqual(preloaded.calls, 6)
  }

  func testCancelledQueuedViewsSkipTheirDecodes() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let files = try (0..<10).map { try fixture(root, name: "TEST-\($0).png") }
    let image = try XCTUnwrap(ThumbnailLoader.load(files[0]))
    let counter = DecodeCounter()
    let gate = DecodeGate()
    defer { gate.release() }
    let pipeline = ThumbnailPipeline { _, _ in
      counter.begin()
      defer { counter.end() }
      gate.wait()
      return image
    }
    let active = files.prefix(2).map { file in Task { await pipeline.load(file) } }
    for _ in 0..<200 {
      if counter.calls == 2 { break }
      try await Task.sleep(for: .milliseconds(2))
    }
    let queued = files.dropFirst(2).map { file in Task { await pipeline.load(file) } }
    for _ in 0..<200 {
      if await pipeline.inFlightSubscribers == 10 { break }
      try await Task.sleep(for: .milliseconds(2))
    }
    queued.forEach { $0.cancel() }
    for _ in 0..<200 {
      if await pipeline.inFlightSubscribers == 2 { break }
      try await Task.sleep(for: .milliseconds(2))
    }
    gate.release()
    for task in active { _ = await task.value }
    for task in queued { _ = await task.value }
    XCTAssertEqual(counter.calls, 2)
  }
  func testChangedFileDuringDecodeIsNotCached() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = try fixture(root)
    let image = try XCTUnwrap(ThumbnailLoader.load(file))
    let counter = DecodeCounter()
    let pipeline = ThumbnailPipeline { url, _ in
      counter.begin()
      defer { counter.end() }
      if counter.calls == 1 {
        var bytes = try! Data(contentsOf: url)
        bytes.append(0)
        try! bytes.write(to: url)
      }
      return image
    }
    let stale = await pipeline.load(file)
    XCTAssertNil(stale)
    let cost = await pipeline.cachedBytes
    XCTAssertEqual(cost, 0)
    let fresh = await pipeline.load(file)
    XCTAssertNotNil(fresh)
    XCTAssertEqual(counter.calls, 2)
  }

}
