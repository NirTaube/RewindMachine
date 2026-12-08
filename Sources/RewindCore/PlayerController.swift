@preconcurrency import AVFoundation
import Observation

/// One player for the whole app. Loading a file or previewing a clip swaps the
/// `AVPlayerItem`; the player and its view are never rebuilt.
@MainActor
@Observable
public final class PlayerController {
    public let player = AVPlayer()

    public private(set) var source: SourceRef?
    public private(set) var duration: CMTime = .zero
    public private(set) var fps: Double = 30
    public private(set) var currentTime: CMTime = .zero
    public private(set) var isPlaying = false
    public var inPoint: CMTime?
    public var outPoint: CMTime?

    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var pendingScrub: CMTime?

    public init() {
        player.automaticallyWaitsToMinimizeStalling = false
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 60), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.currentTime = time
                // Observation notifies on every set, even an equal one; don't wake the transport bar 60x/s.
                let playing = self.player.rate != 0
                if self.isPlaying != playing { self.isPlaying = playing }
            }
        }
    }

    // MARK: Loading

    public func load(_ url: URL) async throws {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration = try await asset.load(.duration)
        let video = try await asset.loadTracks(withMediaType: .video).first
        let fps = try await video?.load(.nominalFrameRate) ?? 30

        player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        source = SourceRef(url: url)
        self.duration = duration
        self.fps = Double(fps > 0 ? fps : 30)
        inPoint = nil
        outPoint = nil
        currentTime = .zero
    }

    // MARK: Transport

    public func togglePlay() { player.rate == 0 ? player.play() : player.pause() }

    /// J/K/L shuttle: each press of J or L doubles speed in that direction; K stops.
    public func shuttle(_ direction: Int) {
        guard direction != 0 else { player.pause(); return }
        let rate = player.rate
        let sameWay = (rate > 0 && direction > 0) || (rate < 0 && direction < 0)
        player.rate = sameWay ? min(abs(rate) * 2, 8) * Float(direction) : Float(direction)
    }

    public func step(_ frames: Int) {
        player.pause()
        player.currentItem?.step(byCount: frames)
    }

    /// The Rewind button: jump back and keep playing, like instant replay.
    public func rewind(seconds: Double = 5) {
        let t = max(.zero, currentTime - CMTime(seconds: seconds, preferredTimescale: 600))
        seekExact(t)
    }

    // MARK: Seeking

    /// While dragging: tolerant seeks, coalesced so they never pile up behind the mouse.
    public func scrub(to time: CMTime) {
        pendingScrub = time
        currentTime = time
        guard !isSeeking else { return }
        isSeeking = true
        player.seek(to: time, toleranceBefore: .positiveInfinity, toleranceAfter: .positiveInfinity) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isSeeking = false
                if let next = self.pendingScrub, next != time { self.scrub(to: next) }
            }
        }
    }

    /// Drag ended, marking in/out, jumping: land on the exact frame.
    public func seekExact(_ time: CMTime) {
        pendingScrub = nil
        currentTime = time
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    // MARK: Marking

    public func markIn() { inPoint = currentTime; if let o = outPoint, o <= currentTime { outPoint = nil } }
    public func markOut() { outPoint = currentTime; if let i = inPoint, i >= currentTime { inPoint = nil } }

    /// The range to clip: in/out if set, otherwise the last 10 seconds (instant replay).
    public var markedRange: CMTimeRange {
        let end = outPoint ?? currentTime
        let start = inPoint ?? max(.zero, end - CMTime(seconds: 10, preferredTimescale: 600))
        return CMTimeRange(start: start, end: end)
    }

    /// Plays a clip in place: no composition, no export.
    public func preview(_ clip: Clip) async throws {
        let url = clip.source.resolve()
        if source?.resolve() != url { try await load(url) }
        player.currentItem?.forwardPlaybackEndTime = clip.outPoint
        inPoint = clip.inPoint
        outPoint = clip.outPoint
        await player.seek(to: clip.inPoint, toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
    }

    public func clearPreviewEnd() { player.currentItem?.forwardPlaybackEndTime = .invalid }
}
