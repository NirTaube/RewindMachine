import CoreMedia
import Foundation
import RewindCore

/// Caption cues for a stretch of video, from the transcript's word timings: short lines
/// that break at sentence ends and pauses, with filler words left out of the text.
public enum Captions {
    static let fillers: Set<String> = ["um", "uh", "erm", "er", "uhm", "hmm", "mm"]

    /// Cues for `range` of the source, with times relative to `range.start`.
    public static func cues(_ words: [Word], in range: CMTimeRange, maxCharacters: Int = 32, maxWords: Int = 7,
                            pause: CMTime = CMTime(value: 6, timescale: 10)) -> [CaptionCue] {
        let inside = words.filter { $0.end.time > range.start && $0.start.time < range.end }
        var cues: [CaptionCue] = []
        var line: [CaptionCue.Word] = []
        var characters = 0

        func flush(until end: CMTime?) {
            guard let first = line.first, let last = line.last else { return }
            // Hold the caption a moment after the last word, but not into the next one.
            var stop = last.end.time + CMTime(value: 3, timescale: 10)
            if let end { stop = min(stop, end) }
            stop = min(stop, range.duration)
            cues.append(CaptionCue(words: line, start: first.start.time, end: max(stop, last.end.time)))
            line = []
            characters = 0
        }

        for (i, w) in inside.enumerated() {
            let bare = w.text.lowercased().trimmingCharacters(in: .punctuationCharacters)
            let start = max(.zero, w.start.time - range.start)
            let end = min(range.duration, w.end.time - range.start)
            if !fillers.contains(bare) {
                if !line.isEmpty, characters + w.text.count + 1 > maxCharacters || line.count >= maxWords {
                    flush(until: start)
                }
                line.append(CaptionCue.Word(w.text, start: start, end: max(start, end)))
                characters += w.text.count + (line.count > 1 ? 1 : 0)
            }
            let next = i + 1 < inside.count ? inside[i + 1] : nil
            let endsSentence = w.text.last.map { ".?!".contains($0) } ?? false
            let gap = next.map { $0.start.time - w.end.time >= pause } ?? true
            if endsSentence || gap {
                flush(until: next.map { max(.zero, $0.start.time - range.start) })
            }
        }
        flush(until: nil)
        return cues
    }
}
