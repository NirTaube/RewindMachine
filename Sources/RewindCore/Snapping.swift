import CoreMedia

/// The magnet: pulls a time onto the nearest interesting point (scene cut, clip edge,
/// playhead) when it is within reach. Pure math, so the UI can call it on every drag event.
public enum Snapping {
    /// The candidate closest to `time` if it is within `tolerance`, otherwise `time` unchanged.
    public static func snap(_ time: CMTime, to candidates: [CMTime], tolerance: CMTime) -> CMTime {
        var best = time
        var bestDistance = tolerance
        for candidate in candidates where candidate.isNumeric {
            let distance = CMTimeAbsoluteValue(candidate - time)
            if distance <= bestDistance {
                best = candidate
                bestDistance = distance
            }
        }
        return best
    }

    /// Every point worth snapping to in one source: scene cuts plus the edges of its clips.
    public static func candidates(cuts: [CMTime], clips: [Clip], source: SourceRef?) -> [CMTime] {
        guard let source else { return cuts }
        let edges = clips.filter { $0.source.url == source.url }.flatMap { [$0.inPoint, $0.outPoint] }
        return cuts + edges
    }
}
