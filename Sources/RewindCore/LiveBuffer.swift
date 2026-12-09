@preconcurrency import AVFoundation

/// One short movie file of the live buffer. Times are live time: zero is the first
/// frame of the recording. Segments are contiguous: each one ends where the next starts.
public struct LiveSegment: Sendable, Equatable, Identifiable {
    public let index: Int
    public let url: URL
    public let start: CMTime
    public let end: CMTime

    public init(index: Int, url: URL, start: CMTime, end: CMTime) {
        self.index = index
        self.url = url
        self.start = start
        self.end = end
    }

    public var id: Int { index }
    public var duration: CMTime { end - start }
    public var timeRange: CMTimeRange { CMTimeRange(start: start, end: end) }
}

/// The rolling window of segments the live buffer keeps. Appending past `capacity`
/// drops the oldest segments; the caller deletes their files.
public struct SegmentRing: Sendable, Equatable {
    public private(set) var segments: [LiveSegment] = []
    public private(set) var capacity: CMTime

    public init(capacity: CMTime) { self.capacity = capacity }

    public var start: CMTime? { segments.first?.start }
    public var end: CMTime? { segments.last?.end }
    public var isEmpty: Bool { segments.isEmpty }
    public var duration: CMTime {
        guard let start, let end else { return .zero }
        return end - start
    }

    /// Adds the newest segment and returns the segments that fell out of the window.
    public mutating func append(_ segment: LiveSegment) -> [LiveSegment] {
        segments.append(segment)
        return trim()
    }

    /// Changes how much is kept and returns the segments that no longer fit.
    public mutating func setCapacity(_ capacity: CMTime) -> [LiveSegment] {
        self.capacity = capacity
        return trim()
    }

    /// Removes everything, returning what was held.
    public mutating func removeAll() -> [LiveSegment] {
        defer { segments.removeAll() }
        return segments
    }

    /// Segments that hold any of `range`, oldest first.
    public func overlapping(_ range: CMTimeRange) -> [LiveSegment] {
        segments.filter { $0.end > range.start && $0.start < range.end }
    }

    /// The segment that holds `time`, if it is in the buffer.
    public func segment(at time: CMTime) -> LiveSegment? {
        // Binary search: a 60 minute buffer holds 1,800 segments.
        var lo = 0, hi = segments.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let s = segments[mid]
            if time < s.start { hi = mid - 1 } else if time >= s.end { lo = mid + 1 } else { return s }
        }
        return nil
    }

    /// Keeps at least `capacity` of footage: the oldest segment goes only once the
    /// rest still cover the whole window.
    private mutating func trim() -> [LiveSegment] {
        guard let end else { return [] }
        var drop = 0
        while drop + 1 < segments.count, end - segments[drop + 1].start >= capacity { drop += 1 }
        guard drop > 0 else { return [] }
        defer { segments.removeFirst(drop) }
        return Array(segments.prefix(drop))
    }
}

/// The range to clip, live or not: In and Out if set, otherwise the 10 seconds before
/// the Out (or the playhead), never earlier than `floor` (the oldest moment still kept).
public enum ReplayRange {
    public static let defaultLength = CMTime(value: 10, timescale: 1)

    public static func range(inPoint: CMTime?, outPoint: CMTime?, playhead: CMTime, floor: CMTime = .zero) -> CMTimeRange {
        let end = max(floor, outPoint ?? playhead)
        let start = max(floor, inPoint ?? (end - defaultLength))
        return CMTimeRange(start: min(start, end), end: end)
    }
}

/// A finished segment with its tracks loaded, ready to drop into a composition.
/// Holds the asset too: a track doesn't keep its asset alive.
struct LoadedSegment: Sendable {
    let segment: LiveSegment
    let asset: AVURLAsset
    let video: AVAssetTrack
    let videoRange: CMTimeRange
    let audio: AVAssetTrack?
    let audioRange: CMTimeRange
    let bytes: Int64

    static func load(_ segment: LiveSegment) async throws -> LoadedSegment {
        let asset = AVURLAsset(url: segment.url)
        async let videoTracks = asset.loadTracks(withMediaType: .video)
        async let audioTracks = asset.loadTracks(withMediaType: .audio)
        guard let video = try await videoTracks.first else { throw LiveError.emptySegment }
        let audio = try await audioTracks.first
        let videoRange = try await video.load(.timeRange)
        let audioRange = try await audio?.load(.timeRange) ?? .zero
        let bytes = (try? segment.url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? 0
        return LoadedSegment(segment: segment, asset: asset, video: video, videoRange: videoRange,
                             audio: audio, audioRange: audioRange, bytes: bytes)
    }
}

/// Stitches segments into one composition. Composition time zero is `origin`, the
/// start of the first segment, so live time = composition time + origin.
/// Track inserts only: no media is read, so a 10 minute buffer (300 segments) builds in a few ms.
struct LiveComposition {
    let composition: AVMutableComposition
    let origin: CMTime
    let end: CMTime

    init?(_ segments: [LoadedSegment]) {
        guard let first = segments.first, let last = segments.last else { return nil }
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { return nil }
        let audio = segments.contains { $0.audio != nil }
            ? composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            : nil
        let origin = first.segment.start
        var videoEnd = CMTime.zero, audioEnd = CMTime.zero

        for s in segments {
            let at = s.segment.start - origin
            Self.place(s.video, range: s.videoRange, length: s.segment.duration, at: at, in: video, end: &videoEnd)
            if let audio, let track = s.audio {
                Self.place(track, range: s.audioRange, length: s.segment.duration, at: at, in: audio, end: &audioEnd)
            }
        }
        self.composition = composition
        self.origin = origin
        self.end = last.segment.end
    }

    /// Inserts one segment's track at its live position. A missing segment (a write that
    /// failed) becomes an empty edit, so everything after it stays at the right time.
    private static func place(
        _ track: AVAssetTrack, range: CMTimeRange, length: CMTime, at: CMTime,
        in target: AVMutableCompositionTrack, end: inout CMTime
    ) {
        if at > end {
            target.insertEmptyTimeRange(CMTimeRange(start: end, end: at))
            end = at
        }
        let duration = min(length, range.duration)
        guard duration > .zero else { return }
        do {
            try target.insertTimeRange(CMTimeRange(start: range.start, duration: duration), of: track, at: end)
            end = end + duration
        } catch {
            // Leave a gap rather than shifting later segments.
        }
    }
}

public enum LiveError: LocalizedError {
    case screenPermission
    case cameraPermission
    case sourceUnavailable
    case emptySegment
    case nothingToClip

    public var errorDescription: String? {
        switch self {
        case .screenPermission:
            "Rewind Machine can't see the screen. Allow it (or Terminal, when started with swift run) in System Settings › Privacy & Security › Screen & System Audio Recording, then try again."
        case .cameraPermission:
            "Rewind Machine can't use the camera. Allow it in System Settings › Privacy & Security › Camera, then try again."
        case .sourceUnavailable:
            "That source isn't available any more. Pick another one."
        case .emptySegment:
            "A piece of the live buffer couldn't be read."
        case .nothingToClip:
            "That part of the buffer is no longer kept."
        }
    }
}
