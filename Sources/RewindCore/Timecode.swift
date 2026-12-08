import CoreMedia

public enum Timecode {
    /// `HH:MM:SS:FF` for a time at a given frame rate. Hours are dropped when zero.
    public static func string(_ time: CMTime, fps: Double) -> String {
        guard time.isValid, time.isNumeric, fps > 0 else { return "--:--:--" }
        let rate = max(1, Int(fps.rounded()))
        let totalFrames = max(0, Int((time.seconds * fps).rounded(.down)))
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
        CMTime(value: 1000, timescale: CMTimeScale(max(1, fps) * 1000))
    }
}
