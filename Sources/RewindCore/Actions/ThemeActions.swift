import Foundation

/// Clip themes and covers: list, apply (to one clip or many), make new ones (people
/// or the AI, from colors and a font), and render a cover image.
@MainActor
public enum ThemeActions {
    public static func register(into r: ActionRegistry, player: PlayerController, store: ClipStore, themes: ClipThemes) {
        r.register(.init("theme.list", title: "Clip Themes",
                         summary: "The themes clips can be styled with (colors and font for titles, captions and lower thirds).",
                         risk: .read)) { _ in
            .array(themes.all.map(json))
        }

        r.register(.init("theme.apply", title: "Apply Theme",
                         summary: "Style clips' titles, captions and lower thirds with a theme. Undoable.",
                         risk: .reversible,
                         parameters: [.init("theme", .string, "A theme's name or id from theme.list (rewind resets).", required: true),
                                      .init("ids", .clipIDs, "Clips to style (default: the one being previewed, else the newest)."),
                                      .init("all", .boolean, "Style every clip.")])) { args in
            let key = try args.requireString("theme")
            guard let theme = themes.theme(key) else { throw ActionError.invalidArgument("theme", "no theme called \(key); see theme.list") }
            let ids: [UUID]
            if try args.bool("all") == true {
                ids = store.clips.map(\.id)
            } else if let chosen = try args.clipIDs("ids"), !chosen.isEmpty {
                ids = chosen
            } else {
                ids = [try LayerActions.target(args, player, store).id]
            }
            store.setTheme(ids, theme.id == ClipTheme.rewind.id ? nil : theme)
            return ["theme": .string(theme.name), "clips": .int(Int64(ids.count))]
        }

        r.register(.init("theme.create", title: "Make Theme",
                         summary: "Make a clip theme from colors (#RRGGBB or #RRGGBBAA) and an optional installed font, e.g. a 90s sports broadcast: white text, red and navy accents, yellow highlight, a condensed heavy font.",
                         risk: .reversible,
                         parameters: [.init("name", .string, "What to call it.", required: true),
                                      .init("text", .string, "Text color.", required: true),
                                      .init("accent", .string, "Main accent color.", required: true),
                                      .init("accentEnd", .string, "Second accent color (gradient end)."),
                                      .init("box", .string, "Box behind captions and lower thirds, usually dark and translucent."),
                                      .init("highlight", .string, "Karaoke and bold caption color."),
                                      .init("font", .string, "An installed font's PostScript name (optional)."),
                                      .init("uppercaseTitles", .boolean, "Titles in capitals.")])) { args in
            let name = try args.requireString("name").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 60 else { throw ActionError.invalidArgument("name", "1 to 60 characters") }
            let accent = try args.requireString("accent")
            let theme = ClipTheme(id: ClipThemes.slug(name), name: name, text: try args.requireString("text"), accent: accent,
                                  accentEnd: try args.string("accentEnd") ?? accent,
                                  box: try args.string("box") ?? ClipTheme.rewind.box,
                                  highlight: try args.string("highlight") ?? accent,
                                  font: try args.string("font").flatMap { $0.isEmpty ? nil : $0 },
                                  uppercaseTitles: try args.bool("uppercaseTitles") ?? false)
            if let problem = theme.problem { throw ActionError.invalidArgument("theme", problem) }
            try themes.save(theme)
            return json(theme)
        }

        r.register(.init("cover.make", title: "Make Cover",
                         summary: "Save a cover image for a clip: its best-looking frame with an optional title in the clip's theme, as a PNG in Movies ▸ Rewind Machine.",
                         risk: .costly,
                         parameters: [.init("title", .string, "Words on the cover (optional)."),
                                      .init("clip", .clipID, "The clip (default: the one being previewed, else the newest).")])) { args in
            let clip = try LayerActions.target(args, player, store)
            let url = try await CoverMaker.make(for: clip, title: try args.string("title"))
            return ["path": .string(url.path)]
        }
    }

    static func json(_ t: ClipTheme) -> JSONValue {
        [
            "id": .string(t.id), "name": .string(t.name), "text": .string(t.text), "accent": .string(t.accent),
            "accentEnd": .string(t.accentEnd), "box": .string(t.box), "highlight": .string(t.highlight),
            "font": t.font.map(JSONValue.string) ?? .null, "uppercaseTitles": .bool(t.uppercaseTitles),
            "builtIn": .bool(ClipTheme.builtIn.contains { $0.id == t.id }),
        ]
    }
}
