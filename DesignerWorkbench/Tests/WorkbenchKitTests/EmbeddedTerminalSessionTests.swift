import AppKit
import IslandCore
import XCTest

@testable import WorkbenchKit

@MainActor private final class FakeEmbeddedTerminal: EmbeddedTerminalBackend {
  var view: NSView { fatalError("Tests must not create terminal UI") }
  var onExit: ((Int32?) -> Void)?
  var onIssue: ((String) -> Void)?
  var launches: [EmbeddedShellLaunch] = []
  var ended = 0
  var succeeds = true
  func start(_ launch: EmbeddedShellLaunch) -> Bool {
    launches.append(launch)
    return succeeds
  }
  func end() { ended += 1 }
}
final class EmbeddedTerminalSessionTests: XCTestCase {
  @MainActor func testOnlyExplicitOpenStartsOneSessionAndCloseRequiresConfirmation() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let config = root.appendingPathComponent("TEST-config")
    let backend = FakeEmbeddedTerminal()
    var factoryCalls = 0
    let session = EmbeddedTerminalSession(
      factory: {
        factoryCalls += 1
        return backend
      },
      configurationDirectory: {
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: false)
        return config
      })
    XCTAssertEqual(factoryCalls, 0)
    XCTAssertFalse(session.hasLiveSession)
    session.open()
    session.open()
    XCTAssertEqual(factoryCalls, 1)
    XCTAssertEqual(backend.launches.count, 1)
    XCTAssertEqual(session.focusRevision, 2)
    XCTAssertTrue(session.hasLiveSession)
    session.requestClose()
    XCTAssertTrue(session.confirmingClose)
    XCTAssertEqual(backend.ended, 0)
    session.cancelClose()
    XCTAssertFalse(session.confirmingClose)
    XCTAssertEqual(backend.ended, 0)
    var completions = 0
    session.end { completions += 1 }
    XCTAssertEqual(session.phase, .ending)
    XCTAssertEqual(backend.ended, 1)
    session.open()
    XCTAssertEqual(factoryCalls, 1)
    let duplicate = backend.onExit
    duplicate?(0)
    duplicate?(0)
    XCTAssertEqual(completions, 1)
    XCTAssertEqual(session.phase, .exited(0))
    XCTAssertNil(session.backend)
    XCTAssertFalse(FileManager.default.fileExists(atPath: config.path))
  }
  @MainActor func testNaturalExitCanRestartAndOldCallbacksCannotAffectNewSession() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    var backends: [FakeEmbeddedTerminal] = []
    let session = EmbeddedTerminalSession(
      factory: {
        let next = FakeEmbeddedTerminal()
        backends.append(next)
        return next
      },
      configurationDirectory: {
        let config = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: false)
        return config
      })
    session.open()
    let oldExit = backends[0].onExit
    oldExit?(0)
    XCTAssertEqual(session.phase, .exited(0))
    session.open()
    XCTAssertEqual(backends.count, 2)
    oldExit?(99)
    backends[0].onIssue?("STALE")
    XCTAssertEqual(session.phase, .running)
    XCTAssertNil(session.notice)
    session.end()
    backends[1].onExit?(0)
  }
  @MainActor func testFailedStartAndNonemptyPrivateConfigNeverDeleteContents() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let config = root.appendingPathComponent("TEST-config")
    let file = config.appendingPathComponent("TEST-user-created.txt")
    let backend = FakeEmbeddedTerminal()
    backend.succeeds = false
    let session = EmbeddedTerminalSession(
      factory: { backend },
      configurationDirectory: {
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: false)
        try Data("TEST-original".utf8).write(to: file)
        return config
      })
    session.open()
    XCTAssertEqual(session.phase, .failed)
    XCTAssertNotNil(session.notice)
    session.end()
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "TEST-original")
    XCTAssertNil(session.backend)
  }
}
