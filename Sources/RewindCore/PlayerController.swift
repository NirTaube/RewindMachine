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
    /// The clip last opened from the sidebar. Its marks can be adjusted and saved back
    /// with `retrimPreviewedClip(in:)`. Cleared by `clearMarks()` and by loading a file.
    public private(set) var previewedClipID: Clip.ID?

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
        // Duration and tracks load in parallel: open-to-first-frame budget is 150 ms.
        async let loadedDuration = asset.load(.duration)
        async let videoTracks = asset.loadTracks(withMediaType: .video)
        let video = try await videoTracks.first
        let fps = try await video?.load(.nominalFrameRate) ?? 30
        let duration = try await loadedDuration

        player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        source = SourceRef(url: url)
        self.duration = duration
        self.fps = Double(fps > 0 ? fps : 30)
        inPoint = nil
        outPoint = nil
        previewedClipID = nil
        currentTime = .zero
    }

    // MARK: Transport

    public func togglePlay() {
        guard player.rate == 0 else { player.pause(); return }
        // Parked at the end of a previewed range: Space replays it instead of doing nothing.
        if let end = player.currentItem?.forwardPlaybackEndTime, end.isNumeric,
           player.currentTime() >= end - frameDuration, let start = inPoint {
            player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        player.play()
    }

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
        clearPreviewEnd() // moving the playhead yourself leaves preview: play to the end of the file again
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
        clearPreviewEnd()
        pendingScrub = nil
        currentTime = time
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    // MARK: Marking

    public func markIn() { inPoint = currentTime; if let o = outPoint, o <= currentTime { outPoint = nil } }
    public func markOut() { outPoint = currentTime; if let i = inPoint, i >= currentTime { inPoint = nil } }

    public func clearMarks() {
        inPoint = nil
        outPoint = nil
        previewedClipID = nil
        clearPreviewEnd()
    }

    /// Shift-click on the timeline. With no marks, selects from the playhead to `time`.
    /// With marks, moves whichever edge is nearer to `time`, so the selection grows or
    /// shrinks to where you clicked. Always leaves at least one frame selected.
    /// Returns the time the moved edge landed on.
    @discardableResult
    public func extendSelection(to time: CMTime) -> CMTime {
        let t = duration > .zero ? min(max(.zero, time), duration) : max(.zero, time)
        let frame = frameDuration
        var lo: CMTime, hi: CMTime
        if inPoint == nil, outPoint == nil {
            lo = min(currentTime, t)
            hi = max(currentTime, t)
            if hi - lo < frame { hi = lo + frame }
        } else {
            let range = markedRange
            lo = min(range.start, range.end)
            hi = max(range.start, range.end)
            if CMTimeAbsoluteValue(t - lo) <= CMTimeAbsoluteValue(t - hi) {
                lo = max(.zero, min(t, hi - frame))
            } else {
                hi = max(t, lo + frame)
            }
        }
        inPoint = lo
        outPoint = hi
        return t
    }

    /// A typed In: clamped to the file and kept at least a frame before Out, then shown.
    /// Keeps the previewed clip, so U can save the new trim onto it.
    @discardableResult
    public func setIn(_ time: CMTime) -> CMTime {
        let t = Self.clampIn(time, out: outPoint, duration: duration, frame: frameDuration)
        inPoint = t
        seekExact(t)
        return t
    }

    /// A typed Out: clamped to the file and kept at least a frame after In, then shown.
    @discardableResult
    public func setOut(_ time: CMTime) -> CMTime {
        let t = Self.clampOut(time, in: inPoint, duration: duration, frame: frameDuration)
        outPoint = t
        seekExact(t)
        return t
    }

    /// `time` inside `0...duration - frame` (no upper bound while the duration is unknown),
    /// and at least a frame before `out`.
    public nonisolated static func clampIn(_ time: CMTime, out: CMTime?, duration: CMTime, frame: CMTime) -> CMTime {
        var t = time
        if duration > .zero { t = min(t, duration - frame) }
        if let out { t = min(t, out - frame) }
        return max(.zero, t)
    }

    /// `time` inside `frame...duration`, and at least a frame after `in`.
    public nonisolated static func clampOut(_ time: CMTime, in inPoint: CMTime?, duration: CMTime, frame: CMTime) -> CMTime {
        var t = max(time, (inPoint ?? .zero) + frame)
        if duration > .zero { t = min(t, duration) }
        return t
    }

    public func goToIn() { if let inPoint { seekExact(inPoint) } }
    public func goToOut() { if let outPoint { seekExact(outPoint) } }

    public var frameDuration: CMTime { Timecode.frame(fps: fps) }

    /// The range to clip: in/out if set, otherwise the last 10 seconds (instant replay).
    public var markedRange: CMTimeRange {
        let end = outPoint ?? currentTime
        let start = inPoint ?? max(.zero, end - CMTime(seconds: 10, preferredTimescale: 600))
        return CMTimeRange(start: start, end: end)
    }

    /// `markedRange` when it is at least one frame long, otherwise nil (playhead at the
    /// very start, or an In mark that is ahead of the playhead).
    public var clipRange: CMTimeRange? {
        guard source != nil else { return nil }
        let range = markedRange
        guard range.isValid, range.duration >= frameDuration else { return nil }
        return range
    }

    // MARK: Clipping

    /// The one way to make a clip, used by the C key and the Clip it button.
    /// Clears the marks afterwards so the next C is a fresh "last 10 seconds" rather
    /// than a duplicate. Returns nil when there is nothing to clip, or when the marks
    /// are exactly the clip being previewed.
    @discardableResult
    public func makeClip(in store: ClipStore) -> Clip? {
        guard let source, let range = clipRange else { return nil }
        if let previewed = previewedClip(in: store),
           previewed.inPoint == range.start, previewed.outPoint == range.end {
            return nil
        }
        let clip = store.add(source: source, inPoint: range.start, outPoint: range.end)
        clearMarks()
        return clip
    }

    public func previewedClip(in store: ClipStore) -> Clip? {
        guard let previewedClipID else { return nil }
        return store.clips.first { $0.id == previewedClipID }
    }

    /// Saves the current marks back onto the clip opened from the sidebar, so a clip
    /// that is a hair off can be fixed without making a new one. The old export no
    /// longer matches, so the clip goes back to "not exported".
    @discardableResult
    public func retrimPreviewedClip(in store: ClipStore) -> Clip? {
        guard var clip = previewedClip(in: store), let range = clipRange else { return nil }
        guard clip.inPoint != range.start || clip.outPoint != range.end else { return nil }
        clip.inPoint = range.start
        clip.outPoint = range.end
        clip.exportedURL = nil
        store.update(clip)
        return clip
    }

    /// Plays just the marked range, to check it before clipping.
    public func playMarkedRange() {
        guard let range = clipRange else { return }
        pendingScrub = nil
        player.currentItem?.forwardPlaybackEndTime = range.end
        currentTime = range.start
        player.seek(to: range.start, toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
    }

    /// Plays a clip in place: no composition, no export.
    public func preview(_ clip: Clip) async throws {
        let url = clip.source.resolve()
        if source?.resolve() != url { try await load(url) }
        player.currentItem?.forwardPlaybackEndTime = clip.outPoint
        inPoint = clip.inPoint
        outPoint = clip.outPoint
        previewedClipID = clip.id
        await player.seek(to: clip.inPoint, toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
    }

    public func clearPreviewEnd() { player.currentItem?.forwardPlaybackEndTime = .invalid }

    // MARK: Loop, speed, volume (transport bar)

    /// Loop the in→out selection: reaching Out jumps back to In and keeps playing.
    public private(set) var isLooping = false
    /// The rate Play uses. J/L shuttle still overrides it until the next Play.
    public private(set) var speed: Float = 1
    public private(set) var isMuted = false

    @ObservationIgnored private var loopObserver: Any?
    /// Set once playback has run inside the loop, so a paused playhead parked past Out
    /// doesn't jump back on its own.
    @ObservationIgnored private var loopArmed = false

    public static let speeds: [Float] = [1, 1.5, 2, 0.5]

    public func toggleLoop() {
        isLooping.toggle()
        if let loopObserver { player.removeTimeObserver(loopObserver) }
        loopObserver = nil
        loopArmed = false
        guard isLooping else { return }
        // Its own 30 Hz observer, only while looping, so the main 60 Hz one stays untouched.
        loopObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.loopIfNeeded(at: time) }
        }
    }

    private func loopIfNeeded(at time: CMTime) {
        guard let start = inPoint, let end = outPoint, end > start else { return }
        if player.rate > 0, time < end { loopArmed = true }
        // A preview's forwardPlaybackEndTime stops the player at Out, so "at or past Out" covers both cases.
        guard loopArmed, time >= end - frameDuration else { return }
        loopArmed = false
        let previewEnd = player.currentItem?.forwardPlaybackEndTime
        seekExact(start)
        if let previewEnd, previewEnd.isNumeric { player.currentItem?.forwardPlaybackEndTime = previewEnd }
        player.rate = speed
    }

    public func cycleSpeed() {
        let i = Self.speeds.firstIndex(of: speed) ?? 0
        speed = Self.speeds[(i + 1) % Self.speeds.count]
        player.defaultRate = speed
        if player.rate > 0 { player.rate = speed }
    }

    public func toggleMute() {
        isMuted.toggle()
        player.isMuted = isMuted
    }
}
