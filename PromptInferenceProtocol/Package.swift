// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "PromptInferenceProtocol", platforms: [.macOS(.v14)],
  products: [.library(name: "PromptInferenceProtocol", targets: ["PromptInferenceProtocol"])],
  targets: [.target(name: "PromptInferenceProtocol")])
