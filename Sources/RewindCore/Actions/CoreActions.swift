import CoreMedia
import Foundation

/// The engine's actions: playback, marks, clips and sources. The app adds export, live
/// mode and window actions on top, and may replace some of these.
@MainActor
public enum CoreActions {
    public static func register(into registry: ActionRegistry, player: PlayerController, store: ClipStore) {
        registerPlayback(registry, player)
        registerMarks(registry, player)
        registerClips(registry, player, store)
        registerSources(registry, player, store)
        LayerActions.register(into: registry, player: player, store: store)
    }

    /// Where `TimeRef`s are resolved: the open file and the player's marks.
    public static func timeContext(_ player: PlayerController) -> TimeContext {
        TimeContext(playhead: player.currentTime, inPoint: player.inPoint, outPoint: player.outPoint,
                    duration: player.duration, fps: player.fps)
    }

    public static func requireSource(_ player: PlayerController) throws {
        guard player.source != nil else { throw ActionError.unavailable("No video is open.") }
    }

    public static func resolve(_ ref: TimeRef, _ player: PlayerController) throws -> CMTime {
        do { return try TimeResolver.resolve(ref, in: timeContext(player)) } catch let e as TimeResolveError {
            throw ActionError.invalidArgument("time", e.description)
        }
    }

    // MARK: Playback

    private static func registerPlayback(_ r: ActionRegistry, _ player: PlayerController) {
        r.register(.init("playback.toggle", title: "Play / Pause", summary: "Play or pause the open video.", risk: .reversible)) { _ in
            try requireSource(player); player.togglePlay(); return state(player)
        }
        r.register(.init("playback.play", title: "Play", summary: "Start playing.", risk: .reversible)) { _ in
            try requireSource(player); if !player.isPlaying { player.togglePlay() }; return state(player)
        }
        r.register(.init("playback.pause", title: "Pause", summary: "Pause playback.", risk: .reversible)) { _ in
            player.player.pause(); return state(player)
        }
        r.register(.init("playback.shuttle", title: "Shuttle", summary: "J/K/L shuttle: -1 reverse (doubles each time), 0 stop, 1 forward (doubles each time).",
                         risk: .reversible, parameters: [.init("direction", .integer, "-1, 0 or 1.", required: true)])) { args in
            try requireSource(player)
            let d = try args.int("direction") ?? 0
            player.shuttle(Int(max(-1, min(1, d))))
            return state(player)
        }
        r.register(.init("playback.step", title: "Step Frames", summary: "Pause and move by a number of frames (negative goes back).",
                         risk: .reversible, parameters: [.init("frames", .integer, "Frames to move, default 1.")])) { args in
            try requireSource(player)
            player.step(Int(try args.int("frames") ?? 1))
            return state(player)
        }
        r.register(.init("playback.seek", title: "Go to Time", summary: "Move the playhead to an exact frame.",
                         risk: .reversible, parameters: [.init("to", .time, "Where to go.", required: true)])) { args in
            try requireSource(player)
            player.seekExact(try resolve(try args.time("to")!, player))
            return state(player)
        }
        r.register(.init("playback.rewind", title: "Rewind", summary: "Jump back a few seconds and keep playing (instant replay).",
                         risk: .reversible, parameters: [.init("seconds", .number, "How far back, default 5.")])) { args in
            try requireSource(player)
            let seconds = try args.double("seconds") ?? 5
            guard seconds > 0, seconds <= 3600 else { throw ActionError.invalidArgument("seconds", "between 0 and 3600") }
            player.rewind(seconds: seconds)
            return state(player)
        }
        r.register(.init("playback.loop", title: "Loop Selection", summary: "Turn looping of the In to Out range on or off.",
                         risk: .reversible, parameters: [.init("on", .boolean, "Omit to toggle.")])) { args in
            let on = try args.bool("on") ?? !player.isLooping
            if on != player.isLooping { player.toggleLoop() }
            return state(player)
        }
        r.register(.init("playback.speed", title: "Playback Speed", summary: "Set the speed Play uses.",
                         risk: .reversible, parameters: [.init("rate", .number, "One of 0.5, 1, 1.5, 2. Omit to cycle.")])) { args in
            if let rate = try args.double("rate") {
                guard PlayerController.speeds.contains(Float(rate)) else {
                    throw ActionError.invalidArgument("rate", "must be 0.5, 1, 1.5 or 2")
                }
                var guardCount = 0
                while player.speed != Float(rate), guardCount < PlayerController.speeds.count { player.cycleSpeed(); guardCount += 1 }
            } else {
                player.cycleSpeed()
            }
            return state(player)
        }
        r.register(.init("playback.mute", title: "Mute", summary: "Mute or unmute.", risk: .reversible,
                         parameters: [.init("on", .boolean, "Omit to toggle.")])) { args in
            let on = try args.bool("on") ?? !player.isMuted
            if on != player.isMuted { player.toggleMute() }
            return state(player)
        }
        r.register(.init("state.get", title: "Current State", summary: "The open video, playhead, marks, speed and looping.", risk: .read)) { _ in
            state(player)
        }
    }

    // MARK: Marks

    private static func registerMarks(_ r: ActionRegistry, _ player: PlayerController) {
        r.register(.init("mark.in", title: "Mark In", summary: "Set In at the playhead, or at a given time.",
                         risk: .reversible, parameters: [.init("at", .time, "Omit for the playhead.")])) { args in
            try requireSource(player)
            if let at = try args.time("at") { player.setIn(try resolve(at, player)) } else { player.markIn() }
            return state(player)
        }
        r.register(.init("mark.out", title: "Mark Out", summary: "Set Out at the playhead, or at a given time.",
                         risk: .reversible, parameters: [.init("at", .time, "Omit for the playhead.")])) { args in
            try requireSource(player)
            if let at = try args.time("at") { player.setOut(try resolve(at, player)) } else { player.markOut() }
            return state(player)
        }
        r.register(.init("mark.set", title: "Set Selection", summary: "Set In and Out together.", risk: .reversible,
                         parameters: [.init("in", .time, "Start.", required: true), .init("out", .time, "End.", required: true)])) { args in
            try requireSource(player)
            let start = try resolve(try args.time("in")!, player)
            let end = try resolve(try args.time("out")!, player)
            guard end > start else { throw ActionError.invalidArgument("out", "must be after in") }
            player.inPoint = nil
            player.outPoint = nil
            player.setOut(end)
            player.setIn(start)
            return state(player)
        }
        r.register(.init("mark.clear", title: "Clear Marks", summary: "Remove In and Out.", risk: .reversible)) { _ in
            player.clearMarks(); return state(player)
        }
        r.register(.init("mark.goToIn", title: "Go to In", summary: "Move the playhead to In.", risk: .reversible)) { _ in
            player.goToIn(); return state(player)
        }
        r.register(.init("mark.goToOut", title: "Go to Out", summary: "Move the playhead to Out.", risk: .reversible)) { _ in
            player.goToOut(); return state(player)
        }
        r.register(.init("mark.playRange", title: "Play Marked Range", summary: "Play just In to Out.", risk: .reversible)) { _ in
            try requireSource(player); player.playMarkedRange(); return state(player)
        }
    }

    // MARK: Clips

    private static func registerClips(_ r: ActionRegistry, _ player: PlayerController, _ store: ClipStore) {
        r.register(.init("clip.make", title: "Make Clip",
                         summary: "Make a clip. With in and out, clips that range; otherwise the marks, or the last 10 seconds with no marks.",
                         risk: .reversible,
                         parameters: [.init("in", .time, "Start (optional)."), .init("out", .time, "End (optional)."),
                                      .init("name", .string, "Name (optional).")])) { args in
            try requireSource(player)
            let clip: Clip
            if args.has("in") || args.has("out") {
                guard let source = player.source else { throw ActionError.unavailable("No video is open.") }
                let start = try resolve(try args.time("in") ?? .inPoint, player)
                let end = try resolve(try args.time("out") ?? .outPoint, player)
                guard end - start >= player.frameDuration else {
                    throw ActionError.invalidArgument("out", "must be at least one frame after in")
                }
                clip = store.add(source: source, inPoint: start, outPoint: end)
            } else {
                guard let made = player.makeClip(in: store) else {
                    throw ActionError.unavailable("Nothing to clip: move the playhead or set In and Out.")
                }
                clip = made
            }
            if let name = try args.string("name"), !name.trimmingCharacters(in: .whitespaces).isEmpty {
                store.rename(clip.id, to: name)
            }
            return clipJSON(store.clips.first { $0.id == clip.id } ?? clip, player)
        }
        r.register(.init("clip.list", title: "List Clips", summary: "Every clip, newest first.", risk: .read)) { _ in
            .array(store.clips.map { clipJSON($0, player) })
        }
        r.register(.init("clip.rename", title: "Rename Clip", summary: "Give a clip a new name.", risk: .reversible,
                         parameters: [.init("id", .clipID, "The clip.", required: true), .init("name", .string, "New name.", required: true)])) { args in
            let id = try args.clipID("id")!
            let name = try args.requireString("name").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 200 else { throw ActionError.invalidArgument("name", "1 to 200 characters") }
            guard store.clips.contains(where: { $0.id == id }) else { throw ActionError.invalidArgument("id", "no such clip") }
            store.rename(id, to: name)
            return clipJSON(store.clips.first { $0.id == id }!, player)
        }
        r.register(.init("clip.trim", title: "Trim Clip", summary: "Change a clip's In and/or Out.", risk: .reversible,
                         parameters: [.init("id", .clipID, "The clip.", required: true),
                                      .init("in", .time, "New start (optional)."), .init("out", .time, "New end (optional).")])) { args in
            let id = try args.clipID("id")!
            guard let clip = store.clips.first(where: { $0.id == id }) else { throw ActionError.invalidArgument("id", "no such clip") }
            // Times like "in+12f" are relative to the clip, not the player's marks.
            var ctx = timeContext(player)
            ctx.inPoint = clip.inPoint
            ctx.outPoint = clip.outPoint
            if player.source?.url != clip.source.url { ctx.duration = .zero }
            func resolveInClip(_ ref: TimeRef) throws -> CMTime {
                do { return try TimeResolver.resolve(ref, in: ctx) } catch let e as TimeResolveError {
                    throw ActionError.invalidArgument("time", e.description)
                }
            }
            let newIn = try args.time("in").map(resolveInClip)
            let newOut = try args.time("out").map(resolveInClip)
            let saved = store.retime(id, inPoint: newIn, outPoint: newOut, duration: ctx.duration, frame: player.frameDuration)
            return saved.map { clipJSON($0, player) } ?? .null
        }
        r.register(.init("clip.delete", title: "Delete Clips", summary: "Remove clips from the list (undo brings them back; exported files stay).",
                         risk: .reversible, parameters: [.init("ids", .clipIDs, "The clips.", required: true)])) { args in
            let ids = Set(try args.clipIDs("ids") ?? [])
            let found = store.clips.filter { ids.contains($0.id) }.count
            store.remove(ids)
            return .object(["deleted": .int(Int64(found))])
        }
        r.register(.init("clip.preview", title: "Preview Clip", summary: "Play a clip in place.", risk: .reversible,
                         parameters: [.init("id", .clipID, "The clip.", required: true)])) { args in
            let id = try args.clipID("id")!
            guard let clip = store.clips.first(where: { $0.id == id }) else { throw ActionError.invalidArgument("id", "no such clip") }
            try await player.preview(clip)
            return state(player)
        }
        r.register(.init("clip.updateToMarks", title: "Update Clip to Marks", summary: "Save the current marks onto the clip being previewed.",
                         risk: .reversible)) { _ in
            guard let clip = player.retrimPreviewedClip(in: store) else {
                throw ActionError.unavailable("Open a clip and move its marks first.")
            }
            return clipJSON(clip, player)
        }
    }

    // MARK: Sources

    private static func registerSources(_ r: ActionRegistry, _ player: PlayerController, _ store: ClipStore) {
        r.register(.init("source.open", title: "Open Video", summary: "Open a video file by path.", risk: .reversible,
                         parameters: [.init("path", .string, "Absolute path or file URL.", required: true)])) { args in
            let text = try args.requireString("path")
            let url = text.hasPrefix("file://") ? URL(string: text) : URL(fileURLWithPath: (text as NSString).expandingTildeInPath)
            guard let url, url.isFileURL, FileManager.default.isReadableFile(atPath: url.path) else {
                throw ActionError.invalidArgument("path", "no readable file there")
            }
            try await player.load(url)
            return state(player)
        }
        r.register(.init("source.list", title: "List Videos", summary: "Videos that have clips.", risk: .read)) { _ in
            var seen: [String: Int] = [:]
            for clip in store.clips { seen[clip.source.url.path, default: 0] += 1 }
            return .array(seen.sorted { $0.key < $1.key }.map { JSONValue.object(["path": .string($0.key), "clips": .int(Int64($0.value))]) })
        }
    }

    // MARK: JSON

    public static func state(_ player: PlayerController) -> JSONValue {
        let fps = player.fps
        func tc(_ t: CMTime?) -> JSONValue {
            guard let t else { return .null }
            return .string(Timecode.editable(t, fps: fps))
        }
        var o: [String: JSONValue] = [:]
        o["source"] = player.source.map { JSONValue.string($0.url.path) } ?? .null
        o["duration"] = player.source == nil ? .null : tc(player.duration)
        o["fps"] = .double(fps)
        o["playhead"] = tc(player.currentTime)
        o["in"] = tc(player.inPoint)
        o["out"] = tc(player.outPoint)
        o["playing"] = .bool(player.isPlaying)
        o["looping"] = .bool(player.isLooping)
        o["speed"] = .double(Double(player.speed))
        o["muted"] = .bool(player.isMuted)
        o["previewedClip"] = player.previewedClipID.map { JSONValue.string($0.uuidString) } ?? .null
        return .object(o)
    }

    public static func clipJSON(_ clip: Clip, _ player: PlayerController) -> JSONValue {
        let fps = player.fps
        var o: [String: JSONValue] = [:]
        o["id"] = .string(clip.id.uuidString)
        o["name"] = .string(clip.name)
        o["source"] = .string(clip.source.url.path)
        o["in"] = .string(Timecode.editable(clip.inPoint, fps: fps))
        o["out"] = .string(Timecode.editable(clip.outPoint, fps: fps))
        o["duration"] = .string(Timecode.duration(clip.duration))
        o["exported"] = clip.exportedURL.map { JSONValue.string($0.path) } ?? .null
        if !clip.layers.isEmpty { o["layers"] = .array(clip.layers.map { JSONValue.string($0.kind) }) }
        if let theme = clip.theme { o["theme"] = .string(theme.name) }
        if let reframe = clip.reframe { o["aspect"] = .string(reframe.aspect.rawValue) }
        return .object(o)
    }
}
