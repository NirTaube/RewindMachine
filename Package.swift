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
    ],
    targets: [
        // Media engine: models, playback math, thumbnails, export. No UI imports.
        .target(name: "RewindCore"),
        // What's in a video: cuts, transcript, sounds, loudness, and search over them.
        // Apple frameworks only (Speech, SoundAnalysis), all on device.
        .target(name: "RewindIndex", dependencies: ["RewindCore"]),
        // SwiftUI app shell.
        .executableTarget(
            name: "RewindMachine",
            dependencies: ["RewindCore", "RewindIndex"],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                              "-Xlinker", infoPlist]),
            ]
        ),
        .testTarget(name: "RewindCoreTests", dependencies: ["RewindCore"]),
        .testTarget(name: "RewindIndexTests", dependencies: ["RewindIndex"]),
    ]
)
