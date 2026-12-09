import CoreMedia
import Foundation
import QuartzCore
@testable import RewindCore
import Testing

private func t(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }

private func cue(_ text: String, _ start: Double, _ end: Double) -> CaptionCue {
    let words = text.split(separator: " ").enumerated().map { i, w in
        CaptionCue.Word(String(w), start: t(start + Double(i) * 0.3), end: t(start + Double(i) * 0.3 + 0.25))
    }
    return CaptionCue(words: words, start: t(start), end: t(end))
}

@Suite struct LayerModelTests {
    @Test func clipsWithLayersRoundTrip() throws {
        var clip = Clip(name: "Goal", source: SourceRef(url: URL(fileURLWithPath: "/tmp/match.mov")), inPoint: t(10), outPoint: t(25))
        clip.layers = [
            Layer(.text("Big Win", style: .title, placement: .center), start: .zero, end: t(3)),
            Layer(.captions([cue("what a goal", 1, 2)], style: .karaoke)),
            Layer(.image(path: "/tmp/logo.png", placement: .bottomRight, width: 0.15, opacity: 0.9)),
        ]
        let back = try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(clip))
        #expect(back == clip)
        #expect(back.layers[1].kind == "captions")
    }

    @Test func oldClipsWithoutLayersStillLoad() throws {
        let plain = Clip(name: "Old", source: SourceRef(url: URL(fileURLWithPath: "/tmp/a.mov")), inPoint: t(1), outPoint: t(2))
        let data = try JSONEncoder().encode(plain)
        #expect(String(decoding: data, as: UTF8.self).contains("layers") == false)
        #expect(try JSONDecoder().decode(Clip.self, from: data).layers.isEmpty)
    }

    @Test func layerRangesStayInsideTheClip() {
        let layer = Layer(.text("Hi", style: .callout, placement: .top), start: t(8), end: t(30))
        #expect(layer.range(in: t(10)) == CMTimeRange(start: t(8), end: t(10)))
        #expect(Layer(.text("Hi", style: .title, placement: .top)).range(in: t(10)).end == t(10))
    }
}

@Suite struct SubtitleTests {
    @Test func writesSRTAndVTT() {
        var clip = Clip(name: "Talk", source: SourceRef(url: URL(fileURLWithPath: "/tmp/talk.mov")), inPoint: t(0), outPoint: t(70))
        clip.layers = [Layer(.captions([cue("we ship friday", 1.5, 3), cue("then we celebrate", 61.25, 63)], style: .classic))]
        let srt = Subtitles.text(Subtitles.cues(of: clip), format: .srt)
        #expect(srt.hasPrefix("1\n00:00:01,500 --> 00:00:03,000\nwe ship friday\n\n2\n00:01:01,250 --> 00:01:03,000\nthen we celebrate"))
        let vtt = Subtitles.text(Subtitles.cues(of: clip), format: .vtt)
        #expect(vtt.hasPrefix("WEBVTT\n\n00:00:01.500 --> 00:00:03.000\nwe ship friday"))
    }

    @Test func noCaptionsNoFile() throws {
        let clip = Clip(name: "Quiet", source: SourceRef(url: URL(fileURLWithPath: "/tmp/q.mov")), inPoint: t(0), outPoint: t(5))
        #expect(try Subtitles.writeSidecar(for: clip, beside: URL(fileURLWithPath: "/tmp/q-export.mov")) == nil)
    }
}

@Suite struct LayerRendererTests {
    @Test func buildsOneLayerPerItemWithTiming() throws {
        let layers = [
            Layer(.text("Big Win", style: .title, placement: .center), start: .zero, end: t(3)),
            Layer(.text("Jane Doe\nCEO", style: .lowerThird, placement: .bottomLeft), start: t(1), end: t(5)),
            Layer(.captions([cue("one two", 1, 2), cue("three four", 2.5, 4)], style: .classic)),
        ]
        let root = LayerRenderer.overlay(for: layers, duration: t(10), size: CGSize(width: 1920, height: 1080), begin: 1)
        let subs = try #require(root.sublayers)
        #expect(subs.count == 4) // title, lower third, two cues
        for layer in subs {
            #expect(layer.opacity == 0) // hidden outside its time
            #expect(layer.animation(forKey: "visible") != nil)
            #expect(root.bounds.contains(layer.frame))
        }
        let title = try #require(subs[0].animation(forKey: "visible") as? CAKeyframeAnimation)
        #expect(title.beginTime == 1)
        #expect(title.duration == 10)
    }

    @Test func karaokeLightsEachWord() throws {
        let layers = [Layer(.captions([cue("a b c", 0, 2)], style: .karaoke))]
        let root = LayerRenderer.overlay(for: layers, duration: t(5), size: CGSize(width: 1280, height: 720), begin: 0)
        // The plain line plus one lit line per word.
        #expect(root.sublayers?.first?.sublayers?.count == 4)
    }

    @Test func missingPicturesAreSkipped() {
        let layers = [Layer(.image(path: "/tmp/does-not-exist-\(UUID()).png", placement: .bottomRight, width: 0.2, opacity: 1))]
        let root = LayerRenderer.overlay(for: layers, duration: t(5), size: CGSize(width: 640, height: 360), begin: 0)
        #expect(root.sublayers == nil)
    }
}

@Suite @MainActor struct LayerActionTests {
    private func setup() -> (ActionRegistry, PlayerController, ClipStore, Clip) {
        let player = PlayerController()
        let store = ClipStore(fileURL: URL.temporaryDirectory.appending(path: "clips-\(UUID()).json"))
        let r = ActionRegistry()
        CoreActions.register(into: r, player: player, store: store)
        let clip = store.add(source: SourceRef(url: URL(fileURLWithPath: "/tmp/match.mov")), inPoint: t(10), outPoint: t(20))
        return (r, player, store, clip)
    }

    @Test func addAndRemoveText() async throws {
        let (r, _, store, clip) = setup()
        let added = try await r.perform("layers.addText", ["text": "Jane Doe\nCEO", "style": "lowerThird"], caller: .assistant)
        #expect(added["placement"] == "bottomLeft")
        #expect(store.clips[0].layers.count == 1)
        #expect(store.clips[0].layers[0].range(in: clip.duration).start == t(0.5))

        let listed = try await r.perform("layers.list", [:], caller: .assistant)
        #expect(listed.arrayValue?.count == 1)

        let removed = try await r.perform("layers.remove", ["layer": "text"], caller: .assistant)
        #expect(removed["removed"] == 1)
        #expect(store.clips[0].layers.isEmpty)
    }

    @Test func badInputIsRefused() async {
        let (r, _, _, _) = setup()
        await #expect(throws: ActionError.self) { _ = try await r.perform("layers.addText", ["text": "  "], caller: .assistant) }
        await #expect(throws: ActionError.self) {
            _ = try await r.perform("layers.addImage", ["path": .string("/tmp/not-an-image-\(UUID()).png")], caller: .assistant)
        }
        await #expect(throws: ActionError.self) { _ = try await r.perform("layers.remove", ["layer": "captions"], caller: .assistant) }
    }

    @Test func changingLayersClearsTheExport() {
        let (_, _, store, clip) = setup()
        var exported = clip
        exported.exportedURL = URL(fileURLWithPath: "/tmp/x.mov")
        store.update(exported)
        store.setLayers(clip.id, [Layer(.text("Hi", style: .title, placement: .center))])
        #expect(store.clips[0].exportedURL == nil)
        #expect(store.clips[0].layers.count == 1)
    }
}
