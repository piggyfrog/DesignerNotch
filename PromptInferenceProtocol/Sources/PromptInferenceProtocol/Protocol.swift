import Foundation

public enum PromptModelID: String, Codable, CaseIterable, Sendable, Identifiable {
  case qwen352b4bit
  public var id: String { rawValue }
  public var title: String { "Qwen3.5 2B · 4-bit" }
  public var repository: String { "mlx-community/Qwen3.5-2B-4bit" }
  public var revision: String { "674aaa7240b91e8012fcad5d791b7dfe5ba90207" }
}
public struct PromptImageInput: Codable, Sendable {
  public let id: String
  public let path: String
  public let width: Int
  public let height: Int
  public let additionalVideoFramePaths: [String]?
  public init(id: String, path: String, width: Int, height: Int, additionalVideoFramePaths: [String]? = nil) {
    self.id = id
    self.path = path
    self.width = width
    self.height = height
    self.additionalVideoFramePaths = additionalVideoFramePaths
  }
}
public enum PromptWorkerPurpose: String, Codable, Sendable {
  case pinnedDescription, imageMetadata, videoMetadata
}
public struct PromptWorkerRequest: Codable, Sendable {
  public let schema: Int
  public let model: PromptModelID
  public let modelDirectory: String
  public let images: [PromptImageInput]
  public let repeats: Int
  public let purpose: PromptWorkerPurpose?
  public var maxTokens: Int {
    switch purpose {
    case .pinnedDescription: 64
    case .imageMetadata, .videoMetadata: ImageMetadataRecipe.maxTokens
    case nil: PromptRecipe.maxTokens
    }
  }
  public var instruction: String {
    switch purpose {
    case .pinnedDescription: OpenImageTagRecipe.instruction
    case .imageMetadata: ImageMetadataRecipe.instruction
    case .videoMetadata: ImageMetadataRecipe.namedVideoInstruction
    case nil: PromptRecipe.instruction
    }
  }
  public func instruction(for image: PromptImageInput) -> String {
    if purpose == .imageMetadata && image.additionalVideoFramePaths != nil {
      return ImageMetadataRecipe.namedVideoInstruction
    }
    return instruction
  }
  public init(
    model: PromptModelID, modelDirectory: String, images: [PromptImageInput], repeats: Int = 3,
    purpose: PromptWorkerPurpose? = nil
  ) {
    schema = 1
    self.model = model
    self.modelDirectory = modelDirectory
    self.images = images
    self.repeats = repeats
    self.purpose = purpose
  }
}
public struct PromptMachineInfo: Codable, Sendable {
  public let os: String
  public let chip: String
  public let physicalMemory: UInt64
  public let processors: Int
  public let loadAverage: [Double]
  public init(
    os: String, chip: String, physicalMemory: UInt64, processors: Int, loadAverage: [Double]
  ) {
    self.os = os
    self.chip = chip
    self.physicalMemory = physicalMemory
    self.processors = processors
    self.loadAverage = loadAverage
  }
}
public struct PromptRoundResult: Codable, Sendable, Identifiable {
  public var id: String { imageID + "-" + String(round) }
  public let imageID: String
  public let outputTokens: Int
  public let promptTokens: Int
  public let generationMs: Double
  public let stopReason: String
  public let round: Int
  public let text: String
  public let processingMs: Double
  public let firstOutputMs: Double?
  public let residentBytes: UInt64
  public let processPeakResidentBytes: UInt64
  public let mlxPeakBytes: Int
  public let loadAverage: [Double]
  public init(
    imageID: String, round: Int, text: String, outputTokens: Int, promptTokens: Int,
    generationMs: Double, stopReason: String, processingMs: Double, firstOutputMs: Double?,
    residentBytes: UInt64, processPeakResidentBytes: UInt64, mlxPeakBytes: Int,
    loadAverage: [Double]
  ) {
    self.imageID = imageID
    self.outputTokens = outputTokens
    self.promptTokens = promptTokens
    self.generationMs = generationMs
    self.stopReason = stopReason
    self.round = round
    self.text = text
    self.processingMs = processingMs
    self.firstOutputMs = firstOutputMs
    self.residentBytes = residentBytes
    self.processPeakResidentBytes = processPeakResidentBytes
    self.mlxPeakBytes = mlxPeakBytes
    self.loadAverage = loadAverage
  }
}
public struct PromptWorkerEvent: Codable, Sendable {
  public enum Kind: String, Codable, Sendable {
    case ready, loaded, roundStarted, chunk, result, finished, error
  }
  public let kind: Kind
  public var loadMs: Double?
  public var round: Int?
  public var result: PromptRoundResult?
  public var machine: PromptMachineInfo?
  public var message: String?
  public var imageID: String?
  public init(
    kind: Kind, loadMs: Double? = nil, round: Int? = nil, result: PromptRoundResult? = nil,
    machine: PromptMachineInfo? = nil, message: String? = nil, imageID: String? = nil
  ) {
    self.kind = kind
    self.loadMs = loadMs
    self.round = round
    self.result = result
    self.machine = machine
    self.message = message
    self.imageID = imageID
  }
}
public enum PromptRecipe {
  public static let maxTokens = 512
  public static let processingEdge = 512
  public static let instruction =
    "Describe only visible facts in this image as a reusable image-generation prompt. Include subject, composition, viewpoint, geometry, materials, lighting, palette, background and style. Do not invent brands, identities, text or unseen details. Output two concise paragraphs: first a Chinese description beginning with 中文：, then an English prompt beginning with English prompt:. Do not output reasoning. This is a speculative visual description, never the original prompt."

  public static let version = "design-caption-bilingual-v3-native-processors"
  public static let languageLabel = "中英双语"
}
