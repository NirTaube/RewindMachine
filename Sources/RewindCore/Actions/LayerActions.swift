import CoreMedia
import Foundation
import ImageIO

/// Titles, lower thirds, callouts and pictures on clips. Captions come from the media
/// index (`captions.add` in RewindIndex). Everything here is undoable and only changes
/// pixels when the clip is exported.
@MainActor
public enum LayerActions {
    public static func register(into r: ActionRegistry, player: PlayerController, store: ClipStore) {
        let clipParam = ParameterSpec("clip", .clipID, "The clip (default: the one being previewed, else the newest).")
        let timing = [
            ParameterSpec("from", .number, "Seconds into the clip it appears (default depends on the kind)."),
            ParameterSpec("seconds", .number, "How long it stays (default depends on the kind; omit for until the end)."),
        ]

        registerReframe(r, player, store, clipParam)

        r.register(.init("layers.list", title: "Clip Layers", summary: "The titles, captions and pictures on a clip.",
                         risk: .read, parameters: [clipParam])) { args in
            let clip = try target(args, player, store)
            return .array(clip.layers.map { json($0, clip, player.fps) })
        }

        r.register(.init("layers.addText", title: "Add Text",
                         summary: "Put words on a clip: a title card, a lower third (name and role, use a new line between them) or a callout.",
                         risk: .reversible,
                         parameters: [.init("text", .string, "The words.", required: true),
                                      .init("style", .string, "title (default), lowerThird or callout.",
                                            choices: Layer.TextStyle.allCases.map(\.rawValue)),
                                      .init("placement", .string, "Where on the frame (default suits the style).",
                                            choices: Placement.allCases.map(\.rawValue)),
                                      clipParam] + timing)) { args in
            var clip = try target(args, player, store)
            let text = try args.requireString("text").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.count <= 300 else { throw ActionError.invalidArgument("text", "1 to 300 characters") }
            let style = try choice(args, "style", Layer.TextStyle.title)
            let fallback: Placement = switch style {
            case .title: .center
            case .lowerThird: .bottomLeft
            case .callout: .top
            }
            let placement = try choice(args, "placement", fallback)
            let (start, end) = try window(args, clip, player, defaultFrom: style == .lowerThird ? 0.5 : 0,
                                          defaultSeconds: style == .callout ? nil : (style == .title ? 3 : 4))
            let layer = Layer(.text(text, style: style, placement: placement), start: start, end: end)
            clip.layers.append(layer)
            store.setLayers(clip.id, clip.layers, actionName: "Add Text")
            return json(layer, clip, player.fps)
        }

        r.register(.init("layers.addImage", title: "Add Picture",
                         summary: "Put a picture (logo, watermark, sticker; PNG, JPEG, HEIC…) from a file on a clip.",
                         risk: .reversible,
                         parameters: [.init("path", .string, "The image file.", required: true),
                                      .init("placement", .string, "Where (default bottomRight).", choices: Placement.allCases.map(\.rawValue)),
                                      .init("width", .number, "Share of the frame's width, 0.05 to 1 (default 0.15)."),
                                      .init("opacity", .number, "0 to 1 (default 0.9)."),
                                      clipParam] + timing)) { args in
            var clip = try target(args, player, store)
            let path = (try args.requireString("path") as NSString).expandingTildeInPath
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
                  CGImageSourceGetCount(source) > 0 else {
                throw ActionError.invalidArgument("path", "not an image file Rewind Machine can read")
            }
            let placement = try choice(args, "placement", Placement.bottomRight)
            let width = min(1, max(0.05, try args.double("width") ?? 0.15))
            let opacity = min(1, max(0, try args.double("opacity") ?? 0.9))
            let (start, end) = try window(args, clip, player, defaultFrom: 0, defaultSeconds: nil)
            let layer = Layer(.image(path: path, placement: placement, width: width, opacity: opacity), start: start, end: end)
            clip.layers.append(layer)
            store.setLayers(clip.id, clip.layers, actionName: "Add Picture")
            return json(layer, clip, player.fps)
        }

        r.register(.init("layers.remove", title: "Remove Layers",
                         summary: "Take layers off a clip: one by id, or every one of a kind (text, captions, image, all).",
                         risk: .reversible,
                         parameters: [.init("layer", .string, "A layer id from layers.list, or text, captions, image or all.", required: true),
                                      clipParam])) { args in
            let clip = try target(args, player, store)
            let which = try args.requireString("layer").lowercased()
            let kept = clip.layers.filter { layer in
                !(which == "all" || which == layer.kind || which == layer.id.uuidString.lowercased())
            }
            guard kept.count < clip.layers.count else { throw ActionError.invalidArgument("layer", "no layer matches \(which)") }
            store.setLayers(clip.id, kept, actionName: "Remove Layers")
            return ["removed": .int(Int64(clip.layers.count - kept.count)), "left": .int(Int64(kept.count))]
        }
    }

    static func registerReframe(_ r: ActionRegistry, _ player: PlayerController, _ store: ClipStore, _ clipParam: ParameterSpec) {
        r.register(.init("reframe.set", title: "Reframe",
                         summary: "Crop a clip to 9:16 (Reels, Shorts, TikTok), 1:1, 4:5 or 16:9, following faces or the main subject. Exports re-encode.",
                         risk: .costly,
                         parameters: [.init("aspect", .string, "9:16, 1:1, 4:5 or 16:9.", required: true,
                                            choices: Reframe.Aspect.allCases.map(\.rawValue)),
                                      .init("follow", .boolean, "Follow the subject (default true); false keeps the crop centered."),
                                      clipParam])) { args in
            let clip = try target(args, player, store)
            let raw = try args.requireString("aspect")
            guard let aspect = Reframe.Aspect(rawValue: raw) else { throw ActionError.invalidArgument("aspect", "9:16, 1:1, 4:5 or 16:9") }
            let reframe = try await Reframe.analyze(clip, aspect: aspect, follow: try args.bool("follow") ?? true)
            store.setReframe(clip.id, reframe)
            return ["aspect": .string(aspect.rawValue), "keys": .int(Int64(reframe.keys.count))]
        }
        r.register(.init("reframe.clear", title: "Remove Reframe", summary: "Put a clip back in its source's shape.",
                         risk: .reversible, parameters: [clipParam])) { args in
            let clip = try target(args, player, store)
            store.setReframe(clip.id, nil)
            return ["aspect": .null]
        }
    }

    // MARK: Helpers

    /// The clip named by `clip`, else the one being previewed, else the newest.
    public static func target(_ args: ActionArguments, _ player: PlayerController, _ store: ClipStore) throws -> Clip {
        if let id = try args.clipID("clip") {
            guard let clip = store.clips.first(where: { $0.id == id }) else { throw ActionError.invalidArgument("clip", "no such clip") }
            return clip
        }
        if let clip = player.previewedClip(in: store) ?? store.clips.first { return clip }
        throw ActionError.unavailable("There are no clips yet. Make one first.")
    }

    static func choice<T: RawRepresentable>(_ args: ActionArguments, _ name: String, _ fallback: T) throws -> T where T.RawValue == String {
        guard let raw = try args.string(name) else { return fallback }
        guard let value = T(rawValue: raw) else { throw ActionError.invalidArgument(name, "not one of the choices") }
        return value
    }

    /// `from` and `seconds` as frame-exact times inside the clip.
    static func window(_ args: ActionArguments, _ clip: Clip, _ player: PlayerController,
                       defaultFrom: Double, defaultSeconds: Double?) throws -> (CMTime, CMTime?) {
        let length = clip.duration.seconds
        let from = min(max(0, try args.double("from") ?? defaultFrom), max(0, length - 0.1))
        let seconds = try args.double("seconds") ?? defaultSeconds
        if let seconds, seconds <= 0 { throw ActionError.invalidArgument("seconds", "must be more than 0") }
        let fps = player.fps > 0 ? player.fps : 30
        let start = TimeResolver.snapToFrame(CMTime(seconds: from, preferredTimescale: 600), fps: fps)
        let end = seconds.map { TimeResolver.snapToFrame(CMTime(seconds: min(length, from + $0), preferredTimescale: 600), fps: fps) }
        return (start, end)
    }

    public static func json(_ layer: Layer, _ clip: Clip, _ fps: Double) -> JSONValue {
        let range = layer.range(in: clip.duration)
        var o: [String: JSONValue] = [
            "id": .string(layer.id.uuidString),
            "kind": .string(layer.kind),
            "from": .string(Timecode.editable(range.start, fps: fps)),
            "to": .string(Timecode.editable(range.end, fps: fps)),
        ]
        switch layer.content {
        case let .text(text, style, placement):
            o["text"] = .string(text); o["style"] = .string(style.rawValue); o["placement"] = .string(placement.rawValue)
        case let .captions(cues, style):
            o["style"] = .string(style.rawValue); o["cues"] = .int(Int64(cues.count))
            o["preview"] = .string(String(cues.prefix(3).map(\.text).joined(separator: " / ").prefix(200)))
        case let .image(path, placement, width, opacity):
            o["path"] = .string(path); o["placement"] = .string(placement.rawValue)
            o["width"] = .double(width); o["opacity"] = .double(opacity)
        }
        return .object(o)
    }
}
