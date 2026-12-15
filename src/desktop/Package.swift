// swift-tools-version: 6.1

import Foundation
import PackageDescription

// The Rust staticlib is built by `make backend` into <repo>/target/release.
// Link it from SwiftPM without installing anything into /usr/local.
let packageDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let repositoryRoot = packageDirectory.deletingLastPathComponent().deletingLastPathComponent()
let rustLibraryDirectory = repositoryRoot.appendingPathComponent("target/release").path

let rustLinkerSettings: [LinkerSetting] = [
    .unsafeFlags(["-L\(rustLibraryDirectory)", "-lmink_backend"])
]

let package = Package(
    name: "mink-native",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Mink", targets: ["Mink"]),
        .library(name: "MinkCore", targets: ["MinkCore"]),
    ],
    targets: [
        // C header + module map generated into a Swift module named CMinkFFI.
        .target(
            name: "CMinkFFI",
            path: "ffi",
            publicHeadersPath: "include"
        ),
        // Thin Swift wrapper over the Rust C ABI (string ownership, null checks).
        .target(
            name: "MinkCore",
            dependencies: ["CMinkFFI"],
            path: "core",
            linkerSettings: rustLinkerSettings
        ),
        .target(
            name: "MinkShared",
            path: "shared"
        ),
        .target(
            name: "MinkDesignSystem",
            path: "design-system"
        ),
        .target(
            name: "MinkFeatures",
            dependencies: ["MinkCore", "MinkDesignSystem", "MinkShared"],
            path: "features"
        ),
        .target(
            name: "MinkShell",
            dependencies: ["MinkDesignSystem", "MinkFeatures", "MinkShared"],
            path: "shell"
        ),
        .executableTarget(
            name: "Mink",
            dependencies: ["MinkCore", "MinkFeatures", "MinkShell"],
            path: "app",
            linkerSettings: rustLinkerSettings
        ),
        .testTarget(
            name: "MinkCoreTests",
            dependencies: ["MinkCore"],
            path: "Tests/MinkCoreTests",
            linkerSettings: rustLinkerSettings
        ),
    ]
)
