// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "tapward-spike",
    platforms: [.macOS(.v13)],
    targets: [
        // Pure logic (no macOS frameworks), so it can be unit tested.
        .target(name: "SpikeCore"),
        // The command-line tool: event tap, AX watcher, fake-agent poster.
        .executableTarget(
            name: "tapward-spike",
            dependencies: ["SpikeCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
            ]
        ),
        .testTarget(name: "SpikeCoreTests", dependencies: ["SpikeCore"]),
    ]
)
