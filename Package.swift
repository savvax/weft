// swift-tools-version: 6.2
import PackageDescription

let strict: [SwiftSetting] = [.treatAllWarnings(as: .error)]
/// Unsafe constructs are compile errors in these modules.
let safe: [SwiftSetting] = strict + [.strictMemorySafety()]

let package = Package(
  name: "Weft",
  defaultLocalization: "en",
  platforms: [.macOS("27.0")],
  targets: [
    .target(name: "WeftShared", swiftSettings: safe),
    .target(name: "WeftCore", dependencies: ["WeftShared"], swiftSettings: safe),
    .target(name: "WeftEngine", dependencies: ["WeftCore"], swiftSettings: safe),
    .target(name: "WeftSystem", dependencies: ["WeftEngine"], swiftSettings: strict),
    .target(
      name: "WeftUI", dependencies: ["WeftCore"], resources: [.process("Resources")], swiftSettings: safe),
    .executableTarget(name: "Weft", dependencies: ["WeftUI", "WeftSystem"], swiftSettings: strict),
    .executableTarget(name: "weft-helper", dependencies: ["WeftShared"], swiftSettings: strict),

    // Fake ports and test packet builders shared by test targets.
    .target(name: "WeftFakes", dependencies: ["WeftEngine"], path: "Tests/WeftFakes", swiftSettings: strict),

    .testTarget(name: "WeftSharedTests", dependencies: ["WeftShared"]),
    .testTarget(name: "WeftCoreTests", dependencies: ["WeftCore", "WeftFakes"]),
    .testTarget(name: "WeftEngineTests", dependencies: ["WeftEngine", "WeftFakes"]),
    .testTarget(name: "WeftSystemTests", dependencies: ["WeftSystem", "WeftFakes"]),
    .testTarget(name: "WeftUITests", dependencies: ["WeftUI"]),
    .testTarget(name: "WeftAppTests", dependencies: ["Weft", "WeftFakes"]),
    .testTarget(name: "WeftHelperTests", dependencies: ["weft-helper"]),
  ],
  swiftLanguageModes: [.v6]
)
