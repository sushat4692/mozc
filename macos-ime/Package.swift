// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "MozcLite",
  platforms: [.macOS(.v13)],
  products: [
    .executable(name: "MozcLite", targets: ["MozcLite"]),
    .executable(name: "MozcLiteDictionary", targets: ["MozcLiteDictionary"]),
    .executable(name: "mozc-dict", targets: ["mozc-dict"]),
  ],
  targets: [
    .executableTarget(
      name: "MozcLite",
      path: "Sources/MozcLite",
      linkerSettings: [
        .linkedFramework("Cocoa"),
        .linkedFramework("InputMethodKit"),
      ]
    ),
    .executableTarget(
      name: "MozcLiteDictionary",
      path: "Sources/MozcLiteDictionary"
    ),
    .executableTarget(
      name: "mozc-dict",
      path: "Sources/mozc-dict"
    ),
    .testTarget(
      name: "MozcLiteTests",
      dependencies: ["MozcLite", "MozcLiteDictionary"],
      path: "Tests/MozcLiteTests"
    ),
  ],
  swiftLanguageVersions: [.v5]
)
