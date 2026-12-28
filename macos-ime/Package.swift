// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "MozcLite",
  platforms: [.macOS(.v13)],
  products: [
    .executable(name: "MozcLite", targets: ["MozcLite"]),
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
      name: "mozc-dict",
      path: "Sources/mozc-dict"
    ),
    .testTarget(
      name: "MozcLiteTests",
      dependencies: ["MozcLite"],
      path: "Tests/MozcLiteTests"
    ),
  ],
  swiftLanguageVersions: [.v5]
)
