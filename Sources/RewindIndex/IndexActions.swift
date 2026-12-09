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

