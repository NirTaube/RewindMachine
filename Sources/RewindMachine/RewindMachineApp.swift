import AppKit
import RewindCore
import SwiftUI

@main
struct RewindMachineApp: App {
    @State private var player = PlayerController()
    @State private var store = ClipStore()
    @State private var exports = ExportQueue()

    init() {
        // Lets `swift run` behave like a normal app (dock icon, key window).
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate()
    }

    var body: some Scene {
        WindowGroup("Rewind Machine") {
            ContentView()
                .environment(player)
                .environment(store)
                .environment(exports)
                .frame(minWidth: 960, minHeight: 600)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands { ClipCommands(player: player, store: store, exports: exports) }
    }
}

/// Every shortcut lives in a menu, so it is discoverable and works from anywhere.
struct ClipCommands: Commands {
    let player: PlayerController
    let store: ClipStore
    let exports: ExportQueue

    var body: some Commands {
        CommandMenu("Playback") {
            Button("Play / Pause") { player.togglePlay() }.keyboardShortcut(.space, modifiers: [])
            Button("Reverse (J)") { player.shuttle(-1) }.keyboardShortcut("j", modifiers: [])
            Button("Stop (K)") { player.shuttle(0) }.keyboardShortcut("k", modifiers: [])
            Button("Forward (L)") { player.shuttle(1) }.keyboardShortcut("l", modifiers: [])
            Divider()
            Button("Previous Frame") { player.step(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("Next Frame") { player.step(1) }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("Rewind 5 Seconds") { player.rewind() }.keyboardShortcut("r", modifiers: [])
        }
        CommandMenu("Clip") {
            Button("Mark In") { player.markIn() }.keyboardShortcut("i", modifiers: [])
            Button("Mark Out") { player.markOut() }.keyboardShortcut("o", modifiers: [])
            Button("Make Clip") { makeClip() }.keyboardShortcut("c", modifiers: [])
            Button("Make Clip and Export") {
                if let clip = makeClip() { exports.export(clip, store: store) }
            }
            .keyboardShortcut("e", modifiers: .command)
        }
    }

    @discardableResult
    private func makeClip() -> Clip? {
        guard let source = player.source else { return nil }
        let range = player.markedRange
        guard range.duration > .zero else { return nil }
        return store.add(source: source, inPoint: range.start, outPoint: range.end)
    }
}
