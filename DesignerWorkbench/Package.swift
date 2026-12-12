// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "DesignerIsland", platforms: [.macOS(.v14)],
  products: [
    .executable(name: "DesignerIsland", targets: ["DesignerIsland"]),
    .library(name: "WorkbenchKit", targets: ["WorkbenchKit"]),
  ],
  dependencies: [
    .package(path: "../Vendor/SwiftTerm"), .package(path: "../PromptInferenceProtocol"),
  ],
  targets: [
    .target(
      name: "IslandCore",
      dependencies: [.product(name: "PromptInferenceProtocol", package: "PromptInferenceProtocol")]),
    .target(
      name: "WorkbenchKit",
      dependencies: [
        "IslandCore", .product(name: "SwiftTerm", package: "SwiftTerm"),
        .product(name: "PromptInferenceProtocol", package: "PromptInferenceProtocol"),
      ]),
    .executableTarget(name: "DesignerIsland", dependencies: ["WorkbenchKit"]),
    .testTarget(name: "IslandCoreTests", dependencies: ["IslandCore"]),
    .testTarget(name: "WorkbenchKitTests", dependencies: ["WorkbenchKit"]),
  ]
)
