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
