import CoreMedia
import Foundation
import QuartzCore
@testable import RewindCore
import Testing

private func t(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }

@Suite struct ClipThemeTests {
    @Test func readsHexColors() throws {
        let c = try #require(ClipTheme.color("#FF8000"))
        #expect(c.components?.map { ($0 * 255).rounded() } == [255, 128, 0, 255])
        #expect(ClipTheme.color("#0000007F")?.alpha ?? 0 < 0.51)
        #expect(ClipTheme.color("red") == nil)
        #expect(ClipTheme.color("#12345") == nil)
    }

    @Test func builtInsAreValid() {
        #expect(ClipTheme.builtIn.count == 6)
        #expect(Set(ClipTheme.builtIn.map(\.id)).count == 6)
        for theme in ClipTheme.builtIn {
            // Colors always read; a font may be missing on some Mac and then falls back.
            for value in [theme.text, theme.accent, theme.accentEnd, theme.box, theme.highlight] {
                #expect(ClipTheme.color(value) != nil, "\(theme.name) \(value)")
            }
        }
    }

    @Test func problemsAreExplained() {
        var theme = ClipTheme.rewind
        theme.accent = "blue"
        #expect(theme.problem?.contains("accent") == true)
        theme.accent = "#0000FF"
        theme.font = "No-Such-Font-\(UUID().uuidString.prefix(6))"
        #expect(theme.problem?.contains("isn't installed") == true)
    }

    @Test func slugs() {
        #expect(ClipThemes.slug("90s Sports Broadcast!") == "90s-sports-broadcast")
        #expect(ClipThemes.slug("  ") == "theme")
    }

    @Test func themedClipsRoundTrip() throws {
        var clip = Clip(name: "A", source: SourceRef(url: URL(fileURLWithPath: "/tmp/a.mov")), inPoint: t(0), outPoint: t(5))
        clip.theme = ClipTheme.builtIn[1]
        let back = try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(clip))
        #expect(back.theme == ClipTheme.builtIn[1])
        #expect(back.look.uppercaseTitles)
    }

    @Test func titlesFollowTheTheme() throws {
        var look = ClipTheme.builtIn.first { $0.id == "broadcast" }!.look
        look.fontName = nil // fonts vary by Mac; capitals don't
        let card = LayerRenderer.textCard("big win", style: .title, placement: .center,
                                          size: CGSize(width: 1280, height: 720), look: look, scale: 1)
        let text = try #require((card as? CATextLayer)?.string as? NSAttributedString)
        #expect(text.string == "BIG WIN")
    }
}

@Suite @MainActor struct ThemeActionTests {
    let themesURL = URL.temporaryDirectory.appending(path: "themes-\(UUID()).json")

    private func setup() -> (ActionRegistry, ClipStore, ClipThemes) {
        let player = PlayerController()
        let store = ClipStore(fileURL: URL.temporaryDirectory.appending(path: "clips-\(UUID()).json"))
        let themes = ClipThemes(fileURL: themesURL)
        let r = ActionRegistry()
        CoreActions.register(into: r, player: player, store: store)
        ThemeActions.register(into: r, player: player, store: store, themes: themes)
        let source = SourceRef(url: URL(fileURLWithPath: "/tmp/match.mov"))
        _ = store.add(source: source, inPoint: t(0), outPoint: t(5))
        _ = store.add(source: source, inPoint: t(10), outPoint: t(15))
        return (r, store, themes)
    }

    @Test func applyToOneOrAll() async throws {
        let (r, store, _) = setup()
        _ = try await r.perform("theme.apply", ["theme": "Neon"], caller: .assistant)
        #expect(store.clips[0].theme?.id == "neon")
        #expect(store.clips[1].theme == nil)
        _ = try await r.perform("theme.apply", ["theme": "broadcast", "all": true], caller: .assistant)
        #expect(store.clips.allSatisfy { $0.theme?.id == "broadcast" })
        _ = try await r.perform("theme.apply", ["theme": "rewind", "all": true], caller: .assistant)
        #expect(store.clips.allSatisfy { $0.theme == nil })
    }

    @Test func createAndUseANewTheme() async throws {
        let (r, store, themes) = setup()
        let made = try await r.perform("theme.create", [
            "name": "90s Sports", "text": "#FFFFFF", "accent": "#D7263D", "accentEnd": "#1B3A8C",
            "highlight": "#FFD23F", "uppercaseTitles": true,
        ], caller: .assistant)
        #expect(made["id"] == "90s-sports")
        #expect(themes.theme("90s sports") != nil)
        _ = try await r.perform("theme.apply", ["theme": "90s-sports"], caller: .assistant)
        #expect(store.clips[0].theme?.name == "90s Sports")

        // Saved for next launch.
        let again = ClipThemes(fileURL: themesURL)
        #expect(again.custom.map(\.id) == ["90s-sports"])
    }

    @Test func badThemesAreRefused() async {
        let (r, _, _) = setup()
        await #expect(throws: ActionError.self) {
            _ = try await r.perform("theme.create", ["name": "Bad", "text": "white", "accent": "#FF0000"], caller: .assistant)
        }
        await #expect(throws: ActionError.self) {
            _ = try await r.perform("theme.create", ["name": "Neon", "text": "#FFFFFF", "accent": "#FF0000"], caller: .assistant)
        }
        await #expect(throws: ActionError.self) { _ = try await r.perform("theme.apply", ["theme": "nope"], caller: .assistant) }
    }
}
