// swift-tools-version: 6.2
import Foundation
import PackageDescription

/// Support/Info.plist holds the camera and microphone usage strings. Linking it into the
/// executable lets live recording ask for those permissions from a plain `swift run` build.
let infoPlist = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appending(path: "Support/Info.plist").path

let package = Package(
    name: "RewindMachine",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "RewindMachine", targets: ["RewindMachine"]),
        // Agents and scripts drive the running app through this: `rewind mcp`, `rewind run`.
        .executable(name: "rewind", targets: ["rewind"]),
    ],
    targets: [
        // Media engine: models, playback math, thumbnails, export. No UI imports.
        .target(name: "RewindCore"),
        // What's in a video: cuts, transcript, sounds, loudness, and search over them.
        // Apple frameworks only (Speech, SoundAnalysis), all on device.
        .target(name: "RewindIndex", dependencies: ["RewindCore"]),
        // The Ask bar's planners: instant commands, Apple's on-device model, and Claude
        // through the person's own key when they turn cloud models on.
        .target(name: "RewindIntelligence", dependencies: ["RewindCore", "RewindIndex"]),
        // The local socket between the app and the `rewind` helper, and MCP over stdio.
        .target(name: "RewindBridge", dependencies: ["RewindCore"]),
        .executableTarget(name: "rewind", dependencies: ["RewindBridge", "RewindCore"]),
        // SwiftUI app shell.
        .executableTarget(
            name: "RewindMachine",
            dependencies: ["RewindCore", "RewindIndex", "RewindIntelligence", "RewindBridge"],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                              "-Xlinker", infoPlist]),
            ]
        ),
        .testTarget(name: "RewindCoreTests", dependencies: ["RewindCore"]),
        .testTarget(name: "RewindIndexTests", dependencies: ["RewindIndex"]),
        .testTarget(name: "RewindIntelligenceTests", dependencies: ["RewindIntelligence"]),
        .testTarget(name: "RewindBridgeTests", dependencies: ["RewindBridge"]),
    ]
)
