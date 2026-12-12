import XCTest

@testable import WorkbenchKit

private actor ReaderGate {
  private(set) var count = 0
  private var acknowledge: (@Sendable () -> Void)?
  func receive(_ acknowledge: @escaping @Sendable () -> Void) {
    count += 1
    self.acknowledge = acknowledge
  }
  func release() {
    let done = acknowledge
    acknowledge = nil
    done?()
  }
}
final class BoundedPipeReaderTests: XCTestCase {
  func testUnacknowledgedChunkAppliesBackpressureAndPausedCancelIsSafe() async throws {
    let pipe = Pipe()
    let gate = ReaderGate()
    let reader = try BoundedPipeReader(file: pipe.fileHandleForReading) { _, acknowledge in
      Task { await gate.receive(acknowledge) }
    }
    defer {
      reader.cancel()
      try? pipe.fileHandleForWriting.close()
      try? pipe.fileHandleForReading.close()
    }
    try pipe.fileHandleForWriting.write(contentsOf: Data("first".utf8))
    for _ in 0..<100 {
      if await gate.count == 1 { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    let count = await gate.count
    XCTAssertEqual(count, 1)
    try pipe.fileHandleForWriting.write(contentsOf: Data("second".utf8))
    try await Task.sleep(for: .milliseconds(50))
    let held = await gate.count
    XCTAssertEqual(held, 1)
    await gate.release()
    for _ in 0..<100 {
      if await gate.count == 2 { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    let released = await gate.count
    XCTAssertEqual(released, 2)
    // Do not acknowledge the second chunk: teardown must balance a suspended source.
    reader.cancel()
  }
}
