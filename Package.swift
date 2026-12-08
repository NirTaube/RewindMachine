// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RewindMachine",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "RewindMachine", targets: ["RewindMachine"]),
    ],
    targets: [
        // Media engine: models, playback math, thumbnails, export. No UI imports.
        .target(name: "RewindCore"),
        // SwiftUI app shell.
        .executableTarget(name: "RewindMachine", dependencies: ["RewindCore"]),
        .testTarget(name: "RewindCoreTests", dependencies: ["RewindCore"]),
    ]
)
