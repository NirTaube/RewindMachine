import CoreMedia
import Foundation
import Testing
@testable import RewindIndex

private func t(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }

/// Five quiet minutes with a roar at 1:00, a laugh at 2:30 and a louder roar at 4:00.
private func gameIndex() -> MediaIndex {
    var index = MediaIndex(sourcePath: "/tmp/game.mov", key: "g", duration: t(300))
    var loud = Array(repeating: Float(0.05), count: 300 * 10)
    for s in 58..<64 { for i in 0..<10 { loud[s * 10 + i] = 0.4 } }
    for s in 238..<246 { for i in 0..<10 { loud[s * 10 + i] = 0.6 } }
    index.loudness = loud
    index.loudnessPerSecond = 10
    index.sounds = [
        SoundEvent("cheering", start: t(59), end: t(64), confidence: 0.8),
        SoundEvent("laughter", start: t(150), end: t(152), confidence: 0.9),
        SoundEvent("cheering", start: t(239), end: t(246), confidence: 0.95),
    ]
    index.shots = [t(40), t(225)].map(IndexTime.init)
    index.words = []
    return index
}

@Suite struct HighlightTests {
    @Test func findsTheReactionsBestFirst() {
        // Vlog counts laughter as well as cheering.
        let found = Highlights.detect(gameIndex(), preset: .vlog, count: 3)
        #expect(found.count == 3)
        #expect(found[0].range.containsTime(t(240)))
        #expect(found[0].score == 1)
        #expect(found[0].reason == "Cheering")
        #expect(found.contains { $0.range.containsTime(t(60)) })
        #expect(found.contains { $0.range.containsTime(t(151)) })
    }

    @Test func showsTheBuildUpAndStartsOnACut() {
        let top = Highlights.detect(gameIndex(), preset: .sports, count: 1)[0]
        // Most of a sports highlight is before the roar, and it starts on the cut at 3:45.
        #expect(top.start == t(225))
        #expect(top.peak - top.start > top.end - top.peak)
        #expect(top.end <= t(300))
    }

    @Test func neverOverlaps() {
        let found = Highlights.detect(gameIndex(), preset: .sports, count: 10).sorted { $0.start < $1.start }
        for (a, b) in zip(found, found.dropFirst()) { #expect(a.end <= b.start) }
    }

    @Test func fillsATargetLength() {
        let found = Highlights.detect(gameIndex(), preset: .sports, totalSeconds: 40)
        let total = found.reduce(0) { $0 + ($1.end - $1.start).seconds }
        #expect(total <= 44)
        #expect(total >= 15)
    }

    @Test func quietVideosHaveNone() {
        var index = MediaIndex(sourcePath: "/tmp/q.mov", key: "q", duration: t(60))
        index.loudness = Array(repeating: 0.05, count: 600)
        index.loudnessPerSecond = 10
        index.sounds = []
        #expect(Highlights.detect(index).isEmpty)
        #expect(Highlights.curve(index).count == 120)
    }

    @Test func guessesTheKindOfVideo() {
        #expect(HighlightPreset.guess(gameIndex()) == .sports)
        var talk = MediaIndex(sourcePath: "/tmp/t.mov", key: "t", duration: t(60))
        talk.words = (0..<60).map { Word("word", start: t(Double($0)), end: t(Double($0) + 0.4)) }
        talk.sounds = [SoundEvent("laughter", start: t(20), end: t(24), confidence: 0.9)]
        #expect(HighlightPreset.guess(talk) == .talk)
    }

    @Test func titlesComeFromWhatIsSaid() {
        var index = gameIndex()
        index.words = ["What", "a", "goal", "that", "is!"].enumerated().map { i, w in
            Word(w, start: t(240 + Double(i) * 0.3), end: t(240.25 + Double(i) * 0.3))
        }
        let top = Highlights.detect(index, preset: .sports, count: 1)[0]
        #expect(top.title == "What a goal that is!")
    }
}

@Suite struct CaptionCueTests {
    private func words(_ spoken: [(String, Double)]) -> [Word] {
        spoken.map { Word($0.0, start: t($0.1), end: t($0.1 + 0.25)) }
    }

    @Test func breaksAtSentencesAndDropsFillers() {
        let w = words([("So", 10), ("um", 10.3), ("we", 10.6), ("ship", 10.9), ("Friday.", 11.2),
                       ("Then", 12), ("we", 12.3), ("celebrate", 12.6)])
        let cues = Captions.cues(w, in: CMTimeRange(start: t(10), end: t(20)))
        #expect(cues.map(\.text) == ["So we ship Friday.", "Then we celebrate"])
        // Times are from the clip's start.
        #expect(cues[0].start.time == t(0))
        #expect(cues[1].start.time == t(2))
        #expect(cues[0].end.time <= cues[1].start.time)
    }

    @Test func longRunsSplitIntoShortLines() {
        let w = words((0..<20).map { ("word\($0)", Double($0) * 0.3) })
        let cues = Captions.cues(w, in: CMTimeRange(start: .zero, end: t(10)))
        #expect(cues.count >= 3)
        #expect(cues.allSatisfy { $0.text.count <= 32 && $0.words.count <= 7 })
    }

    @Test func onlyWordsInsideTheClip() {
        let w = words([("before", 1), ("inside", 5), ("after", 9)])
        let cues = Captions.cues(w, in: CMTimeRange(start: t(4), end: t(8)))
        #expect(cues.map(\.text) == ["inside"])
    }
}
