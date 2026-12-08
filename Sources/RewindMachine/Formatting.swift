import CoreMedia
import RewindCore

/// Display-only formats from the design. Times stay `CMTime`; these only make strings.
extension Timecode {
    /// `MM:SS.hh` (hundredths), e.g. `01:02.40`, for places with no frame rate at hand
    /// (sidebar rows of clips from other files). Hours appear when needed.
    static func clock(_ time: CMTime) -> String {
        guard time.isValid, time.isNumeric else { return "--:--.--" }
        let hundredths = max(0, Int((time.seconds * 100).rounded(.down)))
        let h = hundredths / 360_000, m = (hundredths / 6_000) % 60, s = (hundredths / 100) % 60, f = hundredths % 100
        return h > 0
            ? String(format: "%d:%02d:%02d.%02d", h, m, s, f)
            : String(format: "%02d:%02d.%02d", m, s, f)
    }

    /// Ruler labels: `MM:SS`, or `H:MM:SS` past an hour.
    static func ruler(seconds: Double) -> String {
        let t = max(0, Int(seconds.rounded()))
        let h = t / 3600, m = (t / 60) % 60, s = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    /// Selection length, e.g. `14.8s` or `2:05`.
    static func seconds(_ time: CMTime) -> String {
        guard time.isValid, time.isNumeric else { return "–" }
        let t = max(0, time.seconds)
        return t < 60 ? String(format: "%.1fs", t) : duration(time)
    }
}
