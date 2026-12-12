import AppKit
import Darwin
import IslandCore
@preconcurrency import SwiftTerm

@MainActor protocol EmbeddedPTYTransport: AnyObject {
  var onOutput: (([UInt8]) -> Void)? { get set }
  var onExit: ((Int32?) -> Void)? { get set }
  var onIssue: ((String) -> Void)? { get set }
  func start(_ spec: EmbeddedShellLaunch, cols: Int, rows: Int) -> Bool
  func send(_ bytes: ArraySlice<UInt8>)
  func resize(cols: Int, rows: Int)
  func end()
}

/// One owned child PTY. No ProcessInfo environment, logs, existing sessions, or shell command strings.
@MainActor final class NativeEmbeddedPTY: EmbeddedPTYTransport {
  var onOutput: (([UInt8]) -> Void)?
  var onExit: ((Int32?) -> Void)?
  var onIssue: ((String) -> Void)?
  private var owned = OwnedTerminalChild()
  private var pid: pid_t? { owned.pid }
  private var descriptor: Int32 = -1
  private var reader: DispatchSourceRead?
  private var monitor: DispatchSourceProcess?
  private var writeTask: Task<Void, Never>?
  private var endTask: Task<Void, Never>?
  private var output: [UInt8] = []
  private var ending: Bool { owned.isEnding }
  func start(_ spec: EmbeddedShellLaunch, cols: Int, rows: Int) -> Bool {
    guard pid == nil, descriptor == -1, spec.executable == "/bin/zsh",
      spec.arguments == ["-f", "-i"]
    else { return false }
    let size = EmbeddedTerminalSize.clamped(cols: cols, rows: rows)
    var dimensions = winsize(
      ws_row: UInt16(size.rows), ws_col: UInt16(size.cols), ws_xpixel: 0, ws_ypixel: 0)
    // Audited upstream helper preallocates argv/env before fork; child only chdir/execve/_exit.
    guard
      let child = PseudoTerminalHelpers.fork(
        andExec: spec.executable,
        args: [spec.executable] + spec.arguments, env: spec.environment,
        currentDirectory: spec.directory, desiredWindowSize: &dimensions)
    else { return false }
    guard owned.attach(child.pid) else {
      Darwin.close(child.masterFd)
      return false
    }
    descriptor = child.masterFd
    let processSource = DispatchSource.makeProcessSource(
      identifier: child.pid, eventMask: .exit, queue: .main)
    monitor = processSource
    processSource.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.reap() } }
    processSource.activate()
    let flags = fcntl(descriptor, F_GETFL)
    guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0,
      fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0
    else {
      onIssue?("终端通道未能安全配置，会话正在结束。")
      end()
      return true
    }
    let fd = descriptor
    let readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
    reader = readSource
    readSource.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.readAvailable(fd) }
    }
    // Close only after dispatch has deregistered the descriptor.
    readSource.setCancelHandler { Darwin.close(fd) }
    readSource.activate()
    return true
  }
  private func readAvailable(_ fd: Int32) {
    guard descriptor == fd else { return }
    var buffer = [UInt8](repeating: 0, count: 16_384)
    // Bounded main-queue read budget provides kernel PTY backpressure during output floods.
    for _ in 0..<4 {
      let count = Darwin.read(fd, &buffer, buffer.count)
      if count > 0 {
        onOutput?(Array(buffer.prefix(count)))
      } else if count == 0 || (count < 0 && errno == EIO) {
        stopIO()
        reap()
        return
      } else if errno == EINTR {
        continue
      } else if errno == EAGAIN {
        return
      } else {
        onIssue?("终端读取中断。")
        end()
        return
      }
    }
  }
  func send(_ bytes: ArraySlice<UInt8>) {
    guard pid != nil, descriptor >= 0, !ending else { return }
    guard bytes.count <= 1_048_576 - output.count else {
      onIssue?("输入队列已满，本次输入未发送。")
      return
    }
    output.append(contentsOf: bytes)
    flushInput()
  }
  private func flushInput() {
    guard descriptor >= 0, !output.isEmpty, !ending else { return }
    let count = output.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
    if count > 0 {
      output.removeFirst(count)
    } else if count < 0 && errno != EAGAIN && errno != EINTR {
      onIssue?("终端输入未能发送。")
      end()
      return
    }
    if !output.isEmpty && writeTask == nil {
      writeTask = Task { @MainActor [weak self] in
        try? await Task.sleep(for: .milliseconds(16))
        guard !Task.isCancelled, let self else { return }
        self.writeTask = nil
        self.flushInput()
      }
    }
  }
  func resize(cols: Int, rows: Int) {
    guard descriptor >= 0 else { return }
    let size = EmbeddedTerminalSize.clamped(cols: cols, rows: rows)
    var dimensions = winsize(
      ws_row: UInt16(size.rows), ws_col: UInt16(size.cols), ws_xpixel: 0, ws_ypixel: 0)
    _ = PseudoTerminalHelpers.setWinSize(masterPtyDescriptor: descriptor, windowSize: &dimensions)
  }
  func end() {
    guard let ownedPID = owned.beginEnding() else { return }
    stopIO()
    // This child is not reaped until reap() below; the PID cannot be reused in between.
    _ = Darwin.kill(ownedPID, SIGHUP)
    endTask = Task { @MainActor [weak self] in
      for _ in 0..<30 {
        try? await Task.sleep(for: .milliseconds(50))
        guard !Task.isCancelled, let self, self.pid == ownedPID else { return }
        self.reap()
        if self.pid == nil { return }
      }
      guard let self, self.owned.killCandidate(expected: ownedPID) == ownedPID else { return }
      _ = Darwin.kill(ownedPID, SIGKILL)
      // Only this owned child is waited on. No process-list scan or existing-terminal inspection.
      self.reap()
    }
  }
  private func reap() {
    guard let child = pid else { return }
    var status: Int32 = 0
    let result = waitpid(child, &status, WNOHANG)
    guard result == child || (result < 0 && errno == ECHILD) else { return }
    let wasEnding = ending
    owned.didReap(child)
    if !wasEnding, descriptor >= 0 { readAvailable(descriptor) }
    monitor?.cancel()
    monitor = nil
    endTask?.cancel()
    endTask = nil
    stopIO()
    let code = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
    onExit?(result == child ? code : nil)
  }
  private func stopIO() {
    writeTask?.cancel()
    writeTask = nil
    output.removeAll(keepingCapacity: false)
    let fd = descriptor
    descriptor = -1
    if let reader { reader.cancel() } else if fd >= 0 { Darwin.close(fd) }
    reader = nil
  }
}
