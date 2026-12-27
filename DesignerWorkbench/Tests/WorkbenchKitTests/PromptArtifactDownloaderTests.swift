import Foundation
import XCTest

@testable import IslandCore
@testable import WorkbenchKit

/// Intercept every request in these private URL sessions. No network is used.
private final class ModelFixtureProtocol: URLProtocol, @unchecked Sendable {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    guard let url = request.url, request.httpMethod == "GET", request.httpBody == nil,
      request.value(forHTTPHeaderField: "Authorization") == nil, request.value(forHTTPHeaderField: "Cookie") == nil
    else { client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return }
    let path = url.lastPathComponent
    if path.hasPrefix("retry-") {
      respondToRange(url, scenario: path)
      return
    }
    let final = path == "foreign" ? URL(string: "https://invalid.example/model")! : url
    let status = Int(path) ?? 200
    let response = HTTPURLResponse(url: final, statusCode: status, httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": "application/octet-stream"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    if path == "pause" {
      client?.urlProtocol(self, didLoad: Data(repeating: 1, count: 65_536))
      return
    }
    client?.urlProtocol(self, didLoad: Data("part".utf8))
    if path == "offline" {
      client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
      return
    }
    client?.urlProtocol(self, didLoad: Data("two".utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  private func respondToRange(_ url: URL, scenario: String) {
    guard request.value(forHTTPHeaderField: "Accept-Encoding") == "identity" else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    let requested = request.value(forHTTPHeaderField: "Range")
    let twice = scenario == "retry-twice" || scenario == "retry-exhaust"
    let full = requested == nil || scenario == "retry-full"
    let start = requested == "bytes=5-" ? 5 : 4
    guard requested == nil || requested == "bytes=4-" || (twice && requested == "bytes=5-") else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    var headers = ["Content-Type": "application/octet-stream"]
    if !full { headers["Content-Range"] = "bytes \(start)-6/7" }
    if requested != nil {
      switch scenario {
      case "retry-bad-start": headers["Content-Range"] = "bytes 3-6/7"
      case "retry-bad-end": headers["Content-Range"] = "bytes 4-5/7"
      case "retry-bad-total": headers["Content-Range"] = "bytes 4-6/9"
      case "retry-missing": headers["Content-Range"] = nil
      case "retry-length": headers["Content-Length"] = "4"
      case "retry-encoded": headers["Content-Encoding"] = "gzip"
      default: break
      }
    }
    let response = HTTPURLResponse(url: url, statusCode: full ? 200 : 206,
      httpVersion: "HTTP/1.1", headerFields: headers)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    if requested == nil || (twice && (start == 4 || scenario == "retry-exhaust")) {
      client?.urlProtocol(self, didLoad: Data((requested == nil ? "part" : (start == 4 ? "t" : "w")).utf8))
      // Let URLSession deliver the prefix to its delegate. Failing in the same
      // callback can discard a buffered body before it reaches the file.
      DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(45)) { [self] in
        client?.urlProtocol(self, didFailWithError: URLError(start == 4 ? .networkConnectionLost : .timedOut))
      }
      return
    }
    client?.urlProtocol(self, didLoad: Data((full ? "newdata" : (start == 4 ? "two" : "wo")).utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
}

private final class RecoveryLog: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [PromptArtifactRecovery] = []
  func append(_ state: PromptArtifactRecovery) { lock.withLock { values.append(state) } }
  var events: [PromptArtifactRecovery] { lock.withLock { values } }
}

@MainActor final class PromptArtifactDownloaderTests: XCTestCase {
  private func download(_ path: String, to file: URL, count: Int64 = 7) async throws {
    let url = URL(string: "https://huggingface.co/fixture/\(path)")!
    try await PromptArtifactDownloader().download(
      from: url, to: file, size: count, protocolClass: ModelFixtureProtocol.self,
      retryDelays: [.zero, .zero], progress: { _ in })
  }

  func testInFlightRetriesResumeExactBytesOrRestartOnlyTheCurrentFile() async throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    for name in ["once", "twice", "full"] {
      let url = try XCTUnwrap(URL(string: "https://huggingface.co/fixture/retry-" + name))
      let file = root.appendingPathComponent(name + ".bin")
      let log = RecoveryLog()
      try await PromptArtifactDownloader().download(from: url, to: file, size: 7,
        protocolClass: ModelFixtureProtocol.self, retryDelays: [.zero, .zero],
        recovery: { log.append($0) }, progress: { _ in })
      var events: [PromptArtifactRecovery] = [.waiting(attempt: 1, limit: 2), name == "full" ? .restarted : .resumed]
      if name == "twice" { events += [.waiting(attempt: 2, limit: 2), .resumed] }
      XCTAssertEqual(log.events, events)
      XCTAssertEqual(try Data(contentsOf: file), Data((name == "full" ? "newdata" : "parttwo").utf8))
    }
  }

  func testUnverifiedRangesNeverAppendToThePrefix() async throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    for name in ["bad-start", "bad-end", "bad-total", "missing", "length", "encoded"] {
      let file = root.appendingPathComponent(name)
      do {
        try await download("retry-" + name, to: file)
        XCTFail("Wrong range accepted for \(name)")
      } catch PromptArtifactDownloadError.invalidFile {}
      XCTAssertEqual(try Data(contentsOf: file), Data("part".utf8), name)
    }
  }

  func testRetryLimitAndCancellationBetweenAttempts() async throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    let failed = root.appendingPathComponent("exhausted.bin")
    do {
      try await download("retry-exhaust", to: failed)
      XCTFail("Unlimited retries")
    } catch let error as URLError { XCTAssertEqual(error.code, .timedOut) }
    XCTAssertEqual(try Data(contentsOf: failed), Data("parttw".utf8))
    let url = try XCTUnwrap(URL(string: "https://huggingface.co/fixture/retry-once"))
    let file = root.appendingPathComponent("cancelled.bin")
    let log = RecoveryLog()
    let operation = Task {
      try await PromptArtifactDownloader().download(from: url, to: file, size: 7,
        protocolClass: ModelFixtureProtocol.self, retryDelays: [.seconds(10)],
        recovery: { log.append($0) }, progress: { _ in })
    }
    let until = ContinuousClock.now.advanced(by: .seconds(2))
    while log.events.isEmpty && ContinuousClock.now < until { try await Task.sleep(for: .milliseconds(5)) }
    operation.cancel()
    do {
      try await operation.value
      XCTFail("Cancelled retry continued")
    } catch is CancellationError {}
    XCTAssertEqual(log.events, [.waiting(attempt: 1, limit: 1)])
    XCTAssertEqual(try Data(contentsOf: file), Data("part".utf8))
  }

  func testOnlyOneStagedFileIsWrittenBeforeTheResponseCompletes() async throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("test.bin")
    let transfer = Task { try await download("pause", to: file, count: 131_072) }
    defer { transfer.cancel() }
    let until = ContinuousClock.now.advanced(by: .seconds(2))
    while (try LocalStateIO.regularFileSize(file)) != 65_536 && ContinuousClock.now < until {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(try Data(contentsOf: file), Data(repeating: 1, count: 65_536))
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["test.bin"])
    transfer.cancel()
    do {
      try await transfer.value
      XCTFail("A partial download must not succeed")
    } catch is CancellationError {}
    try FileManager.default.removeItem(at: file)
    try await download("ok", to: file)
    XCTAssertEqual(try Data(contentsOf: file), Data("parttwo".utf8))
    let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
  }

  func testTruncatedOversizedAndInterruptedResponsesAreRejected() async throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    for size: Int64 in [3, 5, 8] {
      let file = root.appendingPathComponent("expected-\(size)")
      do {
        try await download("ok", to: file, count: size)
        XCTFail("Wrong size must fail")
      } catch PromptArtifactDownloadError.invalidFile {}
      XCTAssertLessThanOrEqual(Int64(try LocalStateIO.regularFileSize(file) ?? 0), size)
    }
    do {
      try await download("offline", to: root.appendingPathComponent("interrupted"))
      XCTFail("Mid-transfer network failures must propagate")
    } catch let error as URLError { XCTAssertEqual(error.code, .networkConnectionLost) }
  }

  func testBadStatusAndUntrustedFinalSourceNeverCreateFiles() async throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("test.bin")
    for code in [206, 404, 429, 500] {
      do {
        try await download(String(code), to: file)
        XCTFail("An error response cannot be installed")
      } catch PromptArtifactDownloadError.httpStatus(let actual) { XCTAssertEqual(actual, code) }
    }
    do {
      try await download("foreign", to: file)
      XCTFail("Only the approved model hosts are allowed")
    } catch PromptArtifactDownloadError.untrustedSource {}
    XCTAssertFalse(try LocalStateIO.itemExists(file))
  }

  func testExistingFilesAndLinksAreNeverOverwritten() async throws {
    let root = try OnlineImagePipeline.workspace()
    defer { try? FileManager.default.removeItem(at: root) }
    let original = root.appendingPathComponent("existing.bin")
    let link = root.appendingPathComponent("link.bin")
    let untouched = Data("keep".utf8)
    try untouched.write(to: original)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
    for destination in [original, link] {
      do {
        try await download("ok", to: destination)
        XCTFail("The stage cannot overwrite an existing path")
      } catch let error as CocoaError { XCTAssertEqual(error.code, .fileWriteFileExists) }
    }
    XCTAssertEqual(try Data(contentsOf: original), untouched)
    XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), original.path)
  }
}
