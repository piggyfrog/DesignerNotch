import Foundation

/// Validates a full worker conversation, not merely syntactically valid JSON lines.
public struct PromptEventValidator {
  public enum Failure: Error { case invalidSequence, invalidMeasurement, workerReportedError }
  private let request: PromptWorkerRequest
  private var ready = false, loaded = false, finished = false
  private var completed = 0
  private var active = false
  private var text = ""
  public init(request: PromptWorkerRequest) { self.request = request }
  public var isComplete: Bool { finished }
  public mutating func accept(_ event: PromptWorkerEvent) throws {
    guard !finished, (1...3).contains(request.repeats), !request.images.isEmpty else {
      throw Failure.invalidSequence
    }
    let index = completed / request.repeats
    let round = completed % request.repeats + 1
    let image = request.images.indices.contains(index) ? request.images[index].id : nil
    switch event.kind {
    case .ready:
      guard !ready, let machine = event.machine, machine.physicalMemory > 0,
        machine.physicalMemory <= UInt64(Int64.max),
        machine.processors > 0, !machine.chip.isEmpty,
        machine.loadAverage.allSatisfy({ $0.isFinite && $0 >= 0 })
      else { throw Failure.invalidSequence }
      ready = true
    case .loaded:
      guard ready, !loaded, let ms = event.loadMs, ms.isFinite, ms >= 0 else {
        throw Failure.invalidMeasurement
      }
      loaded = true
    case .roundStarted:
      guard loaded, !active, image != nil, event.imageID == image, event.round == round else {
        throw Failure.invalidSequence
      }
      active = true
      text = ""
    case .chunk:
      guard active, event.imageID == image, event.round == round, let chunk = event.message,
        text.utf8.count + chunk.utf8.count <= 32_768
      else { throw Failure.invalidSequence }
      text += chunk
    case .result:
      guard active, let value = event.result, value.imageID == image, value.round == round,
        value.text == text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        (1...request.maxTokens).contains(value.outputTokens), value.promptTokens > 0,
        [value.processingMs, value.generationMs].allSatisfy({ $0.isFinite && $0 >= 0 }),
        value.generationMs <= value.processingMs + 1,
        let first = value.firstOutputMs, first.isFinite, first >= 0,
        first <= value.processingMs + 1,
        ["stop", "length"].contains(value.stopReason), value.mlxPeakBytes >= 0,
        value.residentBytes <= UInt64(Int64.max),
        value.processPeakResidentBytes <= UInt64(Int64.max),
        value.loadAverage.allSatisfy({ $0.isFinite && $0 >= 0 })
      else { throw Failure.invalidMeasurement }
      active = false
      completed += 1
    case .finished:
      guard loaded, !active, completed == request.images.count * request.repeats else {
        throw Failure.invalidSequence
      }
      finished = true
    case .error: throw Failure.workerReportedError
    }
  }
}
