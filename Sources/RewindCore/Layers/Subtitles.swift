import CoreMedia
import Foundation

/// Sidecar subtitle files for a clip's captions, so players and upload sites can show
/// them as real, switchable subtitles too (and even after a Fast export).
public enum Subtitles {
    public enum Format: String, Sendable, CaseIterable { case srt, vtt }

    /// The clip's caption cues inside its length, in order. Empty when it has none.
    public static func cues(of clip: Clip) -> [CaptionCue] {
        let duration = clip.duration
        return clip.layers.flatMap { layer -> [CaptionCue] in
            guard case .captions(let cues, _) = layer.content else { return [] }
            let range = layer.range(in: duration)
            return cues.compactMap { cue in
                let s = max(cue.start.time, range.start), e = min(cue.end.time, range.end)
                guard e > s else { return nil }
                return CaptionCue(words: cue.words, start: s, end: e)
            }
        }.sorted { $0.start.time < $1.start.time }
    }

    public static func text(_ cues: [CaptionCue], format: Format) -> String {
        var out = format == .vtt ? "WEBVTT\n\n" : ""
        for (i, cue) in cues.enumerated() {
            if format == .srt { out += "\(i + 1)\n" }
            out += "\(stamp(cue.start.time, format)) --> \(stamp(cue.end.time, format))\n\(cue.text)\n\n"
        }
        return out
    }

    /// 00:01:02,345 (SRT) or 00:01:02.345 (VTT), rounded to the millisecond.
    static func stamp(_ t: CMTime, _ format: Format) -> String {
        let ms = Int64((max(0, t.seconds) * 1000).rounded())
        let h = ms / 3_600_000, m = ms / 60_000 % 60, s = ms / 1000 % 60, f = ms % 1000
        return String(format: "%02lld:%02lld:%02lld%@%03lld", h, m, s, format == .srt ? "," : ".", f)
    }

    /// Writes `name.srt` beside `movie` when the clip has captions. Returns the file, if any.
    @discardableResult
    public static func writeSidecar(for clip: Clip, beside movie: URL, format: Format = .srt) throws -> URL? {
        let cues = cues(of: clip)
        guard !cues.isEmpty else { return nil }
        let url = movie.deletingPathExtension().appendingPathExtension(format.rawValue)
        try text(cues, format: format).write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
