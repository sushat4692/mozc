// swift-tools-version: 5.9
// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import PackageDescription

let package = Package(
  name: "SushI",
  platforms: [.macOS(.v13)],
  products: [
    .executable(name: "SushI", targets: ["SushI"]),
    .executable(name: "SushIDictionary", targets: ["SushIDictionary"]),
    .executable(name: "SushISettings", targets: ["SushISettings"]),
    .executable(name: "sushi-dict", targets: ["sushi-dict"]),
  ],
  targets: [
    .executableTarget(
      name: "SushI",
      path: "Sources/SushI",
      linkerSettings: [
        .linkedFramework("Accelerate"),
        .linkedFramework("Cocoa"),
        .linkedFramework("InputMethodKit"),
      ]
    ),
    .executableTarget(
      name: "SushIDictionary",
      path: "Sources/SushIDictionary"
    ),
    .executableTarget(
      name: "SushISettings",
      path: "Sources/SushISettings"
    ),
    .executableTarget(
      name: "sushi-dict",
      path: "Sources/sushi-dict"
    ),
    .testTarget(
      name: "SushITests",
      dependencies: ["SushI", "SushIDictionary"],
      path: "Tests/SushITests"
    ),
  ],
  swiftLanguageVersions: [.v5]
)
