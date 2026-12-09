import CoreMedia
import Foundation

/// What kind of video it is: decides which signals count and how long highlights run.
public enum HighlightPreset: String, CaseIterable, Sendable {
    case auto, sports, gaming, talk, vlog, meeting, music, kids

    /// How much each signal counts, and how long a highlight usually is.
    struct Weights: Sendable {
        /// Getting louder than the last half minute.
        var rise: Double
        /// Sound labels that mark a moment ("cheering": 1).
        var sounds: [String: Double]
        /// Lots of talking at once (a heated exchange, a punchline).
        var speech: Double
        /// Many cuts close together.
        var cuts: Double
        /// Typical length, and the share of it that comes before the peak.
        var seconds: Double
        var lead: Double
    }

    var weights: Weights {
        switch self {
        case .auto, .vlog:
            Weights(rise: 1, sounds: ["laughter": 1, "cheering": 1, "applause": 0.8, "crowd": 0.6, "screaming": 0.6,
                                      "whistling": 0.4, "gasp": 0.6],
                    speech: 0.2, cuts: 0.3, seconds: 15, lead: 0.65)
        case .sports:
            Weights(rise: 1.2, sounds: ["cheering": 1.2, "crowd": 1, "applause": 0.8, "whistle": 0.6, "screaming": 0.8,
                                        "booing": 0.6, "chant": 0.6],
                    speech: 0.1, cuts: 0.4, seconds: 20, lead: 0.75)
        case .gaming:
            Weights(rise: 1.2, sounds: ["screaming": 1, "laughter": 1, "explosion": 0.8, "gunshot": 0.5, "cheering": 0.8, "shout": 0.8],
                    speech: 0.3, cuts: 0.2, seconds: 20, lead: 0.7)
        case .talk:
            Weights(rise: 0.6, sounds: ["laughter": 1.2, "applause": 1, "cheering": 0.6, "gasp": 0.6],
                    speech: 0.6, cuts: 0.1, seconds: 30, lead: 0.7)
        case .meeting:
            Weights(rise: 0.4, sounds: ["laughter": 1, "applause": 1],
                    speech: 0.8, cuts: 0, seconds: 45, lead: 0.6)
        case .music:
            Weights(rise: 1, sounds: ["cheering": 1, "applause": 1, "crowd": 0.6, "screaming": 0.6],
                    speech: 0, cuts: 0.6, seconds: 30, lead: 0.5)
        case .kids:
            Weights(rise: 0.8, sounds: ["laughter": 1.2, "baby_laughter": 1.2, "giggle": 1.2, "dog": 0.6, "cat": 0.6,
                                        "screaming": 0.4, "cheering": 0.6],
                    speech: 0.2, cuts: 0.2, seconds: 12, lead: 0.6)
        }
    }

    /// For `.auto`: a guess from what was heard.
    static func guess(_ index: MediaIndex) -> HighlightPreset {
        let sounds = index.sounds ?? []
        func seconds(_ labels: Set<String>) -> Double {
            sounds.filter { labels.contains($0.label) }.reduce(0) { $0 + ($1.end.time - $1.start.time).seconds }
        }
        let total = max(1, index.duration.time.seconds)
        let speech = (index.words?.count ?? 0) > Int(total / 3) // more than one word every 3 s
        if seconds(["cheering", "crowd", "chant", "booing"]) > total * 0.02 { return .sports }
        if seconds(["music", "singing", "guitar", "drum"]) > total * 0.3 { return .music }
        if speech, seconds(["laughter"]) > 2 { return .talk }
        if speech { return .meeting }
        return .vlog
    }
}

/// A moment worth keeping, found from the index without a model.
public struct Highlight: Sendable, Equatable {
    public var start: CMTime
    public var end: CMTime
    /// The loudest, most eventful instant inside it.
    public var peak: CMTime
    /// 0...1 against this video's best moment.
    public var score: Double
    /// Why: "Laughter", "Cheering", "Gets loud", "Fast cuts", "Lots of talk".
    public var reason: String
    /// A clip name: the sentence said at the peak, or the reason.
    public var title: String
    public var range: CMTimeRange { CMTimeRange(start: start, end: end) }
}

/// Scores every half second of a video from its index (loudness rise, reaction sounds,
/// bursts of speech, fast cuts), then picks peaks, opens a window around each that
/// starts on a cut or a sentence, and drops overlaps. All on device, in milliseconds.
public enum Highlights {
    /// Score bins per second.
    static let binsPerSecond = 2

    /// One score per half second, 0...1, for the heat strip and for picking peaks.
    public static func curve(_ index: MediaIndex, preset: HighlightPreset = .auto) -> [Float] {
        let p = preset == .auto ? HighlightPreset.guess(index) : preset
        return scores(index, p.weights).combined.map(Float.init)
    }

    /// The best `count` highlights, or as many as fit in `totalSeconds`, best first.
    public static func detect(_ index: MediaIndex, preset: HighlightPreset = .auto, count: Int? = nil,
                              totalSeconds: Double? = nil, seconds: Double? = nil) -> [Highlight] {
        let chosen = preset == .auto ? HighlightPreset.guess(index) : preset
        let w = chosen.weights
        let s = scores(index, w)
        let bins = s.combined
        guard !bins.isEmpty, let best = bins.max(), best > 0 else { return [] }

        let length = max(3, min(120, seconds ?? w.seconds))
        let limit = totalSeconds != nil ? 100 : max(1, min(50, count ?? 5))
        // A peak has to stand out from the video's own typical level.
        let mean = bins.reduce(0, +) / Double(bins.count)
        let sd = (bins.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(bins.count)).squareRoot()
        let floor = max(0.12 * best, mean + 0.5 * sd)

        let sentences = index.words.map { IndexSearch.sentences($0) } ?? []
        let shots = index.shots?.map(\.time) ?? []
        let duration = index.duration.time
        let gap = CMTime(seconds: length / 2, preferredTimescale: 600)
        var taken: [CMTimeRange] = []
        var out: [Highlight] = []
        var total = 0.0

        for bin in bins.indices.sorted(by: { bins[$0] > bins[$1] }) {
            guard bins[bin] >= floor, out.count < limit else { break }
            let peak = time(ofBin: bin)
            // The tail of a moment already taken is the same moment, not a new one.
            guard !taken.contains(where: { $0.start - gap <= peak && peak <= $0.end + gap }) else { continue }
            var range = window(around: peak, length: length, lead: w.lead, sentences: sentences, shots: shots, duration: duration)
            // Trim against highlights already chosen instead of overlapping them.
            for t in taken where t.intersection(range).duration > .zero {
                if t.start > peak { range = CMTimeRange(start: range.start, end: min(range.end, t.start)) }
                else { range = CMTimeRange(start: max(range.start, t.end), end: range.end) }
            }
            guard range.duration.seconds >= min(3, length / 2) else { continue }
            if let totalSeconds, total + range.duration.seconds > totalSeconds * 1.1, !out.isEmpty { continue }
            let reason = s.reason(at: bin, w)
            let sentence = sentences.first { $0.start <= peak && peak <= $0.end }
                ?? sentences.first { $0.start >= range.start && $0.start <= peak }
            out.append(Highlight(start: range.start, end: range.end, peak: peak, score: bins[bin] / best,
                                 reason: reason, title: title(sentence?.text, reason: reason)))
            taken.append(range)
            total += range.duration.seconds
            if let totalSeconds, total >= totalSeconds * 0.9 { break }
        }
        return out
    }

    // MARK: Scoring

    struct Signals {
        var rise: [Double]
        var sound: [Double]
        var soundLabel: [String?]
        var speech: [Double]
        var cuts: [Double]
        var combined: [Double]

        /// The signal that contributed most at `bin`, in words.
        func reason(at bin: Int, _ w: HighlightPreset.Weights) -> String {
            let parts: [(Double, String)] = [
                (sound[bin] * 1.1, soundLabel[bin].map { $0.replacingOccurrences(of: "_", with: " ").capitalized } ?? "Reaction"),
                (rise[bin] * w.rise, "Gets loud"),
                (speech[bin] * w.speech, "Lots of talk"),
                (cuts[bin] * w.cuts, "Fast cuts"),
            ]
            return parts.max { $0.0 < $1.0 }!.1
        }
    }

    static func scores(_ index: MediaIndex, _ w: HighlightPreset.Weights) -> Signals {
        let seconds = index.duration.time.seconds
        let n = seconds.isFinite && seconds > 0 ? Int((seconds * Double(binsPerSecond)).rounded(.up)) : 0
        var s = Signals(rise: Array(repeating: 0, count: n), sound: Array(repeating: 0, count: n),
                        soundLabel: Array(repeating: nil, count: n), speech: Array(repeating: 0, count: n),
                        cuts: Array(repeating: 0, count: n), combined: Array(repeating: 0, count: n))
        guard n > 0 else { return s }

        // Loudness: how far above the last 30 s it is, as a share of that baseline.
        if let loud = index.loudness, let rate = index.loudnessPerSecond, rate > 0, !loud.isEmpty {
            var prefix = [0.0]
            prefix.reserveCapacity(loud.count + 1)
            for v in loud { prefix.append(prefix.last! + Double(v)) }
            let baseline = 30 * rate
            for b in 0..<n {
                let i = min(loud.count - 1, b * rate / binsPerSecond)
                let lo = max(0, i - baseline), hi = i
                let base = hi > lo ? (prefix[hi] - prefix[lo]) / Double(hi - lo) : Double(loud[i])
                let level = Double(loud[i])
                s.rise[b] = min(1, max(0, (level - base) / (base + 0.02)) / 1.5)
            }
        }

        // Reaction sounds, weighted by the preset and how sure the classifier was.
        for e in index.sounds ?? [] {
            guard let weight = w.sounds[e.label]
                ?? w.sounds.keys.sorted().first(where: { e.label.contains($0) }).flatMap({ w.sounds[$0] }) else { continue }
            let value = min(1, weight * e.confidence)
            let first = bin(of: e.start.time, n)
            for b in first...max(first, bin(of: e.end.time, n)) where value > s.sound[b] {
                s.sound[b] = value
                s.soundLabel[b] = e.label
            }
        }

        // Speech: words per second against a brisk 3.5.
        for word in index.words ?? [] { s.speech[bin(of: word.start.time, n)] += 1 }
        for b in 0..<n { s.speech[b] = min(1, s.speech[b] * Double(binsPerSecond) / 3.5) }

        // Cuts: how many in the 10 s around, three or more is fast.
        if let shots = index.shots, !shots.isEmpty {
            var count = Array(repeating: 0.0, count: n)
            for cut in shots { count[bin(of: cut.time, n)] += 1 }
            let reach = 5 * binsPerSecond
            var running = count.prefix(reach).reduce(0, +)
            for b in 0..<n {
                if b + reach < n { running += count[b + reach] }
                if b - reach - 1 >= 0 { running -= count[b - reach - 1] }
                s.cuts[b] = min(1, running / 3)
            }
        }

        let sum = w.rise + 1 + w.speech + w.cuts
        let raw = (0..<n).map { b in (w.rise * s.rise[b] + s.sound[b] + w.speech * s.speech[b] + w.cuts * s.cuts[b]) / sum }
        s.combined = smooth(raw, radius: 2 * binsPerSecond)
        return s
    }

    /// A centred moving average, so one loud frame isn't a highlight.
    static func smooth(_ v: [Double], radius: Int) -> [Double] {
        guard v.count > 1, radius > 0 else { return v }
        var prefix = [0.0]
        for x in v { prefix.append(prefix.last! + x) }
        return v.indices.map { i in
            let lo = max(0, i - radius), hi = min(v.count, i + radius + 1)
            return (prefix[hi] - prefix[lo]) / Double(hi - lo)
        }
    }

    static func bin(of t: CMTime, _ n: Int) -> Int {
        let s = t.seconds
        guard s.isFinite else { return 0 }
        return min(n - 1, max(0, Int(s * Double(binsPerSecond))))
    }

    static func time(ofBin b: Int) -> CMTime {
        CMTime(value: Int64(b) * 300 + 150, timescale: Int32(300 * binsPerSecond)) // the middle of the bin
    }

    // MARK: Edges

    /// `length` around `peak`, most of it before (the build-up), starting on a cut or at
    /// the start of a sentence when one is close, ending at the end of a sentence.
    static func window(around peak: CMTime, length: Double, lead: Double, sentences: [Sentence],
                       shots: [CMTime], duration: CMTime) -> CMTimeRange {
        let reach = CMTime(seconds: min(4, length * 0.25), preferredTimescale: 600)
        var start = max(.zero, peak - CMTime(seconds: length * lead, preferredTimescale: 600))
        var end = peak + CMTime(seconds: length * (1 - lead), preferredTimescale: 600)
        if duration > .zero { end = min(end, duration) }

        if let s = sentences.first(where: { $0.start < start && start < $0.end }), start - s.start <= reach {
            start = s.start
        } else if let cut = shots.last(where: { $0 <= start && start - $0 <= reach }) ?? shots.first(where: { $0 > start && $0 - start <= reach && $0 < peak }) {
            start = cut
        }
        if let s = sentences.first(where: { $0.start < end && end < $0.end }), s.end - end <= reach {
            end = s.end + CMTime(value: 1, timescale: 4)
            if duration > .zero { end = min(end, duration) }
        }
        return CMTimeRange(start: start, end: max(end, start))
    }

    static func title(_ sentence: String?, reason: String) -> String {
        guard let sentence, !sentence.isEmpty else { return reason }
        let words = sentence.split(separator: " ")
        let short = words.prefix(7).joined(separator: " ")
        return words.count > 7 ? short + "…" : short
    }
}
