import Foundation
import PromptInferenceProtocol

@MainActor protocol PromptInferenceRunning: AnyObject {
  var available: Bool { get }
  func run(
    _ request: PromptWorkerRequest, onEvent: @escaping @MainActor (PromptWorkerEvent) -> Void)
    async throws
  func cancel()
}
enum PromptRunError: LocalizedError {
  case unavailable, protocolFailure, workerFailed
  var errorDescription: String? {
    switch self {
    case .unavailable: "本地推理组件未就绪，未下载或加载模型。"
    case .protocolFailure: "本地推理通信不完整，未计为成功。"
    case .workerFailed: "本地推理进程未能完成。"
    }
  }
}

/// Local stdin/stdout only; never uses a shell, HTTP server, auth token, or existing terminal.
@MainActor final class BundledPromptInferenceRunner: PromptInferenceRunning {
  private var process: Process?
  private var generation = UUID()
  private var pipe: Pipe?
  private var reader: BoundedPipeReader?
  private var endedStatus: Int32?
  private var reachedEOF = false
  private var buffer = Data()
  private var completed = false
  private var continuation: CheckedContinuation<Void, Error>?
  private var onEvent: (@MainActor (PromptWorkerEvent) -> Void)?
  private var parsingError = false
  private var validator: PromptEventValidator?
  private var cancelled = false
  private var helper: URL? { Bundle.main.url(forAuxiliaryExecutable: "PromptInferenceWorker") }
  var available: Bool {
    #if arch(arm64)
      guard let helper, FileManager.default.isExecutableFile(atPath: helper.path),
        let receiptURL = Bundle.main.url(
          forResource: "PromptWorkerCapabilities", withExtension: "json"),
        let data = try? Data(contentsOf: receiptURL),
        let receipt = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      else { return false }
      return receipt["schema"] as? Int == 1 && receipt["selfCheckPassed"] as? Bool == true
    #else
      false
    #endif
  }
  func run(
    _ request: PromptWorkerRequest, onEvent: @escaping @MainActor (PromptWorkerEvent) -> Void
  ) async throws {
    guard process == nil, available, let helper else { throw PromptRunError.unavailable }
    try Task.checkCancellation()
    let proc = Process()
    let output = Pipe()
    let input = Pipe()
    let token = UUID()
    generation = token
    completed = false
    parsingError = false
    validator = PromptEventValidator(request: request)
    cancelled = false
    endedStatus = nil
    reachedEOF = false
    buffer.removeAll()
    self.onEvent = onEvent
    self.pipe = output
    self.process = proc
    proc.executableURL = helper
    proc.arguments = []
    proc.standardInput = input
    proc.standardOutput = output
    // Do not persist diagnostic output, selected paths, prompts or model output to logs.
    proc.standardError = FileHandle.nullDevice
    proc.environment = [
      "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8", "HF_HUB_OFFLINE": "1",
      "TRANSFORMERS_OFFLINE": "1", "TOKENIZERS_PARALLELISM": "false",
    ]
    reader = try BoundedPipeReader(file: output.fileHandleForReading) {
      [weak self] data, acknowledge in
      Task { @MainActor [weak self] in
        defer { acknowledge() }
        guard let self, self.generation == token, !self.completed else { return }
        if data.isEmpty {
          self.reachedEOF = true
          self.reader?.cancel()
          self.tryFinish()
        } else {
          self.consume(data)
        }
      }
    }
    proc.terminationHandler = { [weak self] proc in
      let status = proc.terminationStatus
      Task { @MainActor [weak self] in
        guard let self, self.generation == token, !self.completed else { return }
        self.endedStatus = status
        self.tryFinish()
      }
    }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        self.continuation = continuation
        do {
          try proc.run()
          try? output.fileHandleForWriting.close()
          try? input.fileHandleForReading.close()
          try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(request))
          try input.fileHandleForWriting.close()
        } catch {
          self.parsingError = true
          if proc.isRunning {
            proc.terminate()
          } else {
            self.endedStatus = 1
            self.reachedEOF = true
            self.tryFinish()
          }
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in self?.cancel() }
    }
  }
  private func consume(_ data: Data) {
    guard !data.isEmpty, !parsingError else { return }
    buffer.append(data)
    guard buffer.count <= 131_072 else {
      parsingError = true
      if process?.isRunning == true { process?.terminate() }
      return
    }
    while let newline = buffer.firstIndex(of: 10) {
      let line = Data(buffer[..<newline])
      buffer.removeSubrange(...newline)
      guard !line.isEmpty, line.count <= 65_536,
        let event = try? JSONDecoder().decode(PromptWorkerEvent.self, from: line)
      else {
        parsingError = true
        if process?.isRunning == true { process?.terminate() }
        return
      }
      do { try validator?.accept(event) } catch {
        parsingError = true
        if event.kind == .error { onEvent?(event) }
        if process?.isRunning == true { process?.terminate() }
        return
      }
      onEvent?(event)
    }
  }
  func cancel() {
    cancelled = true
    if process?.isRunning == true { process?.terminate() }
  }
  private func tryFinish() { if let status = endedStatus, reachedEOF { finish(status: status) } }
  private func finish(status: Int32) {
    guard !completed else { return }
    completed = true
    reader?.cancel()
    reader = nil
    try? pipe?.fileHandleForReading.close()
    pipe = nil
    process = nil
    onEvent = nil
    let done = continuation
    continuation = nil
    if cancelled {
      done?.resume(throwing: CancellationError())
    } else if status != 0 || parsingError {
      done?.resume(throwing: PromptRunError.workerFailed)
    } else if validator?.isComplete != true || !buffer.isEmpty {
      done?.resume(throwing: PromptRunError.protocolFailure)
    } else {
      done?.resume()
    }
    buffer.removeAll(keepingCapacity: false)
  }
}
