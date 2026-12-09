import CoreMedia
import Foundation
import RewindCore

/// Actions over the media index: analyze, read the transcript, search, and clip what a
/// search finds. These are what the Ask bar and outside agents use to "see" a video.
@MainActor
public enum IndexActions {
    public static func register(into r: ActionRegistry, player: PlayerController, store: ClipStore, index: IndexController) {
        func current() throws -> MediaIndex {
            try CoreActions.requireSource(player)
            guard let i = index.index else {
                throw ActionError.unavailable("This video hasn't been analyzed yet. Run index.build first.")
            }
            return i
        }

        r.register(.init("index.build", title: "Analyze Video",
                         summary: "Analyze the open video on this Mac: shot cuts, a transcript with word timings, and sounds like laughter, applause and cheering.",
                         risk: .costly,
                         parameters: [.init("parts", .string, "\"all\" (default) or a comma list of shots, speech, sounds."),
                                      .init("wait", .boolean, "Wait until it finishes (default false: start it and return)."),
                                      .init("force", .boolean, "Analyze again even if already done.")])) { args in
            try CoreActions.requireSource(player)
            let partsText = try args.string("parts") ?? "all"
            guard let parts = IndexParts(text: partsText) else {
                throw ActionError.invalidArgument("parts", "use all, shots, speech or sounds")
            }
            let force = try args.bool("force") ?? false
            let duration = player.duration
            if try args.bool("wait") ?? false {
                try await index.build(parts, duration: duration, force: force)
            } else {
                Task { try? await index.build(parts, duration: duration, force: force) }
                await Task.yield()
            }
            return status(index)
        }
        r.register(.init("index.status", title: "Analysis Status", summary: "What has been analyzed for the open video, and what is running.", risk: .read)) { _ in
            status(index)
        }
        r.register(.init("index.cancel", title: "Stop Analyzing", summary: "Stop the analysis that is running.", risk: .reversible)) { _ in
            index.cancel()
            return status(index)
        }
        r.register(.init("index.transcript", title: "Transcript", summary: "What is said, as timestamped sentences.",
                         risk: .read, parameters: [.init("from", .time, "Start (optional)."), .init("to", .time, "End (optional).")])) { args in
            let i = try current()
            guard i.words != nil else { throw ActionError.unavailable("No transcript yet. Run index.build with parts speech.") }
            let from = try args.time("from").map { try CoreActions.resolve($0, player) }
            let to = try args.time("to").map { try CoreActions.resolve($0, player) }
            return .string(IndexSearch.transcript(i, from: from, to: to))
        }
        r.register(.init("index.search", title: "Find Moments",
                         summary: "Find moments by what is said (exact phrases or keywords) or heard (laughter, applause, cheering, music…).",
                         risk: .read, parameters: [.init("query", .string, "What to look for.", required: true),
                                                   .init("limit", .integer, "Most results, default 10.")])) { args in
            let i = try current()
            let query = try args.requireString("query")
            let limit = Int(min(50, max(1, try args.int("limit") ?? 10)))
            let fps = player.fps
            return .array(IndexSearch.search(query, in: i, limit: limit).map { momentJSON($0, i, fps) })
        }
        r.register(.init("index.sounds", title: "Sounds", summary: "Every sound event found (laughter, applause, cheering, music…), optionally one kind.",
                         risk: .read, parameters: [.init("label", .string, "Only this kind (optional).")])) { args in
            let i = try current()
            guard let sounds = i.sounds else { throw ActionError.unavailable("No sounds yet. Run index.build with parts sounds.") }
            let label = try args.string("label")?.lowercased()
            let fps = player.fps
            return .array(sounds.filter { label == nil || $0.label.contains(label!) }.prefix(500).map { e -> JSONValue in
                .object([
                    "label": .string(e.displayName),
                    "start": .string(Timecode.editable(e.start.time, fps: fps)),
                    "end": .string(Timecode.editable(e.end.time, fps: fps)),
                    "confidence": .double((e.confidence * 100).rounded() / 100),
                ])
            })
        }
        r.register(.init("index.shots", title: "Shot Cuts", summary: "Times of every hard cut.", risk: .read)) { _ in
            let i = try current()
            guard let shots = i.shots else { throw ActionError.unavailable("No cuts yet. Run index.build with parts shots.") }
            let fps = player.fps
            return .array(shots.prefix(2000).map { JSONValue.string(Timecode.editable($0.time, fps: fps)) })
        }
        r.register(.init("index.clipMatches", title: "Clip What Matches",
                         summary: "Search, then make a clip of each of the best matches, with natural edges (whole sentences, starting on a cut, a lead-in before a reaction).",
                         risk: .reversible,
                         parameters: [.init("query", .string, "What to clip.", required: true),
                                      .init("limit", .integer, "Most clips, default 3."),
                                      .init("maxSeconds", .number, "Longest clip in seconds (optional).")])) { args in
            let i = try current()
            guard let source = player.source else { throw ActionError.unavailable("No video is open.") }
            let query = try args.requireString("query")
            let limit = Int(min(20, max(1, try args.int("limit") ?? 3)))
            let maxSeconds = try args.double("maxSeconds")
            let moments = IndexSearch.search(query, in: i, limit: limit)
            guard !moments.isEmpty else { throw ActionError.unavailable("Nothing matched \"\(query)\".") }
            var made: [JSONValue] = []
            for m in moments.sorted(by: { $0.start < $1.start }) {
                var range = IndexSearch.clipRange(for: m, in: i)
                if let maxSeconds, maxSeconds > 0, range.duration.seconds > maxSeconds {
                    range = CMTimeRange(start: range.start, duration: CMTime(seconds: maxSeconds, preferredTimescale: 600))
                }
                guard range.duration >= player.frameDuration else { continue }
                let clip = store.add(source: source, inPoint: range.start, outPoint: range.end)
                store.rename(clip.id, to: title(for: m))
                made.append(CoreActions.clipJSON(store.clips.first { $0.id == clip.id } ?? clip, player))
            }
            return .array(made)
        }
        registerHighlights(r, player: player, store: store, index: index)

        r.register(.init("captions.add", title: "Add Captions",
                         summary: "Caption a clip from the transcript (burned in on export, plus a .srt beside it). Replaces its captions. Analyzes the video first if needed.",
                         risk: .costly,
                         parameters: [.init("style", .string, "classic (default), bold or karaoke.",
                                            choices: Layer.CaptionStyle.allCases.map(\.rawValue)),
                                      .init("clip", .clipID, "The clip (default: the one being previewed, else the newest).")])) { args in
            var clip = try LayerActions.target(args, player, store)
            let raw = try args.string("style") ?? "classic"
            guard let style = Layer.CaptionStyle(rawValue: raw) else {
                throw ActionError.invalidArgument("style", "classic, bold or karaoke")
            }
            if index.index?.words == nil {
                guard player.source?.url == clip.source.url else {
                    throw ActionError.unavailable("Open the clip's video and analyze it first, so there is a transcript.")
                }
                try await index.build(.speech, duration: player.duration)
            }
            guard let words = index.index?.words, player.source?.url == clip.source.url else {
                throw ActionError.unavailable("No transcript for this clip's video yet.")
            }
            let cues = Captions.cues(words, in: clip.timeRange)
            guard !cues.isEmpty else { throw ActionError.unavailable("Nobody speaks in this clip.") }
            clip.layers.removeAll { $0.kind == "captions" }
            clip.layers.append(Layer(.captions(cues, style: style)))
            store.setLayers(clip.id, clip.layers, actionName: "Add Captions")
            return LayerActions.json(clip.layers.last!, clip, player.fps)
        }
    }

    // MARK: Highlights

    private static func registerHighlights(_ r: ActionRegistry, player: PlayerController, store: ClipStore, index: IndexController) {
        let params: [ParameterSpec] = [
            .init("preset", .string, "What kind of video (default auto).", choices: HighlightPreset.allCases.map(\.rawValue)),
            .init("count", .integer, "How many, default 5."),
            .init("totalSeconds", .number, "Instead of count: about this many seconds in all (\"give me 60 seconds\")."),
            .init("seconds", .number, "Length of each highlight (default depends on the preset)."),
        ]
        func find(_ args: ActionArguments) async throws -> (MediaIndex, [Highlight]) {
            try CoreActions.requireSource(player)
            if index.index?.loudness == nil || index.index?.sounds == nil {
                // Highlights need the audio pass. Run it now (on this Mac, low priority).
                try await index.build(.all, duration: player.duration)
            }
            guard let i = index.index else { throw ActionError.unavailable("This video couldn't be analyzed.") }
            let presetText = try args.string("preset") ?? "auto"
            guard let preset = HighlightPreset(rawValue: presetText.lowercased()) else {
                throw ActionError.invalidArgument("preset", HighlightPreset.allCases.map(\.rawValue).joined(separator: ", "))
            }
            let count = try args.int("count").map { Int(min(50, max(1, $0))) }
            let found = Highlights.detect(i, preset: preset, count: count, totalSeconds: try args.double("totalSeconds"),
                                          seconds: try args.double("seconds"))
            guard !found.isEmpty else { throw ActionError.unavailable("Nothing stood out in this video.") }
            return (i, found)
        }

        r.register(.init("highlights.find", title: "Find Highlights",
                         summary: "The best moments of the open video (loud reactions, laughter, cheering, bursts of talk, fast cuts), best first, without making clips. Analyzes the video first if needed.",
                         risk: .costly, parameters: params)) { args in
            let (_, found) = try await find(args)
            let fps = player.fps
            return .array(found.map { highlightJSON($0, fps) })
        }
        r.register(.init("highlights.make", title: "Make Highlight Clips",
                         summary: "Find the best moments and make a clip of each, named after what is said or heard there. Analyzes the video first if needed.",
                         risk: .costly, parameters: params)) { args in
            let (_, found) = try await find(args)
            guard let source = player.source else { throw ActionError.unavailable("No video is open.") }
            var made: [JSONValue] = []
            for h in found.sorted(by: { $0.start < $1.start }) {
                let inPoint = TimeResolver.snapToFrame(h.start, fps: player.fps)
                let outPoint = TimeResolver.snapToFrame(h.end, fps: player.fps)
                guard outPoint - inPoint >= player.frameDuration else { continue }
                let clip = store.add(source: source, inPoint: inPoint, outPoint: outPoint)
                store.rename(clip.id, to: "★ " + h.title)
                var json = CoreActions.clipJSON(store.clips.first { $0.id == clip.id } ?? clip, player)
                if case .object(var o) = json {
                    o["reason"] = .string(h.reason)
                    o["score"] = .double((h.score * 100).rounded() / 100)
                    json = .object(o)
                }
                made.append(json)
            }
            return .array(made)
        }
    }

    static func highlightJSON(_ h: Highlight, _ fps: Double) -> JSONValue {
        .object([
            "in": .string(Timecode.editable(h.start, fps: fps)),
            "out": .string(Timecode.editable(h.end, fps: fps)),
            "peak": .string(Timecode.editable(h.peak, fps: fps)),
            "score": .double((h.score * 100).rounded() / 100),
            "reason": .string(h.reason),
            "title": .string(h.title),
        ])
    }

    /// A short clip name from what was said or heard.
    static func title(for m: Moment) -> String {
        let text = m.kind == .sound ? m.text.capitalized : m.text
        let words = text.split(separator: " ")
        let short = words.prefix(7).joined(separator: " ")
        return words.count > 7 ? short + "…" : short
    }

    static func momentJSON(_ m: Moment, _ index: MediaIndex, _ fps: Double) -> JSONValue {
        let range = IndexSearch.clipRange(for: m, in: index)
        return .object([
            "kind": .string(m.kind.rawValue),
            "text": .string(m.text),
            "at": .string(Timecode.editable(m.start, fps: fps)),
            "end": .string(Timecode.editable(m.end, fps: fps)),
            "clipIn": .string(Timecode.editable(range.start, fps: fps)),
            "clipOut": .string(Timecode.editable(range.end, fps: fps)),
            "score": .double((m.score * 100).rounded() / 100),
        ])
    }

    static func status(_ index: IndexController) -> JSONValue {
        var o: [String: JSONValue] = [:]
        switch index.phase {
        case .idle: o["running"] = .null
        case .running(let what, let p): o["running"] = .object(["step": .string(what), "progress": .double((p * 100).rounded() / 100)])
        case .failed(let why): o["error"] = .string(why)
        }
        let i = index.index
        o["done"] = .string(i?.parts.description ?? "")
        o["shots"] = i?.shots.map { JSONValue.int(Int64($0.count)) } ?? .null
        o["words"] = i?.words.map { JSONValue.int(Int64($0.count)) } ?? .null
        o["sounds"] = i?.sounds.map { JSONValue.int(Int64($0.count)) } ?? .null
        o["language"] = i?.language.map(JSONValue.string) ?? .null
        o["note"] = index.note.map(JSONValue.string) ?? .null
        return .object(o)
    }
}

