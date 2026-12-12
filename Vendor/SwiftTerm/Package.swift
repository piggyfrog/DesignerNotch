// swift-tools-version: 6.0
import PackageDescription
// Local audited library build only; no upstream executable, external dependency, or build plugin.
let package = Package(name:"SwiftTerm", platforms:[.macOS(.v14)],
  products:[.library(name:"SwiftTerm",targets:["SwiftTerm"])],
  targets:[.target(name:"SwiftTerm",path:"Sources/SwiftTerm",exclude:["Mac/README.md","Apple/Metal/Shaders.metal"])],
  swiftLanguageModes:[.v5])
