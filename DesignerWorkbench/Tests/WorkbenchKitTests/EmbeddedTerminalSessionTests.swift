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
  @MainActor func testLibrarySwitchWaitsForTerminalAndImagePreviewWithoutLosingTheChosenLibrary() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let backend = FakeEmbeddedTerminal()
    let terminal = EmbeddedTerminalSession(factory: { backend }, configurationDirectory: {
      let directory = root.appendingPathComponent("test-configuration")
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
      return directory
    })
    let session = WorkbenchSession(root: root.appendingPathComponent("isolated"))
    defer { session.shutdown() }
    let candidate = root.appendingPathComponent("selected")
    let shelf = try ShelfStore(root: candidate.appendingPathComponent("Shelf"), limits: .library)
    let file = root.appendingPathComponent("mock.png")
    try TestRaster.writePNG(to: file)
    let item = try shelf.importCopy(from: file, imageOrigin: .file).item
    var opened: [URL] = []
    let manager = LibraryManagement(model: session.model, prompts: session.imagePrompts,
      folders: session.inspirationFolders, terminal: terminal, requestSwitch: { opened.append($0) })
    manager.previewLibrary(candidate)
    for _ in 0..<200 where manager.busy { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertNotNil(manager.candidate)
    XCTAssertNil(manager.switchUnavailableReason)
    terminal.open()
    XCTAssertNil(manager.unavailableReason, "Backups and package exports remain available")
    XCTAssertEqual(manager.switchUnavailableReason, "请先结束终端会话，再切换资料库")
    manager.confirmSwitch()
    XCTAssertTrue(opened.isEmpty)
    XCTAssertNotNil(manager.candidate)
    terminal.end {}
    XCTAssertEqual(manager.switchUnavailableReason, "正在结束终端会话")
    manager.confirmSwitch()
    XCTAssertTrue(opened.isEmpty)
    backend.onExit?(0)
    session.model.previewingImage = item
    XCTAssertEqual(manager.switchUnavailableReason, "请先关闭图片预览，再切换资料库")
    manager.confirmSwitch()
    XCTAssertTrue(opened.isEmpty)
    XCTAssertTrue(manager.showing)
    session.model.previewingImage = nil
    XCTAssertNil(manager.switchUnavailableReason)
    manager.confirmSwitch()
    XCTAssertEqual(opened.map(\.path), [candidate.path])
    XCTAssertNil(manager.candidate)
    XCTAssertFalse(manager.showing)
  }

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
    session.requestClose()
    XCTAssertTrue(session.confirmingClose)
    oldExit?(0)
    XCTAssertFalse(session.confirmingClose)
    XCTAssertEqual(session.phase, .exited(0))
    // Keep the last output on screen without accepting a second exit or late warning.
    XCTAssertNotNil(session.backend)
    oldExit?(99)
    backends[0].onIssue?("LATE")
    XCTAssertEqual(session.phase, .exited(0))
    XCTAssertNil(session.notice)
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
    let reason = try XCTUnwrap(session.notice)
    backend.onExit?(1)
    backend.onIssue?("LATE")
    XCTAssertEqual(session.phase, .failed)
    XCTAssertEqual(session.notice, reason)
    session.end()
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "TEST-original")
    XCTAssertNil(session.backend)
  }
}
