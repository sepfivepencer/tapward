// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "tapward",
    platforms: [.macOS(.v14)],
    targets: [
        // Pure logic, no macOS frameworks beyond Foundation: event model, log parsers,
        // redaction, risk rules, attribution, the local record. Unit tested.
        .target(name: "TapwardCore"),
        // The Mac sensors: listen-only event tap, accessibility watcher, process names,
        // and the engine that ties them to the log sources.
        .target(
            name: "TapwardMac",
            dependencies: ["TapwardCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
            ]
        ),
        // The app: one window for every agent, plus a menu bar item.
        .executableTarget(
            name: "Tapward",
            dependencies: ["TapwardCore", "TapwardMac"],
            linkerSettings: [.linkedFramework("SwiftUI")]
        ),
        .testTarget(name: "TapwardCoreTests", dependencies: ["TapwardCore"]),
    ]
)
