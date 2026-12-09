import CoreMedia
import Foundation

/// A sentence of the transcript: what the Ask bar quotes and what quote clips snap to.
public struct Sentence: Sendable, Equatable {
    public var text: String
    public var start: CMTime
    public var end: CMTime
    /// Indexes into `MediaIndex.words`.
    public var words: Range<Int>
}

/// Something worth clipping that a search found.
public struct Moment: Sendable, Equatable {
    public enum Kind: String, Sendable { case speech, sound }
    public var kind: Kind
    public var start: CMTime
    public var end: CMTime
    /// The sentence said, or the sound's name.
    public var text: String
    /// 0...1, higher is a better match.
    public var score: Double
}

public enum IndexSearch {
    // MARK: Sentences

    /// Words grouped into sentences: split at end punctuation, at a pause of `pause`
    /// or longer, and after `maxWords` words so a run-on monologue still splits.
    public static func sentences(_ words: [Word], pause: CMTime = CMTime(value: 7, timescale: 10),
                                 maxWords: Int = 30) -> [Sentence] {
        var out: [Sentence] = []
        var first = 0
        for i in words.indices {
            let last = i == words.count - 1
            let ends = words[i].text.last.map { ".?!".contains($0) } ?? false
            let gap = last ? false : words[i + 1].start.time - words[i].end.time >= pause
            if last || ends || gap || i - first + 1 >= maxWords {
                let slice = words[first...i]
                out.append(Sentence(text: slice.map(\.text).joined(separator: " "),
                                    start: slice.first!.start.time, end: slice.last!.end.time, words: first..<(i + 1)))
                first = i + 1
            }
        }
        return out
    }

    // MARK: Search

    /// Speech and sound moments for `query`, best first, then by time.
    public static func search(_ query: String, in index: MediaIndex, limit: Int = 20) -> [Moment] {
        let found = searchSpeech(query, in: index) + searchSounds(query, in: index)
        return Array(found.sorted { $0.score != $1.score ? $0.score > $1.score : $0.start < $1.start }.prefix(limit))
    }

    /// Sentences that say `query`: the exact phrase scores 1, otherwise sentences that
    /// contain most of its meaningful words score by how many.
    public static func searchSpeech(_ query: String, in index: MediaIndex) -> [Moment] {
        guard let words = index.words, !words.isEmpty else { return [] }
        let q = tokens(query)
        guard !q.isEmpty else { return [] }
        let keywords = q.filter { !stopWords.contains($0) }
        var moments: [Moment] = []
        for s in sentences(words) {
            let t = tokens(s.text)
            let score: Double
            if contains(t, phrase: q) {
                score = 1
            } else if !keywords.isEmpty {
                let hit = keywords.filter { k in t.contains { $0 == k || ($0.count > 3 && $0.hasPrefix(k)) } }.count
                guard hit > 0, Double(hit) / Double(keywords.count) >= 0.5 else { continue }
                score = 0.4 + 0.5 * Double(hit) / Double(keywords.count)
            } else { continue }
            moments.append(Moment(kind: .speech, start: s.start, end: s.end, text: s.text, score: score))
        }
        return moments
    }

    /// Sound events that match a word in `query` ("laugh", "funny", "cheer", "goal", "clap"…).
    public static func searchSounds(_ query: String, in index: MediaIndex) -> [Moment] {
        guard let sounds = index.sounds, !sounds.isEmpty else { return [] }
        let q = Set(tokens(query))
        var labels: Set<String> = []
        for (word, wanted) in soundSynonyms where q.contains(word) { labels.formUnion(wanted) }
        for token in q where token.count > 3 { labels.insert(token) }
        guard !labels.isEmpty else { return [] }
        return sounds.compactMap { e in
            let matches = labels.contains(e.label) || labels.contains { e.label.contains($0) }
            guard matches else { return nil }
            return Moment(kind: .sound, start: e.start.time, end: e.end.time, text: e.displayName,
                          score: 0.5 + 0.4 * e.confidence)
        }
    }

    /// Plain words people use, mapped to SoundAnalysis labels.
    static let soundSynonyms: [String: Set<String>] = [
        "laugh": ["laughter", "giggling", "belly_laugh", "chuckle_chortle", "snicker"],
        "laughs": ["laughter", "giggling", "belly_laugh", "chuckle_chortle", "snicker"],
        "laughing": ["laughter", "giggling", "belly_laugh", "chuckle_chortle", "snicker"],
        "funny": ["laughter", "giggling", "belly_laugh", "chuckle_chortle"],
        "funniest": ["laughter", "giggling", "belly_laugh", "chuckle_chortle"],
        "cheer": ["cheering", "crowd", "applause", "yell"],
        "cheering": ["cheering", "crowd", "applause"],
        "crowd": ["crowd", "cheering", "applause", "chatter"],
        "goal": ["cheering", "crowd", "applause", "whistling", "air_horn"],
        "goals": ["cheering", "crowd", "applause", "whistling", "air_horn"],
        "applause": ["applause", "clapping", "cheering"],
        "clap": ["applause", "clapping"],
        "clapping": ["applause", "clapping"],
        "music": ["music", "singing", "guitar", "piano", "drum", "drum_kit"],
        "song": ["music", "singing"],
        "singing": ["singing", "choir"],
        "scream": ["screaming", "shout", "yell"],
        "screaming": ["screaming", "shout", "yell"],
        "whistle": ["whistling", "whistle"],
        "dog": ["dog", "dog_bark", "dog_bow_wow", "dog_growl", "dog_whimper"],
        "cat": ["cat", "cat_meow", "cat_purr"],
        "baby": ["baby_crying", "baby_laughter"],
        "explosion": ["explosion", "fireworks", "boom", "gunshot_gunfire"],
        "fireworks": ["fireworks", "firecracker"],
        "car": ["car_horn", "car_passing_by", "engine", "vehicle_skidding", "race_car"],
        "crash": ["crash", "glass_breaking", "vehicle_skidding"],
    ]

    // MARK: Clip edges

    /// Where a clip of `moment` should start and end: a little before and after it,
    /// starting on a shot cut if one is just before, and inside the video.
    public static func clipRange(for moment: Moment, in index: MediaIndex,
                                 before: CMTime = CMTime(value: 1, timescale: 4),
                                 after: CMTime = CMTime(value: 2, timescale: 5)) -> CMTimeRange {
        var start = max(.zero, moment.start - before)
        var end = moment.end + after
        if moment.kind == .sound {
            // A roar or a laugh is the reaction: show what caused it.
            start = max(.zero, moment.start - CMTime(value: 6, timescale: 1))
            end = moment.end + CMTime(value: 1, timescale: 1)
        }
        if let shots = index.shots {
            let reach = CMTime(value: 1, timescale: 2)
            if let cut = shots.map(\.time).last(where: { $0 <= moment.start && moment.start - $0 <= reach + before }) {
                start = cut
            }
        }
        let duration = index.duration.time
        if duration > .zero { end = min(end, duration) }
        return CMTimeRange(start: start, end: max(end, start))
    }

    // MARK: Transcript text

    /// "[01:02] Sentence." lines between `from` and `to`, at most `limit` characters.
    public static func transcript(_ index: MediaIndex, from: CMTime? = nil, to: CMTime? = nil,
                                  limit: Int = 20_000) -> String {
        guard let words = index.words else { return "" }
        var out = ""
        for s in sentences(words) {
            if let from, s.end < from { continue }
            if let to, s.start > to { break }
            let line = "[\(stamp(s.start))] \(s.text)\n"
            if out.count + line.count > limit { out += "…\n"; break }
            out += line
        }
        return out
    }

    /// "1:02" or "1:02:03" with tenths, for quoting times to people and models.
    public static func stamp(_ t: CMTime) -> String {
        let total = max(0, t.seconds)
        let h = Int(total) / 3600, m = (Int(total) / 60) % 60
        let s = total - Double(h * 3600 + m * 60)
        return h > 0 ? String(format: "%d:%02d:%04.1f", h, m, s) : String(format: "%d:%04.1f", m, s)
    }

    // MARK: Tokens

    static func tokens(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    private static func contains(_ haystack: [String], phrase: [String]) -> Bool {
        guard !phrase.isEmpty, haystack.count >= phrase.count else { return false }
        for i in 0...(haystack.count - phrase.count) where Array(haystack[i..<(i + phrase.count)]) == phrase {
            return true
        }
        return false
    }

    static let stopWords: Set<String> = [
        "a", "an", "the", "and", "or", "but", "of", "to", "in", "on", "at", "for", "with", "is", "it", "its",
        "this", "that", "was", "were", "be", "where", "when", "what", "who", "he", "she", "they", "we", "i",
        "you", "says", "said", "say", "talks", "about", "part", "bit", "clip", "moment", "find", "me", "my",
    ]
}
