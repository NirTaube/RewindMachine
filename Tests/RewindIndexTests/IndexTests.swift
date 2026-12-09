import CoreMedia
import Foundation
import Testing
@testable import RewindIndex

private func t(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }

/// "We are shipping Friday. Then we celebrate." with a pause, plus a laugh and a cut.
private func sampleIndex() -> MediaIndex {
    var index = MediaIndex(sourcePath: "/tmp/talk.mov", key: "k", duration: t(60))
    let spoken: [(String, Double)] = [("We", 10), ("are", 10.3), ("shipping", 10.6), ("Friday.", 11.1),
                                      ("Then", 13), ("we", 13.3), ("celebrate", 13.6)]
    index.words = spoken.map { Word($0.0, start: t($0.1), end: t($0.1 + 0.3)) }
    index.sounds = [SoundEvent("laughter", start: t(20), end: t(22), confidence: 0.9)]
    index.shots = [t(9.8), t(30)].map(IndexTime.init)
    return index
}

@Suite struct SentenceTests {
    @Test func splitsOnPunctuationAndPauses() {
        let s = IndexSearch.sentences(sampleIndex().words!)
        #expect(s.map(\.text) == ["We are shipping Friday.", "Then we celebrate"])
        #expect(s[0].start == t(10))
        #expect(s[1].words == 4..<7)
    }

    @Test func transcriptHasTimestamps() {
        let text = IndexSearch.transcript(sampleIndex())
        #expect(text.hasPrefix("[0:10.0] We are shipping Friday."))
    }
}

@Suite struct SearchTests {
    @Test func exactPhraseScoresHighest() {
        let found = IndexSearch.search("shipping friday", in: sampleIndex())
        #expect(found.first?.kind == .speech)
        #expect(found.first?.score == 1)
        #expect(found.first?.text == "We are shipping Friday.")
    }

    @Test func keywordsFindTheSentence() {
        let found = IndexSearch.searchSpeech("the part where they celebrate", in: sampleIndex())
        #expect(found.map(\.text) == ["Then we celebrate"])
    }

    @Test func plainWordsFindSounds() {
        let found = IndexSearch.search("funniest bits", in: sampleIndex())
        #expect(found.first?.kind == .sound)
        #expect(found.first?.text == "laughter")
    }

    @Test func nothingForNoise() {
        #expect(IndexSearch.search("zebra", in: sampleIndex()).isEmpty)
    }

    @Test func clipsStartOnANearbyCut() {
        let index = sampleIndex()
        let m = IndexSearch.searchSpeech("shipping friday", in: index)[0]
        let range = IndexSearch.clipRange(for: m, in: index)
        #expect(range.start == t(9.8))
        #expect(range.end > m.end)
    }

    @Test func reactionsGetALeadIn() {
        let index = sampleIndex()
        let laugh = IndexSearch.searchSounds("laugh", in: index)[0]
        let range = IndexSearch.clipRange(for: laugh, in: index)
        #expect(range.start == t(14))
        #expect(range.end == t(23))
    }
}

@Suite struct SoundMergeTests {
    @Test func mergesNeighboursAndDropsWeakOrBoring() {
        let windows = [
            SoundWindow(label: "applause", start: t(0), end: t(1), confidence: 0.8),
            SoundWindow(label: "applause", start: t(1.5), end: t(2.5), confidence: 0.95),
            SoundWindow(label: "applause", start: t(10), end: t(11), confidence: 0.7),
            SoundWindow(label: "speech", start: t(3), end: t(4), confidence: 0.99),
            SoundWindow(label: "laughter", start: t(5), end: t(6), confidence: 0.3),
        ]
        let events = SoundEvents.merge(windows)
        #expect(events.count == 2)
        #expect(events[0].end.time == t(2.5))
        #expect(events[0].confidence == 0.95)
    }
}

@Suite struct IndexStorageTests {
    @Test func partsReadFromText() {
        #expect(IndexParts(text: "all") == .all)
        #expect(IndexParts(text: "speech, sounds") == [.speech, .sounds])
        #expect(IndexParts(text: "nonsense") == nil)
    }

    @Test func roundTripsOnDisk() throws {
        let store = IndexStore(folder: URL.temporaryDirectory.appending(path: "index-\(UUID())"))
        let index = sampleIndex()
        try store.save(index)
        let back = try #require(store.load("k"))
        #expect(back.words == index.words)
        #expect(back.parts == .all)
        store.delete("k")
        #expect(store.load("k") == nil)
    }

    @Test func loudnessIsRMSPerBucket() {
        var meter = LoudnessMeter(sampleRate: 8, perSecond: 4) // 2 samples per bucket
        meter.add(samples: [1, -1, 0, 0, 0.5])
        #expect(meter.levels == [1, 0])
    }
}
