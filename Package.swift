// swift-tools-version:5.9
import PackageDescription

// WOSM for macOS — native port of WPF-OpenStreetmap-Editor.
// Deployment target is macOS 10.13 (High Sierra); see docs/PORTING.md.
// Do not use async/await, Combine or SwiftUI: they require newer runtimes.

let package = Package(
    name: "WOSM",
    platforms: [
        .macOS(.v10_13),
    ],
    products: [
        .executable(name: "WOSM", targets: ["WOSMApp"]),
        .library(name: "WOSMCore", targets: ["WOSMCore"]),
        .library(name: "WOSMNative", targets: ["WOSMNative"]),
    ],
    targets: [
        .target(
            name: "WOSMNative",
            path: "Sources/WOSMNative",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ImageIO"),
                .linkedFramework("CoreServices"),
                .linkedFramework("Security"),
                .linkedFramework("AppKit"),
                .linkedLibrary("z"),
                .linkedLibrary("iconv"),
            ]
        ),
        .target(
            name: "WOSMCore",
            dependencies: ["WOSMNative"],
            path: "Sources/WOSMCore",
            resources: [
                .copy("Resources"),
            ]
        ),
        .executableTarget(
            name: "WOSMApp",
            dependencies: ["WOSMCore", "WOSMNative"],
            path: "Sources/WOSMApp"
        ),
        .testTarget(
            name: "WOSMCoreTests",
            dependencies: ["WOSMCore", "WOSMNative"],
            path: "Tests/WOSMCoreTests"
        ),
    ]
)
