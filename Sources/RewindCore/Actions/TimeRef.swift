import CoreMedia

/// A time as a person or a model says it: "01:02:40", "83.5", "f120", "playhead",
/// "in", "out-12f", "-10s". `TimeResolver` turns it into a frame-exact `CMTime` for the
/// open source, so nothing an AI types is ever stored as a `Double`.
public indirect enum TimeRef: Sendable, Equatable, CustomStringConvertible {
    /// Anything `Timecode.parse` reads: seconds, `M:SS`, `H:MM:SS.fff`, `HH:MM:SS:FF`.
    case timecode(String)
    /// A frame number from the start.
    case frame(Int64)
    case playhead, inPoint, outPoint, start, end
    /// `base` moved by a number of frames.
    case offsetFrames(TimeRef, Int64)
    /// `base` moved by a timecode amount (`"5"`, `"0.5"`, `"1:00"`); `negative` moves back.
    case offsetTime(TimeRef, String, negative: Bool)

    /// Reads the text forms above. Returns nil for anything it does not understand.
    public init?(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !t.isEmpty else { return nil }

        // An offset: "in+12f", "playhead-5s", or a bare "-10s" from the playhead.
        if let signIndex = t.lastIndex(where: { $0 == "+" || $0 == "-" }) {
            let baseText = String(t[..<signIndex])
            let amount = String(t[t.index(after: signIndex)...])
            let negative = t[signIndex] == "-"
            let base: TimeRef
            if baseText.isEmpty { base = .playhead } else {
                guard let b = TimeRef(baseText) else { return nil }
                base = b
            }
            if amount.hasSuffix("f"), let n = Int64(amount.dropLast()) {
                self = .offsetFrames(base, negative ? -n : n)
            } else {
                let plain = amount.hasSuffix("s") ? String(amount.dropLast()) : amount
                guard !plain.isEmpty, Timecode.parse(plain, fps: 30) != nil else { return nil }
                self = .offsetTime(base, plain, negative: negative)
            }
            return
        }

        switch t {
        case "playhead", "now", "here", "current": self = .playhead
        case "in", "inpoint", "mark-in": self = .inPoint
        case "out", "outpoint", "mark-out": self = .outPoint
        case "start", "beginning": self = .start
        case "end": self = .end
        default:
            if t.hasPrefix("frame:"), let n = Int64(t.dropFirst(6)) { self = .frame(n) }
            else if t.hasPrefix("f"), let n = Int64(t.dropFirst()) { self = .frame(n) }
            else {
                let plain = t.hasSuffix("s") ? String(t.dropLast()) : t
                guard Timecode.parse(plain, fps: 30) != nil else { return nil }
                self = .timecode(plain)
            }
        }
    }

    public var description: String {
        switch self {
        case .timecode(let s): s
        case .frame(let n): "f\(n)"
        case .playhead: "playhead"
        case .inPoint: "in"
        case .outPoint: "out"
        case .start: "start"
        case .end: "end"
        case .offsetFrames(let b, let n): "\(b)\(n < 0 ? "-" : "+")\(abs(n))f"
        case .offsetTime(let b, let s, let negative): "\(b)\(negative ? "-" : "+")\(s)s"
        }
    }
}

/// What a `TimeRef` is resolved against: the open source and the player's state.
public struct TimeContext: Sendable {
    public var playhead: CMTime
    public var inPoint: CMTime?
    public var outPoint: CMTime?
    /// `.zero` while unknown; then nothing is clamped at the end.
    public var duration: CMTime
    public var fps: Double

    public init(playhead: CMTime, inPoint: CMTime? = nil, outPoint: CMTime? = nil, duration: CMTime, fps: Double) {
        self.playhead = playhead
        self.inPoint = inPoint
        self.outPoint = outPoint
        self.duration = duration
        self.fps = fps
    }
}

public enum TimeResolveError: Error, Equatable, CustomStringConvertible {
    case unreadable(String)
    case noMark(String)
    case noDuration

    public var description: String {
        switch self {
        case .unreadable(let s): "Can't read \"\(s)\" as a time."
        case .noMark(let m): "There is no \(m) mark set."
        case .noDuration: "The length of the video isn't known yet."
        }
    }
}

public enum TimeResolver {
    /// The time `ref` names, clamped to the source. Typed timecodes land on the nearest
    /// frame; the playhead and marks are used exactly as they are.
    public static func resolve(_ ref: TimeRef, in ctx: TimeContext) throws -> CMTime {
        clamp(try raw(ref, in: ctx), ctx)
    }

    public static func resolve(_ text: String, in ctx: TimeContext) throws -> CMTime {
        guard let ref = TimeRef(text) else { throw TimeResolveError.unreadable(text) }
        return try resolve(ref, in: ctx)
    }

    /// The nearest frame boundary at `fps`, in the frame's own exact timescale.
    public static func snapToFrame(_ time: CMTime, fps: Double) -> CMTime {
        guard time.isNumeric else { return time }
        let frame = Timecode.frame(fps: fps)
        let scaled = CMTimeConvertScale(time, timescale: frame.timescale, method: .roundHalfAwayFromZero)
        let half = frame.value / 2
        let n = scaled.value >= 0 ? (scaled.value + half) / frame.value : -((-scaled.value + half) / frame.value)
        return CMTime(value: n * frame.value, timescale: frame.timescale)
    }

    private static func raw(_ ref: TimeRef, in ctx: TimeContext) throws -> CMTime {
        switch ref {
        case .timecode(let s):
            guard let t = Timecode.parse(s, fps: ctx.fps) else { throw TimeResolveError.unreadable(s) }
            return snapToFrame(t, fps: ctx.fps)
        case .frame(let n):
            let frame = Timecode.frame(fps: ctx.fps)
            return CMTime(value: n * frame.value, timescale: frame.timescale)
        case .playhead: return ctx.playhead
        case .inPoint:
            guard let t = ctx.inPoint else { throw TimeResolveError.noMark("In") }
            return t
        case .outPoint:
            guard let t = ctx.outPoint else { throw TimeResolveError.noMark("Out") }
            return t
        case .start: return .zero
        case .end:
            guard ctx.duration > .zero else { throw TimeResolveError.noDuration }
            return ctx.duration
        case .offsetFrames(let base, let n):
            let frame = Timecode.frame(fps: ctx.fps)
            return try raw(base, in: ctx) + CMTime(value: n * frame.value, timescale: frame.timescale)
        case .offsetTime(let base, let amount, let negative):
            guard let a = Timecode.parse(amount, fps: ctx.fps) else { throw TimeResolveError.unreadable(amount) }
            let b = try raw(base, in: ctx)
            return negative ? b - a : b + a
        }
    }

    private static func clamp(_ t: CMTime, _ ctx: TimeContext) -> CMTime {
        var out = max(.zero, t)
        if ctx.duration > .zero { out = min(out, ctx.duration) }
        return out
    }
}
