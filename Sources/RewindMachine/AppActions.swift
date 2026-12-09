import AppKit
import RewindCore
import RewindIndex

/// The app's actions: the engine's (`CoreActions`) plus export, live mode and window
/// actions, with transport and marks following live mode the way the keys always have.
/// Menus call these, and so will the Ask bar, Shortcuts and outside agents.
@MainActor
enum AppActions {
    static func makeRegistry(player: PlayerController, store: ClipStore, exports: ExportQueue,
                             live: LiveController, ui: AppUI, index: IndexController,
                             themes: ClipThemes) -> ActionRegistry {
        let r = ActionRegistry()
        CoreActions.register(into: r, player: player, store: store)
        ThemeActions.register(into: r, player: player, store: store, themes: themes)
        IndexActions.register(into: r, player: player, store: store, index: index)
        registerLiveAware(r, player, store, exports, live, ui)
        registerExport(r, player, store, exports, themes)
        registerLive(r, store, exports, live, ui)
        return r
    }

    // MARK: Transport and marks, following live mode

    private static func registerLiveAware(_ r: ActionRegistry, _ player: PlayerController, _ store: ClipStore,
                                          _ exports: ExportQueue, _ live: LiveController, _ ui: AppUI) {
        let isLive: @MainActor () -> Bool = { live.isActive && ui.showLive }
        let liveVersions: [String: @MainActor (ActionArguments) async throws -> Void] = [
            "playback.toggle": { _ in live.togglePlay() },
            "playback.shuttle": { args in live.shuttle(Int(max(-1, min(1, try args.int("direction") ?? 0)))) },
            "playback.step": { args in live.step(Int(try args.int("frames") ?? 1)) },
            "playback.rewind": { args in live.rewind(seconds: try args.double("seconds") ?? 5) },
            "mark.in": { _ in live.markIn() },
            "mark.out": { _ in live.markOut() },
            "mark.clear": { _ in live.clearMarks() },
            "mark.goToIn": { _ in live.goToIn() },
            "mark.goToOut": { _ in live.goToOut() },
            "clip.make": { _ in
                guard live.makeClip(in: store, folder: ExportQueue.folder, mode: exports.mode) else {
                    throw ActionError.unavailable("Nothing to clip in the live buffer yet.")
                }
            },
        ]
        for (id, liveHandler) in liveVersions {
            guard let spec = r.spec(id), let fileHandler = r.handler(id) else { continue }
            r.register(spec) { args in
                if isLive() { try await liveHandler(args); return .object(["live": true]) }
                return try await fileHandler(args)
            }
        }
    }

    // MARK: Export

    private static func registerExport(_ r: ActionRegistry, _ player: PlayerController, _ store: ClipStore, _ exports: ExportQueue,
                                       _ themes: ClipThemes) {
        r.register(.init("export.reel", title: "Export Reel",
                         summary: "Join clips into one movie, in the order given (a highlight reel), each with its titles, captions and reframe, in the first clip's shape. Re-encodes.",
                         risk: .costly,
                         parameters: [.init("ids", .clipIDs, "The clips, in order. Omit for every clip starting with ★ (highlights), oldest first."),
                                      .init("name", .string, "The movie's name (default Reel)."),
                                      .init("theme", .string, "Restyle every clip's layers with this theme (optional).")])) { args in
            var clips: [Clip]
            if let ids = try args.clipIDs("ids") {
                clips = ids.compactMap { id in store.clips.first { $0.id == id } }
            } else {
                clips = store.clips.filter { $0.name.hasPrefix("★") }.reversed()
            }
            guard !clips.isEmpty else { throw ActionError.unavailable("No clips for a reel. Find highlights first, or name the clips.") }
            guard clips.count <= 100 else { throw ActionError.invalidArgument("ids", "at most 100 clips") }
            var theme: ClipTheme?
            if let key = try args.string("theme") {
                guard let t = themes.theme(key) else { throw ActionError.invalidArgument("theme", "no theme called \(key)") }
                theme = t
            }
            let name = try args.string("name").flatMap { $0.isEmpty ? nil : $0 } ?? "Reel"
            let url = try await exports.reel(clips, name: name, theme: theme)
            return ["path": .string(url.path), "clips": .int(Int64(clips.count))]
        }
        r.register(.init("export.clips", title: "Export Clips",
                         summary: "Write clips to ~/Movies/Rewind Machine. Fast copies frames losslessly; Exact re-encodes so the first frame is exact everywhere.",
                         risk: .costly,
                         parameters: [.init("ids", .clipIDs, "The clips. Omit for the clip being previewed."),
                                      .init("mode", .string, "fast or exact. Omit to use the toolbar setting.", choices: ["fast", "exact"])])) { args in
            if let mode = try args.string("mode") {
                guard let m = ExportMode(rawValue: mode) else { throw ActionError.invalidArgument("mode", "fast or exact") }
                exports.mode = m
            }
            let ids = try args.clipIDs("ids")
            let clips: [Clip]
            if let ids {
                clips = store.clips.filter { ids.contains($0.id) }
            } else if let previewed = player.previewedClip(in: store) {
                clips = [previewed]
            } else {
                clips = []
            }
            guard !clips.isEmpty else { throw ActionError.unavailable("No clips to export.") }
            for clip in clips { exports.export(clip, store: store) }
            return .object(["exporting": .array(clips.map { .string($0.id.uuidString) }), "folder": .string(ExportQueue.folder.path)])
        }
        r.register(.init("clip.makeAndExport", title: "Make Clip and Export",
                         summary: "Make a clip from the marks (or export the clip being previewed) and export it.", risk: .costly)) { _ in
            guard let clip = player.makeClip(in: store) ?? player.previewedClip(in: store) else {
                throw ActionError.unavailable("Nothing to clip: move the playhead or set In and Out.")
            }
            exports.export(clip, store: store)
            return CoreActions.clipJSON(clip, player)
        }
        r.register(.init("export.revealLast", title: "Show Last Export in Finder", summary: "Reveal the newest exported file.", risk: .read)) { _ in
            guard let url = exports.lastExported else { throw ActionError.unavailable("Nothing has been exported yet.") }
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return .string(url.path)
        }
    }

    // MARK: Live

    private static func registerLive(_ r: ActionRegistry, _ store: ClipStore, _ exports: ExportQueue,
                                     _ live: LiveController, _ ui: AppUI) {
        r.register(.init("live.jump", title: "Jump to Live", summary: "Show the live buffer and go to its live edge.", risk: .reversible)) { _ in
            guard live.isActive else { throw ActionError.unavailable("Not recording.") }
            ui.showLive = true
            live.goLive()
            return .bool(true)
        }
        r.register(.init("live.clipBuffer", title: "Clip Entire Buffer", summary: "Save everything in the live buffer as one clip.", risk: .costly)) { _ in
            guard live.isActive, live.clipEntireBuffer(in: store, folder: ExportQueue.folder, mode: exports.mode) else {
                throw ActionError.unavailable("Nothing in the live buffer.")
            }
            return .bool(true)
        }
        r.register(.init("live.stop", title: "Stop Recording", summary: "Stop live recording; the buffer stays.", risk: .reversible)) { _ in
            await live.stop()
            return .bool(true)
        }
        r.register(.init("live.discard", title: "Discard Buffer", summary: "Throw away the live buffer's recording.", risk: .destructive)) { _ in
            live.discard()
            return .bool(true)
        }
    }
}

/// Asks the person before an outward or destructive action that an assistant, Shortcut
/// or agent started. The alert names who asked and exactly what will happen.
@MainActor
final class ActionConfirmer: ActionConfirming {
    static let shared = ActionConfirmer()

    func confirm(_ spec: ActionSpec, arguments: ActionArguments, caller: Caller) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = spec.risk == .destructive ? .critical : .warning
        alert.messageText = "\(caller) wants to: \(spec.title)"
        var info = spec.summary
        if !arguments.values.isEmpty {
            let lines = arguments.values.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.jsonText)" }
            info += "\n\n" + lines.joined(separator: "\n")
        }
        alert.informativeText = info
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Don't Allow")
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }
}
