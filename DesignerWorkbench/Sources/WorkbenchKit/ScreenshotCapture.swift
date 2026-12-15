import AppKit
import CoreGraphics
import Darwin
import IslandCore

@MainActor protocol ScreenCapturing: AnyObject {
  func capture(to destination: URL, completion: @escaping @MainActor (CaptureOutcome) -> Void)
  func cancel()
}

enum CaptureOutcome: Equatable, Sendable {
  case saved
  case cancelled
  case permissionRequired
  case failed
}

struct ScreenshotPermission {
  let preflight: () -> Bool
  let request: () -> Bool

  static var system: Self {
    Self(preflight: { CGPreflightScreenCaptureAccess() }, request: { CGRequestScreenCaptureAccess() })
  }
}

public struct ScreenshotFeedback: Equatable, Identifiable, Sendable {
  public enum Kind: Equatable, Sendable { case permission, recovery, failure }
  public enum Action: String, Sendable {
    case capture = "区域截图"
    case recovery = "上一张截图待另存"
    case blocked = "无法读取截图恢复记录"

    init(recoveryURL: URL?, blocked: Bool) {
      self = blocked ? .blocked : recoveryURL != nil ? .recovery : .capture
    }
  }
  public static let permissionGuidance =
    "请在系统设置中为设计岛开启录屏权限，然后重新打开应用。"
  public let kind: Kind
  public let message: String
  public let id = UUID()
}

extension WorkbenchModel {
  var screenshotAction: ScreenshotFeedback.Action {
    .init(recoveryURL: recoveryCaptureURL, blocked: captureRecoveryBlocked)
  }
}

/// No screen is read until the user explicitly requests a capture.
@MainActor final class SystemScreenshotCapture: ScreenCapturing {
  private var process: Process?
  private var startTask: Task<Void, Never>?
  private var generation = UUID()
  private var completion: (@MainActor (CaptureOutcome) -> Void)?
  private let permission: () -> Bool

  init(permission: @escaping () -> Bool) {
    self.permission = permission
  }

  func capture(to destination: URL, completion: @escaping @MainActor (CaptureOutcome) -> Void) {
    guard process == nil, startTask == nil else {
      completion(.failed)
      return
    }
    guard permission() else {
      WorkbenchInteractionLog.record("screenshot permission-required source=preflight")
      completion(.permissionRequired)
      return
    }
    self.completion = completion
    let active = UUID()
    generation = active
    // Wait for the notch and floating reference windows to leave the display.
    startTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
      guard let self, self.generation == active else { return }
      self.startTask = nil
      self.launchSelection(to: destination, active: active)
    }
  }

  private func launchSelection(to destination: URL, active: UUID) {
    let proc = Process()
    let diagnostic = CaptureDiagnostic()
    proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    // Use the system selector with no `-m` or `-D` restriction, including on external displays.
    proc.arguments = ["-i", "-s", "-x", "-t", "png", destination.path]
    proc.standardError = diagnostic?.handle ?? FileHandle.nullDevice
    proc.standardOutput = FileHandle.nullDevice
    proc.terminationHandler = { [weak self] finished in
      let status = finished.terminationStatus
      let exited = finished.terminationReason == .exit
      let stderr = diagnostic?.read() ?? ""
      diagnostic?.remove()
      Task { @MainActor [weak self] in
        if self?.process === finished { self?.process = nil }
        guard let self, self.generation == active else {
          // An asynchronous writer can win the race against cancellation. This URL is unique
          // to the abandoned request and never shared with the next capture.
          try? FileManager.default.removeItem(at: destination)
          return
        }
        let bytes = try? LocalStateIO.regularFileSize(destination)
        let result = Self.outcome(status: status, exited: exited, bytes: bytes, diagnostic: stderr)
        let label: String
        switch result {
        case .saved: label = "saved"
        case .cancelled: label = "cancelled"
        case .permissionRequired: label = "permission-required"
        case .failed: label = "failed"
        }
        // A category and exit code are enough to diagnose this flow. Don't log stderr or paths.
        WorkbenchInteractionLog.record("screenshot result=\(label) status=\(status)")
        self.finish(result)
      }
    }
    do {
      self.process = proc
      try proc.run()
      WorkbenchInteractionLog.record("screenshot selector-started")
    } catch {
      self.process = nil
      diagnostic?.remove()
      WorkbenchInteractionLog.record("screenshot selector-launch-failed")
      finish(.failed)
    }
  }

  nonisolated static func outcome(
    status: Int32, exited: Bool, bytes: Int?, diagnostic: String
  ) -> CaptureOutcome {
    if exited, status == 0, let bytes, bytes > 0 { return .saved }
    let message = diagnostic.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if message.contains("screen recording permission") || message.contains("not authorized")
      || (message.contains("screen") && message.contains("access denied"))
    {
      return .permissionRequired
    }
    if exited, bytes == nil, status == 0 || status == 1,
      message.isEmpty || message.contains("user cancelled") || message.contains("user canceled")
    {
      return .cancelled
    }
    return .failed
  }

  func cancel() {
    generation = UUID()
    startTask?.cancel()
    startTask = nil
    // Keep the exit handler until the process acknowledges cancellation so it can clean up.
    if process?.isRunning == true { process?.terminate() }
    finish(.cancelled)
  }

  private func finish(_ outcome: CaptureOutcome) {
    let callback = completion
    completion = nil
    callback?(outcome)
  }
}

/// The child can write without a bounded pipe stalling the selector. The reader processes
/// only the first few kilobytes after exit, then removes the owner-only temporary file.
private struct CaptureDiagnostic: Sendable {
  let url: URL
  let handle: FileHandle

  init?() {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      "designer-capture-\(UUID().uuidString).diagnostic")
    let descriptor = url.withUnsafeFileSystemRepresentation { path -> Int32 in
      guard let path else { return -1 }
      return Darwin.open(path, O_CREAT | O_EXCL | O_NOFOLLOW | O_RDWR | O_CLOEXEC, 0o600)
    }
    guard descriptor >= 0 else { return nil }
    self.url = url
    handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
  }

  func read() -> String {
    do {
      try handle.seek(toOffset: 0)
      return String(decoding: try handle.read(upToCount: 4_096) ?? Data(), as: UTF8.self)
    } catch { return "" }
  }

  func remove() {
    try? handle.close()
    try? FileManager.default.removeItem(at: url)
  }
}
