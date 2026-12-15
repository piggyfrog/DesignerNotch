import AppKit
import Combine
import Darwin
import IslandCore

@MainActor protocol EmbeddedTerminalBackend: AnyObject {
  var view: NSView { get }
  var onExit: ((Int32?) -> Void)? { get set }
  var onIssue: ((String) -> Void)? { get set }
  func start(_ launch: EmbeddedShellLaunch) -> Bool
  func end()
}

@MainActor public final class EmbeddedTerminalSession: ObservableObject {
  public enum Phase: Equatable {
    case idle, running, ending
    case exited(Int32?)
    case failed
  }
  @Published public private(set) var phase: Phase = .idle
  @Published public var confirmingClose = false
  @Published public private(set) var notice: String?
  @Published public private(set) var focusRevision: UInt64 = 0
  public var hasLiveSession: Bool { phase == .running || phase == .ending }
  var backend: (any EmbeddedTerminalBackend)?
  private let factory: () -> any EmbeddedTerminalBackend
  private let makeConfigurationDirectory: () throws -> URL
  private var configurationDirectory: URL?
  private var generation = UUID()
  private var completion: (() -> Void)?
  public convenience init() {
    self.init(
      factory: { NativeTerminalBackend() },
      configurationDirectory: {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
          "designer-notch-zsh-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
          at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return dir
      })
  }
  init(
    factory: @escaping () -> any EmbeddedTerminalBackend,
    configurationDirectory: @escaping () throws -> URL
  ) {
    self.factory = factory
    self.makeConfigurationDirectory = configurationDirectory
  }
  public func open() {
    guard phase != .ending else { return }
    if phase == .running {
      focusRevision &+= 1
      return
    }
    discardFinishedBackend()
    do {
      let directory = try makeConfigurationDirectory()
      configurationDirectory = directory
      guard
        let spec = EmbeddedShellLaunch(
          home: NSHomeDirectory(), username: NSUserName(), configurationDirectory: directory.path)
      else { throw CocoaError(.fileWriteInvalidFileName) }
      let backend = factory()
      self.backend = backend
      let token = UUID()
      generation = token
      backend.onIssue = { [weak self] message in
        guard let self, self.generation == token, self.hasLiveSession else { return }
        self.notice = message
      }
      backend.onExit = { [weak self] code in
        guard let self, self.generation == token, self.hasLiveSession else { return }
        let wasEnding = self.phase == .ending
        // A shell can exit on its own while its close confirmation is still visible.
        if self.confirmingClose { self.confirmingClose = false }
        self.phase = .exited(code)
        if wasEnding { self.discardFinishedBackend() } else { self.cleanupConfigurationDirectory() }
        let done = self.completion
        self.completion = nil
        done?()
      }
      phase = .running
      notice = nil
      guard backend.start(spec) else {
        phase = .failed
        notice = "终端会话未能启动。"
        // Native backend continues reaping a failed startup's owned child if needed.
        backend.end()
        cleanupConfigurationDirectory()
        return
      }
      focusRevision &+= 1
    } catch {
      phase = .failed
      notice = "无法准备本地终端会话。"
      cleanupConfigurationDirectory()
    }
  }
  public func requestClose() { if phase == .running { confirmingClose = true } }
  public func cancelClose() { confirmingClose = false }
  public func end(completion: (() -> Void)? = nil) {
    confirmingClose = false
    guard hasLiveSession, let backend else {
      discardFinishedBackend()
      completion?()
      return
    }
    if phase == .ending {
      if let completion { self.completion = completion }
      return
    }
    self.completion = completion
    phase = .ending
    backend.end()
  }
  private func cleanupConfigurationDirectory() {
    // Remove only our empty temporary config directory, never recursive-delete shell-created contents.
    if let directory = configurationDirectory {
      _ = directory.path.withCString { Darwin.rmdir($0) }
    }
    configurationDirectory = nil
  }
  private func discardFinishedBackend() {
    guard !hasLiveSession else { return }
    backend = nil
    generation = UUID()
    cleanupConfigurationDirectory()
  }
}
