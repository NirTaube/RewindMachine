import AppKit
import RewindCore
import SwiftUI

@main
struct RewindMachineApp: App {
    @State private var player = PlayerController()
    @State private var store = ClipStore()
    @State private var exports = ExportQueue()
    @State private var updater = SelfUpdater()

    init() {
        // Lets `swift run` behave like a normal app (dock icon, key window).
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate()
        TypingGuard.install()
    }

    var body: some Scene {
        WindowGroup("Rewind Machine") {
            ContentView()
                .modifier(UndoBridge())
                .environment(player)
                .environment(store)
                .environment(exports)
                .environment(updater)
                .frame(minWidth: 1040, minHeight: 680)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1440, height: 900)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands { ClipCommands(player: player, store: store, exports: exports, updater: updater) }
    }
}

/// Every shortcut lives in a menu, so it is discoverable and works from anywhere.
struct ClipCommands: Commands {
    let player: PlayerController
    let store: ClipStore
    let exports: ExportQueue
    let updater: SelfUpdater

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates") { Task { await updater.check() } }
            Button("Update and Relaunch") { Task { await updater.update() } }
                .disabled(!updater.canUpdate)
        }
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
            Button("Go to In") { player.goToIn() }.keyboardShortcut("i", modifiers: .shift)
            Button("Go to Out") { player.goToOut() }.keyboardShortcut("o", modifiers: .shift)
            Button("Play Marked Range") { player.playMarkedRange() }.keyboardShortcut("/", modifiers: [])
            Button("Clear Marks") { player.clearMarks() }.keyboardShortcut("x", modifiers: [])
            Divider()
            Button("Make Clip") { player.makeClip(in: store) }.keyboardShortcut("c", modifiers: [])
            Button("Update Selected Clip to Marks") { player.retrimPreviewedClip(in: store) }
                .keyboardShortcut("u", modifiers: [])
            // With a clip open and its marks untouched, this exports that clip.
            Button("Make Clip and Export") {
                if let clip = player.makeClip(in: store) ?? player.previewedClip(in: store) {
                    exports.export(clip, store: store)
                }
            }
            .keyboardShortcut("e", modifiers: .command)
            Button("Show Last Export in Finder") {
                if let url = exports.lastExported { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
        }
    }
}

/// Hands the window's undo manager to the clip store, so ⌘Z brings back deleted clips.
private struct UndoBridge: ViewModifier {
    @Environment(\.undoManager) private var undoManager
    @Environment(ClipStore.self) private var store

    func body(content: Content) -> some View {
        content.task(id: undoManager.map(ObjectIdentifier.init)) { store.undoManager = undoManager }
    }
}

/// Single-key shortcuts (C, I, O, Space, arrows…) are menu key equivalents, which AppKit
/// offers to the menu bar before the focused text field. While a text field is being
/// edited, send plain keys straight to it so renaming a clip doesn't make clips.
enum TypingGuard {
    @MainActor static func install() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let handled = MainActor.assumeIsolated {
                guard event.modifierFlags.intersection([.command, .control]).isEmpty,
                      let window = event.window,
                      let editor = window.firstResponder as? NSText, editor.isEditable
                else { return false }
                editor.keyDown(with: event)
                // Return, Enter or Escape finishes the edit and gives the keys back to the app.
                if [36, 76, 53].contains(event.keyCode) { window.makeFirstResponder(nil) }
                return true
            }
            return handled ? nil : event
        }
    }
}
