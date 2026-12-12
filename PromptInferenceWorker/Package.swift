// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "PromptInferenceWorker", platforms: [.macOS(.v14)],
  products: [.executable(name: "PromptInferenceWorker", targets: ["PromptInferenceWorker"])],
  dependencies: [
    .package(path: "../PromptInferenceProtocol"),
    .package(url: "https://github.com/ml-explore/mlx-swift-lm", exact: "3.32.3", traits: []),
    .package(url: "https://github.com/ml-explore/mlx-swift", exact: "0.32.3"),
    .package(url: "https://github.com/huggingface/swift-transformers", exact: "1.4.0"),
  ],
  targets: [
    .executableTarget(
      name: "PromptInferenceWorker",
      dependencies: [
        .product(name: "PromptInferenceProtocol", package: "PromptInferenceProtocol"),
        .product(name: "MLXVLM", package: "mlx-swift-lm"),
        .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
        .product(name: "MLX", package: "mlx-swift"), .product(name: "MLXNN", package: "mlx-swift"),
        .product(name: "Tokenizers", package: "swift-transformers"),
        .product(name: "Hub", package: "swift-transformers"),
      ])
  ])
