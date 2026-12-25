// swift-tools-version: 6.1

import Foundation
import PackageDescription

// The Rust staticlib is built by `just backend` into <repo>/target/release.
// Link it from SwiftPM without installing anything into /usr/local.
let packageDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let repositoryRoot = packageDirectory.deletingLastPathComponent().deletingLastPathComponent()
let rustLibraryDirectory = repositoryRoot.appendingPathComponent("target/release").path

let rustLinkerSettings: [LinkerSetting] = [
    .unsafeFlags(["-L\(rustLibraryDirectory)", "-lmink_backend"])
]

// Each domain crate `src/backend/<domain>` (package `mink-<domain>`) is
// auto-discovered by `build.rs`, which generates:
//   ffi/c/<domain>/include/mink_<domain>FFI.h + module.modulemap -> C module mink_<domain>FFI
//   ffi/<domain>.swift                                           -> Swift module Mink<Domain>
// Discover those generated files so new domains need no Package.swift edits.
func swiftModuleName(for domain: String) -> String {
    let words = domain.split(whereSeparator: { $0 == "_" || $0 == "-" })
    let pascalCase = words.map { word in
        word.prefix(1).uppercased() + word.dropFirst()
    }.joined()
    return "Mink\(pascalCase)"
}

func discoverDomains(in ffiDirectory: URL) -> [String] {
    let fileManager = FileManager.default
    let names = (try? fileManager.contentsOfDirectory(atPath: ffiDirectory.path)) ?? []
    return names
        .filter { $0.hasSuffix(".swift") }
        .map { String($0.dropLast(".swift".count)) }
        .filter { domain in
            let includeDir = ffiDirectory
                .appendingPathComponent("c/\(domain)/include")
                .path
            return fileManager.fileExists(atPath: includeDir)
        }
        .sorted()
}

let ffiDirectory = packageDirectory.appendingPathComponent("ffi")
let domains = discoverDomains(in: ffiDirectory)

let domainCTargets: [Target] = domains.map { domain in
    Target.target(
        name: "mink_\(domain)FFI",
        path: "ffi/c/\(domain)",
        publicHeadersPath: "include"
    )
}

let domainSwiftTargets: [Target] = domains.map { domain in
    let otherSwiftFiles = domains.filter { $0 != domain }.map { "\($0).swift" }
    return Target.target(
        name: swiftModuleName(for: domain),
        dependencies: [.target(name: "mink_\(domain)FFI")],
        path: "ffi",
        exclude: ["c"] + otherSwiftFiles,
        sources: ["\(domain).swift"],
        linkerSettings: rustLinkerSettings
    )
}

let domainDependencies: [Target.Dependency] = domains.map { domain in
    .target(name: swiftModuleName(for: domain))
}

let featureDependencies: [Target.Dependency] = domainDependencies + [
    .target(name: "MinkDesignSystem"),
    .target(name: "MinkShared"),
]
let shellDependencies: [Target.Dependency] = [
    .target(name: "MinkRuntime"),
    .target(name: "MinkDesignSystem"),
    .target(name: "MinkFeatures"),
    .target(name: "MinkShared"),
]
let appDependencies: [Target.Dependency] = domainDependencies + [
    .target(name: "MinkDesignSystem"),
    .target(name: "MinkFeatures"),
    .target(name: "MinkShell"),
]

let appTargets: [Target] = [
    .target(
        name: "MinkShared",
        path: "shared"
    ),
    .target(
        name: "MinkDesignSystem",
        path: "design-system",
        resources: [.process("resources")]
    ),
    .target(
        name: "MinkFeatures",
        dependencies: featureDependencies,
        path: "features",
        resources: [
            .copy("Resources/roslyn-language-server"),
            .copy("Resources/companion-tools"),
            .copy("Resources/netcoredbg"),
            .copy("Resources/hot-reload"),
        ]
    ),
    .target(
        name: "MinkShell",
        dependencies: shellDependencies,
        path: "shell"
    ),
    .executableTarget(
        name: "Mink",
        dependencies: appDependencies,
        path: "app",
        linkerSettings: rustLinkerSettings
    ),
    .target(
        name: "SnapshotMetrics",
        path: "Tests/MinkBackendTests/visual/metrics",
        // Snapshot comparisons scan millions of pixels per frame, even in debug builds.
        swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]
    ),
    .testTarget(
        name: "MinkBackendTests",
        dependencies: domainDependencies + [
            .target(name: "MinkDesignSystem"),
            .target(name: "MinkShared"),
            .target(name: "MinkFeatures"),
            .target(name: "MinkShell"),
            .target(name: "SnapshotMetrics"),
        ],
        path: "Tests/MinkBackendTests",
        exclude: ["visual/metrics", "visual/references", "visual/artifacts", "visual/specs"],
        linkerSettings: rustLinkerSettings
    ),
]

let allTargets: [Target] = domainCTargets + domainSwiftTargets + appTargets

let package = Package(
    name: "mink-native",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Mink", targets: ["Mink"]),
    ],
    targets: allTargets
)
