import CoreMedia

public enum Timecode {
    /// `HH:MM:SS:FF` for a time at a given frame rate. Hours are dropped when zero.
    public static func string(_ time: CMTime, fps: Double) -> String {
        guard time.isValid, time.isNumeric, fps > 0 else { return "--:--:--" }
        let rate = max(1, Int(fps.rounded()))
        // Counted in the frame's own timescale, so a time exactly on a frame never floors
        // to the one before (Double math on 29.97 does).
        let frame = Timecode.frame(fps: fps)
        let scaled = CMTimeConvertScale(time, timescale: frame.timescale, method: .roundTowardNegativeInfinity)
        let totalFrames = max(0, Int(scaled.value / frame.value))
        let frames = totalFrames % rate
        let totalSeconds = totalFrames / rate
        let s = totalSeconds % 60, m = (totalSeconds / 60) % 60, h = totalSeconds / 3600
        return h > 0
            ? String(format: "%d:%02d:%02d:%02d", h, m, s, frames)
            : String(format: "%02d:%02d:%02d", m, s, frames)
    }

    /// Short human duration for the sidebar, e.g. `0:07.4` or `12:03`.
    public static func duration(_ time: CMTime) -> String {
        guard time.isValid, time.isNumeric else { return "–" }
        let t = max(0, time.seconds)
        let m = Int(t) / 60
        let s = t - Double(m * 60)
        return t < 60 ? String(format: "%d:%04.1f", m, s) : String(format: "%d:%02d", m, Int(s))
    }

    /// Duration of one frame at `fps`, in a timescale that represents it exactly.
    public static func frame(fps: Double) -> CMTime {
        // Rounded: 29.97 as a Float is 29.96999…, which would truncate to a 29969 timescale.
        CMTime(value: 1000, timescale: CMTimeScale((max(1, fps) * 1000).rounded()))
    }
}

// MARK: Typed timecode

extension Timecode {
    /// `HH:MM:SS:FF` with hours always shown, so what an editable field displays parses
    /// back to the same frame (three fields on their own read as `H:MM:SS`).
    public static func editable(_ time: CMTime, fps: Double) -> String {
        let s = string(time, fps: fps)
        return s.filter { $0 == ":" }.count == 2 ? "00:" + s : s
    }

    /// Reads a time someone typed. Accepts, with any number of digits in the first field:
    /// - seconds: `83`, `83.5`
    /// - `M:SS` and `MM:SS.fff`: `1:23`, `01:23.40` (the sidebar's format)
    /// - `H:MM:SS` and `H:MM:SS.fff`: `1:02:03`, `01:02:03.500`
    /// - `HH:MM:SS:FF` frames at `fps` (`;` also works before the frames): `01:02:03:12`
    /// Returns nil for anything else, including out-of-range fields like `1:75` or a frame
    /// number past the rate. Decimal input is exact (`.5` is 1/2 s, not a rounded double).
    public static func parse(_ text: String, fps: Double) -> CMTime? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, fps > 0 else { return nil }

        var fields = trimmed.replacingOccurrences(of: ";", with: ":")
            .split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard (1...4).contains(fields.count) else { return nil }

        // A fraction may only end a seconds field (never with frames).
        var fraction: (value: Int64, scale: Int64)?
        if let dot = fields[fields.count - 1].firstIndex(of: ".") {
            guard fields.count <= 3 else { return nil }
            let last = fields[fields.count - 1]
            let digits = String(last[last.index(after: dot)...])
            guard digits.count <= 6, digits.allSatisfy(\.isASCIIDigit) else { return nil }
            fields[fields.count - 1] = String(last[..<dot])
            if fields[fields.count - 1].isEmpty, fields.count == 1 { fields[0] = "0" } // ".5"
            if !digits.isEmpty {
                var scale: Int64 = 1
                for _ in digits { scale *= 10 }
                fraction = (Int64(digits)!, scale)
            }
        }

        var numbers: [Int64] = []
        for field in fields {
            guard !field.isEmpty, field.count <= 9, field.allSatisfy(\.isASCIIDigit),
                  let n = Int64(field) else { return nil }
            numbers.append(n)
        }

        let rate = Int64(max(1, fps.rounded()))
        let frames: Int64?
        if numbers.count == 4 {
            frames = numbers.removeLast()
            guard frames! < rate else { return nil }
        } else {
            frames = nil
        }
        // Every field after the first is base 60.
        guard numbers.dropFirst().allSatisfy({ $0 < 60 }) else { return nil }
        let seconds = numbers.reduce(Int64(0)) { $0 * 60 + $1 }

        if let frames {
            // Same non-drop counting as `string(_:fps:)`: timecode seconds hold `rate` frames.
            let frame = Timecode.frame(fps: fps)
            return CMTime(value: (seconds * rate + frames) * frame.value, timescale: frame.timescale)
        }
        if let fraction {
            return CMTime(value: seconds * fraction.scale + fraction.value, timescale: CMTimeScale(fraction.scale))
        }
        return CMTime(value: seconds, timescale: 1)
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
