import AppKit
import RewindBridge
import RewindCore
import RewindIndex
import RewindIntelligence
import SwiftUI

@main
struct RewindMachineApp: App {
    @State private var player: PlayerController
    @State private var store: ClipStore
    @State private var exports: ExportQueue
    @State private var updater = SelfUpdater()
    @State private var live: LiveController
    @State private var ui: AppUI
    @State private var devices = LiveDeviceMonitor()
    @State private var keys: AIKeys
    @State private var index: IndexController
    @State private var assistant: Assistant
    @State private var agents: AgentAccess
    /// Every operation, by id. Menus run these; so will the Ask bar, Shortcuts and agents.
    @State private var actions: ActionRegistry

    init() {
        // Lets `swift run` behave like a normal app (dock icon, key window).
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate()
        TypingGuard.install()

        let player = PlayerController(), store = ClipStore(), exports = ExportQueue()
        let live = LiveController(), ui = AppUI(), index = IndexController()
        let actions = AppActions.makeRegistry(player: player, store: store, exports: exports, live: live, ui: ui, index: index,
                                              themes: ClipThemes())
        actions.confirmer = ActionConfirmer.shared
        let keys = AIKeys()
        _keys = State(initialValue: keys)
        let assistant = Assistant(actions: actions, player: player, store: store, index: index, keys: keys)
        _assistant = State(initialValue: assistant)
        RecipeActions.register(into: actions, assistant: assistant, book: RecipeBook(), player: player, store: store)
        // Claude and other agents (rewind mcp) and scripts (rewind run), over a local socket.
        let agents = AgentAccess(actions: actions)
        agents.start()
        _agents = State(initialValue: agents)
        // Shortcuts and Siri (AppIntents.swift) run the same actions.
        IntentBridge.actions = actions
        IntentBridge.store = store
        IntentBridge.assistant = assistant
        IntentBridge.ui = ui
        _player = State(initialValue: player)
        _store = State(initialValue: store)
        _exports = State(initialValue: exports)
        _live = State(initialValue: live)
        _ui = State(initialValue: ui)
        _actions = State(initialValue: actions)
        _index = State(initialValue: index)
    }

    var body: some Scene {
        WindowGroup("Rewind Machine") {
            ContentView()
                .modifier(UndoBridge())
                .environment(player)
                .environment(store)
                .environment(exports)
                .environment(updater)
                .environment(live)
                .environment(ui)
                .environment(devices)
                .environment(keys)
                .environment(actions)
                .environment(index)
                .environment(assistant)
                .frame(minWidth: 1040, minHeight: 680)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1440, height: 900)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands { ClipCommands(actions: actions, updater: updater, live: live, ui: ui, index: index, assistant: assistant) }

        Settings {
            SettingsView()
                .environment(keys)
                .environment(assistant)
                .environment(agents)
                .preferredColorScheme(.dark)
        }
    }
}

/// Every shortcut lives in a menu, so it is discoverable and works from anywhere.
/// Each item runs an action from the registry, the same code an assistant or agent uses.
struct ClipCommands: Commands {
    let actions: ActionRegistry
    let updater: SelfUpdater
    let live: LiveController
    let ui: AppUI
    let index: IndexController
    let assistant: Assistant

    private func item(_ title: String, _ id: String) -> some View {
        Button(title) { actions.run(id) }
    }

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates") { Task { await updater.check() } }
            Button("Update and Relaunch") { Task { await updater.update() } }
                .disabled(!updater.canUpdate)
        }
        CommandMenu("Playback") {
            item("Play / Pause", "playback.toggle").keyboardShortcut(.space, modifiers: [])
            Button("Reverse (J)") { actions.run("playback.shuttle", ["direction": -1]) }.keyboardShortcut("j", modifiers: [])
            Button("Stop (K)") { actions.run("playback.shuttle", ["direction": 0]) }.keyboardShortcut("k", modifiers: [])
            Button("Forward (L)") { actions.run("playback.shuttle", ["direction": 1]) }.keyboardShortcut("l", modifiers: [])
            Divider()
            Button("Previous Frame") { actions.run("playback.step", ["frames": -1]) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("Next Frame") { actions.run("playback.step", ["frames": 1]) }.keyboardShortcut(.rightArrow, modifiers: [])
            item("Rewind 5 Seconds", "playback.rewind").keyboardShortcut("r", modifiers: [])
        }
        CommandMenu("Live") {
            if live.isRecording {
                item("Stop Recording", "live.stop").keyboardShortcut("r", modifiers: [.command, .option])
            } else {
                Button("Go Live…") { ui.showLivePicker = true }.keyboardShortcut("r", modifiers: [.command, .option])
            }
            item("Jump to Live", "live.jump")
                .keyboardShortcut("l", modifiers: .shift)
                .disabled(!live.isActive)
            Divider()
            item("Clip Entire Buffer", "live.clipBuffer")
                .disabled(!live.isActive)
            item("Discard Buffer", "live.discard")
                .disabled(!live.isActive)
        }
        CommandMenu("Clip") {
            item("Mark In", "mark.in").keyboardShortcut("i", modifiers: [])
            item("Mark Out", "mark.out").keyboardShortcut("o", modifiers: [])
            item("Go to In", "mark.goToIn").keyboardShortcut("i", modifiers: .shift)
            item("Go to Out", "mark.goToOut").keyboardShortcut("o", modifiers: .shift)
            item("Play Marked Range", "mark.playRange").keyboardShortcut("/", modifiers: [])
            item("Clear Marks", "mark.clear").keyboardShortcut("x", modifiers: [])
            Divider()
            item("Make Clip", "clip.make").keyboardShortcut("c", modifiers: [])
            item("Update Selected Clip to Marks", "clip.updateToMarks").keyboardShortcut("u", modifiers: [])
            // With a clip open and its marks untouched, this exports that clip. Live clips
            // are always written straight to a file, so in live mode this is Make Clip.
            Button("Make Clip and Export") {
                actions.run(live.isActive && ui.showLive ? "clip.make" : "clip.makeAndExport")
            }
            .keyboardShortcut("e", modifiers: .command)
            item("Show Last Export in Finder", "export.revealLast").keyboardShortcut("r", modifiers: [.command, .shift])
        }
        CommandMenu("AI") {
            Button("Ask Rewind…") { ui.showAsk.toggle() }.keyboardShortcut("k", modifiers: .command)
            Button("Find Highlights") {
                // Through the Ask bar, so the person sees progress and what was made.
                ui.showAsk = true
                assistant.ask("find highlights")
            }
            .keyboardShortcut("h", modifiers: [.command, .shift])
            Button("Add Captions to Clip") {
                ui.showAsk = true
                assistant.ask("add captions")
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            Menu("Apply Theme") {
                ForEach(ClipTheme.builtIn) { theme in
                    Button(theme.name) { actions.run("theme.apply", ["theme": .string(theme.id)]) }
                }
            }
            Menu("Reframe Clip") {
                Button("Vertical 9:16 (Reels, Shorts, TikTok)") { ui.showAsk = true; assistant.ask("make it vertical") }
                Button("Square 1:1") { ui.showAsk = true; assistant.ask("make it square") }
                Button("Portrait 4:5") { ui.showAsk = true; assistant.ask("make it 4:5") }
                Divider()
                Button("Original Shape") { actions.run("reframe.clear") }
            }
            Button("Make Highlight Reel") {
                ui.showAsk = true
                assistant.ask("make a highlight reel")
            }
            Button("Make Cover Image") {
                ui.showAsk = true
                assistant.ask("make a cover")
            }
            Button("Add Title to Clip…") { ui.showAsk = true }
                .help("Type “title Big Win”, “lower third Jane Doe, CEO” or “add logo ~/logo.png” in the Ask bar.")
            Divider()
            if index.isRunning {
                item("Stop Analyzing", "index.cancel").keyboardShortcut("a", modifiers: [.command, .option])
            } else {
                item("Analyze Video", "index.build").keyboardShortcut("a", modifiers: [.command, .option])
            }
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
