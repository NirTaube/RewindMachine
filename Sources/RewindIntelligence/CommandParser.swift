import Foundation
import RewindCore

/// The Ask bar's instant path: exact, common commands understood without a model, in
/// well under a frame. Anything it doesn't recognise goes to a planner.
public enum CommandParser {
    public struct Context: Sendable {
        /// The clip open in the player, for "rename it", "export this", "delete it".
        public var currentClip: UUID?
        public var allClips: [UUID]
        public init(currentClip: UUID? = nil, allClips: [UUID] = []) {
            self.currentClip = currentClip
            self.allClips = allClips
        }
    }

    public static func parse(_ text: String, context: Context = Context()) -> [ActionCall]? {
        let original = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var s = original.lowercased()
        for filler in ["please ", "can you ", "could you ", "now "] where s.hasPrefix(filler) { s.removeFirst(filler.count) }
        while s.hasSuffix(".") || s.hasSuffix("!") { s.removeLast() }
        guard !s.isEmpty else { return nil }

        switch s {
        case "play": return [ActionCall("playback.play")]
        case "pause", "stop": return [ActionCall("playback.pause")]
        case "rewind", "replay", "instant replay": return [ActionCall("playback.rewind")]
        case "mark in", "set in", "in": return [ActionCall("mark.in")]
        case "mark out", "set out", "out": return [ActionCall("mark.out")]
        case "clear marks", "clear", "clear selection": return [ActionCall("mark.clear")]
        case "clip", "clip it", "clip that", "make clip", "make a clip": return [ActionCall("clip.make")]
        case "loop", "loop it", "loop selection": return [ActionCall("playback.loop", ["on": true])]
        case "stop looping", "no loop", "unloop": return [ActionCall("playback.loop", ["on": false])]
        case "mute": return [ActionCall("playback.mute", ["on": true])]
        case "unmute": return [ActionCall("playback.mute", ["on": false])]
        case "analyze", "analyse", "analyze video", "analyze this", "transcribe", "detect scenes":
            return [ActionCall("index.build", ["parts": s == "detect scenes" ? "shots" : "all"])]
        case "export", "export it", "export this", "export clip":
            if let id = context.currentClip { return [ActionCall("export.clips", ["ids": [.string(id.uuidString)]])] }
            return nil
        case "export all", "export all clips", "export everything":
            guard !context.allClips.isEmpty else { return nil }
            return [ActionCall("export.clips", ["ids": .array(context.allClips.map { .string($0.uuidString) })])]
        case "delete", "delete it", "delete this", "delete clip":
            if let id = context.currentClip { return [ActionCall("clip.delete", ["ids": [.string(id.uuidString)]])] }
            return nil
        default: break
        }

        if let call = reelOrRecipe(s, original: original) { return [call] }
        if let call = highlights(s) { return [call] }
        if let call = layers(s, original: original, context: context) { return [call] }
        if let call = themeOrCover(s, original: original, context: context) { return [call] }
        if let call = reframe(s, context: context) { return [call] }
        // "rewind 10", "go back 10 seconds"
        if let n = number(after: ["rewind ", "go back ", "back "], in: s) {
            return [ActionCall("playback.rewind", ["seconds": .double(n)])]
        }
        // "clip the last 30 seconds", "last 2 minutes"
        if let range = lastDuration(s) {
            return [ActionCall("clip.make", ["in": .string("playhead-\(range)"), "out": "playhead"])]
        }
        // "go to 5:00", "jump to 1:02:03", "seek 90"
        for prefix in ["go to ", "goto ", "jump to ", "seek to ", "seek ", "skip to "] where s.hasPrefix(prefix) {
            let rest = String(s.dropFirst(prefix.count))
            if TimeRef(rest) != nil { return [ActionCall("playback.seek", ["to": .string(rest)])] }
        }
        // "mark in at 1:02", "in at 1:02"
        for (prefix, id) in [("mark in at ", "mark.in"), ("in at ", "mark.in"), ("mark out at ", "mark.out"), ("out at ", "mark.out")]
        where s.hasPrefix(prefix) {
            let rest = String(s.dropFirst(prefix.count))
            if TimeRef(rest) != nil { return [ActionCall(id, ["at": .string(rest)])] }
        }
        // "clip 1:02 to 1:17", "from 1:02 to 1:17", "in 1:02 out 1:17", "1:02-1:17" is ambiguous with offsets, so not taken.
        if let (a, b) = range(s) {
            return [ActionCall("clip.make", ["in": .string(a), "out": .string(b)])]
        }
        // "rename to Goal", "rename it Goal", "call it Goal" (keeps the person's capitals)
        for prefix in ["rename to ", "rename it to ", "rename it ", "call it ", "name it "] where s.hasPrefix(prefix) {
            guard let id = context.currentClip else { return nil }
            guard let r = original.range(of: prefix, options: .caseInsensitive) else { return nil }
            let name = String(original[r.upperBound...])
                .trimmingCharacters(in: CharacterSet(charactersIn: " \"'.!"))
            guard !name.isEmpty else { return nil }
            return [ActionCall("clip.rename", ["id": .string(id.uuidString), "name": .string(name)])]
        }
        // "speed 2", "2x"
        if let n = number(after: ["speed ", "play at "], in: s.replacingOccurrences(of: "x", with: "")) {
            return [ActionCall("playback.speed", ["rate": .double(n)])]
        }
        return nil
    }

    /// Captions, titles, lower thirds, callouts, logos, and taking them off again.
    private static func layers(_ s: String, original: String, context: Context) -> ActionCall? {
        var clip: [String: JSONValue] = [:]
        if let id = context.currentClip { clip["clip"] = .string(id.uuidString) }

        // "add captions", "caption it", "karaoke captions", "add bold subtitles"
        let captionWords = ["captions", "caption it", "caption this", "caption", "subtitles", "subtitle it", "subtitle this"]
        if let noun = captionWords.first(where: { s.hasSuffix($0) }) {
            var rest = String(s.dropLast(noun.count)).split(separator: " ").map(String.init)
            rest.removeAll { ["add", "put", "make", "the", "some", "on", "with", "it", "this"].contains($0) }
            var args = clip
            if let style = rest.first, ["classic", "bold", "karaoke"].contains(style) {
                args["style"] = .string(style)
                rest.removeFirst()
            }
            if rest.isEmpty { return ActionCall("captions.add", args) }
        }
        // "remove captions", "remove the title", "clear layers"
        for prefix in ["remove ", "delete ", "clear ", "take off "] where s.hasPrefix(prefix) {
            let what = s.dropFirst(prefix.count).replacingOccurrences(of: "the ", with: "")
            let kind: String? = switch what {
            case "captions", "subtitles": "captions"
            case "title", "titles", "text", "lower third", "callout": "text"
            case "logo", "watermark", "picture", "image", "pictures", "images": "image"
            case "layers", "all layers", "everything on the clip": "all"
            default: nil
            }
            if let kind { return ActionCall("layers.remove", clip.merging(["layer": .string(kind)]) { a, _ in a }) }
        }
        // "add title Big Win", "lower third Jane Doe, CEO", "callout watch the keeper"
        let texts: [(String, String)] = [("add a title ", "title"), ("add title ", "title"), ("title ", "title"),
                                         ("add a lower third ", "lowerThird"), ("add lower third ", "lowerThird"),
                                         ("lower third ", "lowerThird"), ("add a callout ", "callout"),
                                         ("add callout ", "callout"), ("callout ", "callout")]
        for (prefix, style) in texts where s.hasPrefix(prefix) {
            guard let r = original.range(of: prefix, options: .caseInsensitive) else { continue }
            var text = String(original[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            if style == "lowerThird", let comma = text.firstIndex(of: ",") {
                text = text[..<comma].trimmingCharacters(in: .whitespaces) + "\n"
                    + text[text.index(after: comma)...].trimmingCharacters(in: .whitespaces)
            }
            guard !text.isEmpty else { return nil }
            return ActionCall("layers.addText", clip.merging(["text": .string(text), "style": .string(style)]) { a, _ in a })
        }
        // "add logo ~/brand.png", "watermark /Users/me/logo.png"
        for prefix in ["add logo ", "add a logo ", "add watermark ", "add a watermark ", "watermark ", "add picture ", "add image "]
        where s.hasPrefix(prefix) {
            guard let r = original.range(of: prefix, options: .caseInsensitive) else { continue }
            let path = String(original[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            guard path.hasPrefix("/") || path.hasPrefix("~") else { return nil }
            return ActionCall("layers.addImage", clip.merging(["path": .string(path)]) { a, _ in a })
        }
        return nil
    }

    /// "broadcast theme", "apply the neon theme to all clips", "use retro vhs", "make a cover",
    /// "cover titled Big Win".
    private static func themeOrCover(_ s: String, original: String, context: Context) -> ActionCall? {
        var clip: [String: JSONValue] = [:]
        if let id = context.currentClip { clip["clip"] = .string(id.uuidString) }

        for prefix in ["make a cover titled ", "make cover titled ", "cover titled ", "make a cover called ", "cover called "]
        where s.hasPrefix(prefix) {
            guard let r = original.range(of: prefix, options: .caseInsensitive) else { continue }
            let title = String(original[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            return ActionCall("cover.make", clip.merging(["title": .string(title)]) { a, _ in a })
        }
        if ["make a cover", "make cover", "cover", "make a thumbnail", "thumbnail", "make thumbnail"].contains(s) {
            return ActionCall("cover.make", clip)
        }

        var words = s.split(separator: " ").map(String.init)
        guard words.contains("theme") || words.first == "use" || words.first == "apply" else { return nil }
        var all = false
        if s.hasSuffix(" to all clips") || s.hasSuffix(" to everything") || s.hasSuffix(" to all") {
            all = true
            while let last = words.last, ["to", "all", "clips", "everything"].contains(last) { words.removeLast() }
        }
        words.removeAll { ["use", "apply", "the", "theme", "style", "a", "with", "look", "it", "this"].contains($0) }
        let name = words.joined(separator: " ")
        guard let id = ClipTheme.builtIn.first(where: { $0.name.lowercased() == name || $0.id == name })?.id else { return nil }
        var args: [String: JSONValue] = ["theme": .string(id)]
        if all { args["all"] = true } else if let c = clip["clip"] { args["ids"] = [c] }
        return ActionCall("theme.apply", args)
    }

    /// "make it vertical", "9:16", "reframe for reels", "square", "back to wide".
    private static func reframe(_ s: String, context: Context) -> ActionCall? {
        var clip: [String: JSONValue] = [:]
        if let id = context.currentClip { clip["clip"] = .string(id.uuidString) }
        if ["remove reframe", "undo reframe", "original shape", "original size", "back to original", "no crop", "uncrop"].contains(s) {
            return ActionCall("reframe.clear", clip)
        }
        let rest = s.replacingOccurrences(of: "make it ", with: "").replacingOccurrences(of: "reframe ", with: "")
            .replacingOccurrences(of: "crop ", with: "").replacingOccurrences(of: "to ", with: "")
            .replacingOccurrences(of: "for ", with: "").trimmingCharacters(in: .whitespaces)
        let aspect: String? = switch rest {
        case "vertical", "9:16", "portrait 9:16", "tiktok", "reels", "shorts", "instagram reels", "youtube shorts", "a story", "stories": "9:16"
        case "square", "1:1", "instagram": "1:1"
        case "4:5", "portrait": "4:5"
        case "16:9", "wide", "widescreen", "landscape", "youtube": "16:9"
        default: nil
        }
        guard let aspect, rest != s || s.contains(":") || ["vertical", "square"].contains(s) else { return nil }
        return ActionCall("reframe.set", clip.merging(["aspect": .string(aspect)]) { a, _ in a })
    }

    /// "make a reel", "highlight reel", "save as recipe Podcast clips", "run recipe Podcast clips",
    /// "recipes".
    private static func reelOrRecipe(_ s: String, original: String) -> ActionCall? {
        let reels = ["make a highlight reel", "export a highlight reel", "make a reel", "make reel", "export a reel",
                     "export reel", "highlight reel", "reel"]
        if let prefix = reels.first(where: { s == $0 || s.hasPrefix($0 + " with ") || s.hasPrefix($0 + " in ") }) {
            guard let r = original.range(of: prefix, options: .caseInsensitive) else { return ActionCall("export.reel") }
            var rest = String(original[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            guard !rest.isEmpty else { return ActionCall("export.reel") }
            // "with the Broadcast theme", "in retro vhs style"
            for word in ["with ", "in "] where rest.lowercased().hasPrefix(word) { rest = String(rest.dropFirst(word.count)) }
            if rest.lowercased().hasPrefix("the ") { rest = String(rest.dropFirst(4)) }
            for word in [" theme", " style", " look"] where rest.lowercased().hasSuffix(word) { rest = String(rest.dropLast(word.count)) }
            let theme = rest.trimmingCharacters(in: CharacterSet(charactersIn: " \"'.!"))
            guard !theme.isEmpty else { return ActionCall("export.reel") }
            return ActionCall("export.reel", ["theme": .string(theme)])
        }
        if ["recipes", "list recipes", "show recipes", "my recipes"].contains(s) { return ActionCall("recipe.list") }
        func tail(after prefixes: [String]) -> String? {
            for prefix in prefixes where s.hasPrefix(prefix) {
                guard let r = original.range(of: prefix, options: .caseInsensitive) else { continue }
                let name = String(original[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " \"'.!"))
                if !name.isEmpty { return name }
            }
            return nil
        }
        if let name = tail(after: ["save as recipe ", "save this as recipe ", "save recipe ", "save this as a recipe called ",
                                   "save as a recipe called ", "save as a recipe "]) {
            return ActionCall("recipe.save", ["name": .string(name)])
        }
        if let name = tail(after: ["run recipe ", "run the recipe ", "do recipe "]) {
            return ActionCall("recipe.run", ["name": .string(name)])
        }
        return nil
    }

    /// "find highlights", "top 3 highlights", "60 seconds of highlights", "sports highlights",
    /// "the best moments".
    private static func highlights(_ s: String) -> ActionCall? {
        let nouns = ["highlights", "highlight", "best moments", "best bits", "best parts"]
        guard let noun = nouns.first(where: { s.hasSuffix($0) || s.contains($0 + " ") }) else { return nil }
        var words = s.replacingOccurrences(of: noun, with: " ").split(separator: " ").map(String.init)
        words.removeAll { ["find", "make", "get", "show", "me", "the", "top", "clip", "a", "of", "give", "auto", "some", "my"].contains($0) }
        var args: [String: JSONValue] = [:]
        if let p = words.firstIndex(where: { HighlightPresetName.all.contains($0) }) {
            args["preset"] = .string(HighlightPresetName.canonical(words[p]))
            words.remove(at: p)
        }
        if let n = words.first.flatMap({ Int($0) }), n > 0 {
            let unit = words.count > 1 ? words[1] : ""
            if unit.hasPrefix("sec") { args["totalSeconds"] = .double(Double(n)) }
            else if unit.hasPrefix("min") { args["totalSeconds"] = .double(Double(n * 60)) }
            else if unit.isEmpty { args["count"] = .int(Int64(min(n, 50))) }
            else { return nil }
            words.removeFirst(unit.isEmpty ? 1 : 2)
        }
        guard words.isEmpty else { return nil }
        return ActionCall("highlights.make", args)
    }

    private static func number(after prefixes: [String], in s: String) -> Double? {
        for prefix in prefixes where s.hasPrefix(prefix) {
            var rest = String(s.dropFirst(prefix.count))
            for unit in [" seconds", " second", " secs", " sec", "s"] where rest.hasSuffix(unit) { rest.removeLast(unit.count) }
            if let n = Double(rest.trimmingCharacters(in: .whitespaces)), n > 0 { return n }
        }
        return nil
    }

    /// "last 30 seconds" → "30", "last 2 minutes" → "2:00", "last minute" → "1:00".
    private static func lastDuration(_ s: String) -> String? {
        guard let r = s.range(of: "last ") else { return nil }
        let before = s[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
        guard ["", "clip", "clip the", "grab", "grab the", "save", "save the", "make a clip of the", "clip of the"].contains(before) else { return nil }
        let words = s[r.upperBound...].split(separator: " ").map(String.init)
        guard let first = words.first else { return nil }
        if first.hasPrefix("minute") { return "1:00" }
        if first.hasPrefix("second") { return nil }
        guard let n = Int(first.replacingOccurrences(of: "s", with: "")), n > 0, n <= 3600 else { return nil }
        let unit = words.count > 1 ? words[1] : "seconds"
        if unit.hasPrefix("min") { return "\(n):00" }
        return "\(n)"
    }

    /// Two times joined by "to": "clip 1:02 to 1:17", "from 0:10 to 0:20", "in 5 out 9".
    private static func range(_ s: String) -> (String, String)? {
        var rest = s
        for prefix in ["clip from ", "clip ", "from ", "make a clip from ", "cut ", "cut from "] where rest.hasPrefix(prefix) {
            rest = String(rest.dropFirst(prefix.count))
            break
        }
        let separators = [" to ", " until ", " through ", " out "]
        if rest.hasPrefix("in ") { rest = String(rest.dropFirst(3)) }
        for sep in separators {
            let parts = rest.components(separatedBy: sep)
            guard parts.count == 2 else { continue }
            let a = parts[0].trimmingCharacters(in: .whitespaces), b = parts[1].trimmingCharacters(in: .whitespaces)
            if TimeRef(a) != nil, TimeRef(b) != nil, a != "in", b != "out" { return (a, b) }
        }
        return nil
    }
}

/// The highlight presets as people say them (RewindIndex's `HighlightPreset` raw values).
enum HighlightPresetName {
    static let all: Set<String> = ["sports", "sport", "gaming", "game", "talk", "podcast", "vlog", "travel", "meeting",
                                   "lecture", "music", "concert", "kids", "pets", "pet"]
    static func canonical(_ word: String) -> String {
        switch word {
        case "sport": "sports"
        case "game": "gaming"
        case "podcast": "talk"
        case "travel": "vlog"
        case "lecture": "meeting"
        case "concert": "music"
        case "pets", "pet": "kids"
        default: word
        }
    }
}
