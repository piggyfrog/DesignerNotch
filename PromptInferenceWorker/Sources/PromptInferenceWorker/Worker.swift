import Darwin
import Foundation
import ImageIO
import MLX
import MLXLMCommon
import MLXNN
import MLXVLM
import PromptInferenceProtocol

@main struct PromptInferenceWorker {
  static let clock = ContinuousClock()
  static func ms(_ start: ContinuousClock.Instant) -> Double {
    let duration = start.duration(to: clock.now).components
    return Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
  }
  static func emit(_ event: PromptWorkerEvent) throws {
    var data = try JSONEncoder().encode(event)
    data.append(10)
    try FileHandle.standardOutput.write(contentsOf: data)
  }
  static func loadAverage() -> [Double] {
    var values = [Double](repeating: 0, count: 3)
    return getloadavg(&values, 3) == 3 ? values : []
  }
  static func memory() -> (resident: UInt64, peak: UInt64) {
    var info = mach_task_basic_info()
    var size = mach_msg_type_number_t(
      MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { p in
      p.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
        task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &size)
      }
    }
    return result == KERN_SUCCESS ? (info.resident_size, info.resident_size_max) : (0, 0)
  }
  static func machine() -> PromptMachineInfo {
    var size = 0
    sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
    var bytes = [CChar](repeating: 0, count: max(1, size))
    sysctlbyname("machdep.cpu.brand_string", &bytes, &size, nil, 0)
    return .init(
      os: ProcessInfo.processInfo.operatingSystemVersionString,
      chip: String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self),
      physicalMemory: ProcessInfo.processInfo.physicalMemory,
      processors: ProcessInfo.processInfo.activeProcessorCount, loadAverage: loadAverage())
  }
  static func main() async {
    do {
      if CommandLine.arguments.contains("--capabilities") {
        try emit(
          .init(
            kind: .ready, machine: machine(),
            message: "MLX Swift LM 3.32.3 / MLX 0.32.3; pinned Qwen3.5 2B 4-bit; no models loaded"))
        return
      }
      let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
      if executable.deletingLastPathComponent().lastPathComponent == "MacOS" {
        let library = executable.deletingLastPathComponent().deletingLastPathComponent()
          .appendingPathComponent("Resources/mlx.metallib")
        guard FileManager.default.fileExists(atPath: library.path) else {
          throw CocoaError(.fileNoSuchFile)
        }
        GPU.metallib = library
      }
      if CommandLine.arguments.contains("--self-check") {
        let result = MLXArray([1, 2, 3]) + 1
        eval(result)
        guard result.asArray(Int.self) == [2, 3, 4] else { throw CocoaError(.coderInvalidValue) }
        try emit(
          .init(
            kind: .ready, machine: machine(),
            message: "MLX array evaluation passed; no model weights or images used"))
        return
      }
      var input = Data()
      while let chunk = try FileHandle.standardInput.read(upToCount: 16_384), !chunk.isEmpty {
        guard input.count + chunk.count <= 65_536 else { throw CocoaError(.fileReadTooLarge) }
        input.append(chunk)
      }
      let request = try JSONDecoder().decode(PromptWorkerRequest.self, from: input)
      guard request.schema == 1, (1...8).contains(request.images.count),
        (1...3).contains(request.repeats), request.modelDirectory.hasPrefix("/"),
        request.purpose == nil || request.repeats == 1
      else { throw CocoaError(.coderInvalidValue) }
      let directory = URL(fileURLWithPath: request.modelDirectory, isDirectory: true)
      let config =
        try JSONSerialization.jsonObject(
          with: Data(contentsOf: directory.appendingPathComponent("config.json"))) as? [String: Any]
      guard config?["model_type"] as? String == "qwen3_5",
        (config?["quantization"] as? [String: Any])?["bits"] as? Int == 4
      else { throw CocoaError(.coderInvalidValue) }
      try emit(.init(kind: .ready, machine: machine()))
      let loadStart = clock.now
      let model = try await VLMModelFactory.shared.loadContainer(
        from: directory, using: LocalTokenizerLoader())
      let stop = "<|im_end|>"
      let stopID = await model.perform { $0.tokenizer.convertTokenToId(stop) }
      guard stopID != nil else { throw CocoaError(.coderInvalidValue) }
      await model.update { $0.configuration.extraEOSTokens.insert(stop) }
      await model.perform { context in eval(context.model) }
      try emit(.init(kind: .loaded, loadMs: ms(loadStart)))
      for image in request.images {
        let framePaths = [image.path] + (image.additionalVideoFramePaths ?? [])
        guard framePaths.count <= 4, framePaths.allSatisfy({ $0.hasPrefix("/") }),
          image.width > 0, image.height > 0, image.width <= 1280,
          image.height <= 1280
        else { throw CocoaError(.coderInvalidValue) }
        for round in 1...request.repeats {
          try Task.checkCancellation()
          try emit(.init(kind: .roundStarted, round: round, imageID: image.id))
          let start = clock.now
          var firstOutput: Double?
          var text = ""
          var completion: GenerateCompletionInfo?
          let session = ChatSession(
            model,
            generateParameters: .init(maxTokens: request.maxTokens, temperature: 0, seed: 42),
            processing: .init(
              resize: CGSize(
                width: PromptRecipe.processingEdge, height: PromptRecipe.processingEdge)),
            additionalContext: ["enable_thinking": false])
          for try await event in session.streamDetails(
            to: request.instruction(for: image), images: framePaths.map { .url(URL(fileURLWithPath: $0)) })
          {
            try Task.checkCancellation()
            switch event {
            case .chunk(let chunk):
              if firstOutput == nil, !chunk.isEmpty { firstOutput = ms(start) }
              text += chunk
              guard text.utf8.count <= 32_768 else { throw CocoaError(.fileReadTooLarge) }
              try emit(.init(kind: .chunk, round: round, message: chunk, imageID: image.id))
            case .info(let info): completion = info
            default: break
            }
          }
          guard let completion, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CocoaError(.coderInvalidValue)
          }
          if case .cancelled = completion.stopReason { throw CancellationError() }
          let memory = memory()
          let result = PromptRoundResult(
            imageID: image.id, round: round, text: text,
            outputTokens: completion.generationTokenCount,
            promptTokens: completion.promptTokenCount, generationMs: completion.generateTime * 1000,
            stopReason: String(describing: completion.stopReason), processingMs: ms(start),
            firstOutputMs: firstOutput, residentBytes: memory.resident,
            processPeakResidentBytes: memory.peak, mlxPeakBytes: MLX.Memory.peakMemory,
            loadAverage: loadAverage())
          try emit(.init(kind: .result, round: round, result: result, imageID: image.id))
        }
      }
      try emit(.init(kind: .finished))
    } catch {
      try? emit(.init(kind: .error, message: "本地推理未完成：" + String(describing: error)))
      exit(1)
    }
  }
}
