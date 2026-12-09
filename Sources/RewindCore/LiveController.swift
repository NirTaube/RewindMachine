@preconcurrency import AVFoundation
import Observation
import os

/// Live mode: record a screen, camera or capture card into a rolling buffer, and go back
/// in time while it keeps recording. Scrub, mark In and Out, and clip any moment still in
/// the buffer; then jump back to live.
///
/// Live time zero is the first frame of the recording. At live, the stage shows the
/// capture preview (`previewLayer`). Behind live, it shows `player`, which plays a
/// composition of the finished segments.
@MainActor
@Observable
public final class LiveController {
    public enum Phase: Equatable, Sendable { case idle, starting, recording, stopped }

    public private(set) var phase: Phase = .idle
    public private(set) var sourceName = ""
    public private(set) var videoSize: CGSize = .zero
    public private(set) var fps: Double = 60
    /// Live time of the newest captured frame.
    public private(set) var liveEdge: CMTime = .zero
    /// The finished, playable segments still kept.
    public private(set) var ring = SegmentRing(capacity: CMTime(value: 600, timescale: 1))
    /// One small frame per segment, for the live filmstrip.
    public private(set) var thumbnails: [Int: CGImage] = [:]
    /// Watching live, not the past.
    public private(set) var isAtLive = true
    /// The playhead while behind live.
    public private(set) var behindTime: CMTime = .zero
    public private(set) var playerIsPlaying = false
    public var inPoint: CMTime?
    public var outPoint: CMTime?
    /// Clips being written from the buffer right now.
    public private(set) var savingCount = 0
    public var lastError: String?
    public private(set) var lastSaved: URL?
    public private(set) var bytesOnDisk: Int64 = 0

    public let player = AVPlayer()
    /// Every captured frame is enqueued here as it arrives.
    public let previewLayer = AVSampleBufferDisplayLayer()

    @ObservationIgnored private var recorder: LiveRecorder?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var loaded: [Int: LoadedSegment] = [:]
    /// Segments finish and load out of order now and then; they join the ring in order.
    @ObservationIgnored private var arrived: [Int: LoadedSegment?] = [:]
    @ObservationIgnored private var nextExpected = 0
    @ObservationIgnored private var finalCount: Int?
    @ObservationIgnored private var item: (origin: CMTime, end: CMTime)?
    @ObservationIgnored private var edgeTask: Task<Void, Never>?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var pendingScrub: CMTime?
    @ObservationIgnored private var waiters: [(time: CMTime, resume: CheckedContinuation<Void, Never>)] = []
    /// Exports in flight hold their segment files; trimmed files wait for them.
    @ObservationIgnored private var pins = 0
    @ObservationIgnored private var deferredDeletes: [URL] = []
    @ObservationIgnored private var reservedNames: Set<URL> = []

    private static let signposts = OSSignposter(subsystem: "RewindMachine", category: "Live")
    private static let liveSnap = CMTime(value: 1, timescale: 2)

    public init() {
        previewLayer.videoGravity = .resizeAspect
        player.automaticallyWaitsToMinimizeStalling = false
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 60), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.playerTick(time) }
        }
        // A crash or force quit can leave an old buffer behind; it's never reused.
        try? FileManager.default.removeItem(at: Self.root)
    }

    static var root: URL {
        FileManager.default.temporaryDirectory.appending(path: "RewindMachine-Live", directoryHint: .isDirectory)
    }

    // MARK: State

    public var isActive: Bool { phase != .idle }
    public var isRecording: Bool { phase == .recording }
    /// Live edge while at live, otherwise where the past is playing.
    public var playhead: CMTime { isAtLive && isRecording ? liveEdge : behindTime }
    public var isPlaying: Bool { isAtLive ? isRecording : playerIsPlaying }
    public var bufferStart: CMTime { ring.start ?? .zero }
    /// The newest moment that can be played back: the end of the last finished segment.
    public var playableEnd: CMTime { ring.end ?? .zero }
    /// How far the playhead is behind live.
    public var lag: CMTime { isAtLive ? .zero : max(.zero, liveEdge - behindTime) }
    public var frameDuration: CMTime { Timecode.frame(fps: fps) }
    public var bufferCapacity: CMTime { ring.capacity }

    // MARK: Recording

    /// Starts recording `source`. Any previous buffer is discarded first.
    public func start(
        _ source: LiveSource, name: String, audioDeviceID: String?, systemAudio: Bool,
        format: LiveFormat? = nil, keep capacity: CMTime
    ) async {
        guard phase == .idle || phase == .stopped else { return }
        discard()
        phase = .starting
        sourceName = name
        _ = ring.setCapacity(capacity)

        let folder = Self.root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            fail(error.localizedDescription)
            return
        }
        self.folder = folder
        generation += 1
        let generation = generation
        let recorder = LiveRecorder(
            config: .init(source: source, audioDeviceID: audioDeviceID, format: format, systemAudio: systemAudio,
                          folder: folder),
            preview: previewLayer.sampleBufferRenderer
        ) { [weak self] event in
            Task { @MainActor in self?.handle(event, generation: generation) }
        }
        self.recorder = recorder
        do {
            try await recorder.start()
            guard self.generation == generation else { return } // discarded while starting
            phase = .recording
            isAtLive = true
            startEdgeTicker()
        } catch {
            guard self.generation == generation else { return }
            self.recorder = nil
            try? FileManager.default.removeItem(at: folder)
            self.folder = nil
            fail(error.localizedDescription)
        }
    }

    /// Stops recording. The buffer stays: it can still be scrubbed and clipped.
    public func stop() async {
        guard phase == .recording, let recorder else { return }
        phase = .stopped
        edgeTask?.cancel()
        edgeTask = nil
        if isAtLive {
            isAtLive = false
            behindTime = liveEdge
        }
        let count = await recorder.stop()
        let t = recorder.latestTime
        if t.isNumeric { liveEdge = t }
        finalCount = count
        resumeWaiters()
        enterBehind(at: liveEdge, rate: 0)
    }

    /// Throws the buffer away and leaves live mode. Clips already saved are kept.
    public func discard() {
        generation += 1
        edgeTask?.cancel()
        edgeTask = nil
        if let recorder, phase == .recording || phase == .starting {
            Task { _ = await recorder.stop() }
        }
        recorder = nil
        player.replaceCurrentItem(with: nil)
        previewLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        item = nil
        loaded = [:]
        arrived = [:]
        nextExpected = 0
        finalCount = nil
        _ = ring.removeAll()
        thumbnails = [:]
        liveEdge = .zero
        behindTime = .zero
        isAtLive = true
        playerIsPlaying = false
        inPoint = nil
        outPoint = nil
        bytesOnDisk = 0
        resumeWaiters(all: true)
        if let folder { delete(folder) }
        folder = nil
        phase = .idle
    }

    /// How much of the past to keep. Shrinking drops the oldest footage now.
    public func setCapacity(_ capacity: CMTime) {
        drop(ring.setCapacity(capacity))
    }

    private func fail(_ message: String) {
        lastError = message
        phase = .idle
    }

    private func startEdgeTicker() {
        edgeTask?.cancel()
        // 30 Hz is plenty for the live edge; only the timeline and timecode read it.
        edgeTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let recorder = self.recorder else { return }
                let t = recorder.latestTime
                if t.isNumeric, t != self.liveEdge { self.liveEdge = t }
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    private func handle(_ event: LiveRecorder.Event, generation: Int) {
        guard generation == self.generation else { return }
        switch event {
        case .started(let width, let height, let fps):
            videoSize = CGSize(width: width, height: height)
            self.fps = fps
        case .segment(let segment):
            Task {
                let loaded = try? await LoadedSegment.load(segment)
                guard generation == self.generation else { return }
                arrive(segment.index, loaded)
            }
        case .segmentFailed(let index):
            arrive(index, nil)
        case .failed(let message), .sourceLost(let message):
            guard phase == .recording else { return }
            lastError = message
            Task { await stop() }
        case .audioLost(let message):
            lastError = message
        }
    }

    private func arrive(_ index: Int, _ segment: LoadedSegment?) {
        arrived[index] = .some(segment)
        while let next = arrived.removeValue(forKey: nextExpected) {
            nextExpected += 1
            if let next { append(next) }
        }
        resumeWaiters()
    }

    private func append(_ segment: LoadedSegment) {
        loaded[segment.segment.index] = segment
        bytesOnDisk += segment.bytes
        drop(ring.append(segment.segment))
        let index = segment.segment.index, url = segment.segment.url
        Task {
            guard let image = await Self.thumbnail(url) else { return }
            if loaded[index] != nil { thumbnails[index] = image }
        }
    }

    /// Forgets segments that fell out of the buffer, and keeps the playhead and marks inside it.
    private func drop(_ removed: [LiveSegment]) {
        guard !removed.isEmpty else { return }
        for segment in removed {
            bytesOnDisk -= loaded[segment.index]?.bytes ?? 0
            loaded[segment.index] = nil
            thumbnails[segment.index] = nil
            delete(segment.url)
        }
        let floor = bufferStart
        if let i = inPoint, i < floor { inPoint = floor }
        if let o = outPoint, o <= floor { outPoint = nil }
        if !isAtLive, behindTime < floor { seekExact(floor) }
    }

    private func delete(_ url: URL) {
        if pins > 0 { deferredDeletes.append(url) } else { try? FileManager.default.removeItem(at: url) }
    }

    private nonisolated static func thumbnail(_ url: URL) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.maximumSize = CGSize(width: 192, height: 108)
        generator.appliesPreferredTrackTransform = true
        return try? await generator.image(at: .zero).image
    }

    // MARK: Waiting for the newest moment

    /// Returns once `time` is in a finished segment: rolls the current segment so that is
    /// tens of milliseconds, not up to two seconds.
    private func waitUntilPlayable(_ time: CMTime) async {
        if playableEnd >= time || recorder == nil { return }
        recorder?.requestRoll()
        await withCheckedContinuation { continuation in
            waiters.append((time, continuation))
            // Never hang a clip or a seek on a segment that doesn't come.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                self?.resumeWaiters(all: true)
            }
        }
    }

    private func resumeWaiters(all: Bool = false) {
        let done = all || (finalCount.map { nextExpected >= $0 } ?? false)
        let ready = waiters.filter { done || playableEnd >= $0.time }
        waiters.removeAll { w in done || playableEnd >= w.time }
        for w in ready { w.resume.resume() }
    }

    // MARK: Playback behind live

    /// Makes sure the player's composition covers `time`, rebuilding it if needed.
    @discardableResult
    private func prepareItem(covering time: CMTime) -> Bool {
        if let item, time >= item.origin, time <= item.end { return true }
        return rebuildItem()
    }

    @discardableResult
    private func rebuildItem() -> Bool {
        let state = Self.signposts.beginInterval("Rebuild composition")
        defer { Self.signposts.endInterval("Rebuild composition", state) }
        let segments = ring.segments.compactMap { loaded[$0.index] }
        guard let built = LiveComposition(segments) else { return false }
        player.replaceCurrentItem(with: AVPlayerItem(asset: built.composition))
        item = (built.origin, built.end)
        return true
    }

    private func clamp(_ time: CMTime) -> CMTime {
        min(max(bufferStart, time), max(bufferStart, isRecording ? liveEdge : playableEnd))
    }

    /// Moves behind live to `time` once it is playable, then plays at `rate` (0 = paused).
    private func enterBehind(at time: CMTime, rate: Float) {
        guard !ring.isEmpty || recorder != nil else { return }
        let target = clamp(time)
        Task {
            await waitUntilPlayable(target)
            guard isActive, !ring.isEmpty else { return }
            seekExact(min(target, playableEnd))
            if rate != 0 { player.rate = rate }
        }
    }

    private func playerTick(_ time: CMTime) {
        let playing = player.rate != 0
        if playerIsPlaying != playing { playerIsPlaying = playing }
        guard !isAtLive, let item, !isSeeking, pendingScrub == nil else { return }
        let t = item.origin + time
        if t != behindTime { behindTime = t }
        guard player.rate > 0, t >= item.end - CMTime(value: 3, timescale: 10) else { return }
        // Nearing the end of what the composition holds.
        if playableEnd > item.end + CMTime(value: 2, timescale: 10) {
            if isRecording, liveEdge - t < CMTime(value: 3, timescale: 1) {
                goLive() // caught up: hand over to live rather than stutter every segment
            } else {
                let rate = player.rate
                rebuildItem()
                if let item = self.item {
                    player.seek(to: t - item.origin, toleranceBefore: .zero, toleranceAfter: .zero)
                }
                player.rate = rate
            }
        } else if isRecording {
            goLive()
        }
    }

    // MARK: Transport

    public func goLive() {
        guard isRecording else { return }
        player.pause()
        pendingScrub = nil
        isAtLive = true
    }

    /// At live, pauses on the frame just captured; behind, plays or pauses.
    public func togglePlay() {
        if isAtLive {
            if isRecording { enterBehind(at: liveEdge, rate: 0) }
            return
        }
        if player.rate != 0 { player.pause(); return }
        if !isRecording, behindTime >= playableEnd - frameDuration { seekExact(bufferStart) }
        player.rate = 1
    }

    /// J/K/L. J at live starts reversing from the newest frame.
    public func shuttle(_ direction: Int) {
        if isAtLive {
            if direction <= 0, isRecording { enterBehind(at: liveEdge, rate: direction < 0 ? -1 : 0) }
            return
        }
        guard direction != 0 else { player.pause(); return }
        let rate = player.rate
        let sameWay = (rate > 0 && direction > 0) || (rate < 0 && direction < 0)
        player.rate = sameWay ? min(abs(rate) * 2, 8) * Float(direction) : Float(direction)
    }

    public func step(_ frames: Int) {
        if isAtLive {
            if frames < 0, isRecording {
                enterBehind(at: liveEdge - CMTimeMultiply(frameDuration, multiplier: Int32(-frames)), rate: 0)
            }
            return
        }
        player.pause()
        player.currentItem?.step(byCount: frames)
    }

    /// R: back 5 seconds from wherever the playhead is, and keep playing. The instant replay.
    public func rewind(seconds: Double = 5) {
        guard isActive else { return }
        enterBehind(at: playhead - CMTime(seconds: seconds, preferredTimescale: 600), rate: 1)
    }

    /// Dragging the timeline: tolerant, coalesced seeks. Dragging to the live edge goes live.
    public func scrub(to time: CMTime) {
        let t = clamp(time)
        if isRecording, t >= liveEdge - Self.liveSnap { goLive(); return }
        let target = min(t, playableEnd)
        guard prepareItem(covering: target), let item else { return }
        if isAtLive { isAtLive = false; player.pause() }
        behindTime = target
        pendingScrub = target
        guard !isSeeking else { return }
        isSeeking = true
        player.seek(to: target - item.origin, toleranceBefore: .positiveInfinity, toleranceAfter: .positiveInfinity) {
            [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isSeeking = false
                if let next = self.pendingScrub, next != target { self.scrub(to: next) } else { self.pendingScrub = nil }
            }
        }
    }

    /// Releasing the drag, marking, jumping: lands on the exact frame.
    public func seekExact(_ time: CMTime) {
        let t = clamp(time)
        pendingScrub = nil
        if isRecording, t >= liveEdge - Self.liveSnap, t > playableEnd { goLive(); return }
        let target = min(t, playableEnd)
        guard prepareItem(covering: target), let item else { return }
        if isAtLive { isAtLive = false; player.pause() }
        behindTime = target
        player.seek(to: target - item.origin, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    // MARK: Marks and clips

    public func markIn() {
        guard isActive else { return }
        let t = playhead
        inPoint = t
        if let o = outPoint, o <= t { outPoint = nil }
    }

    public func markOut() {
        guard isActive else { return }
        let t = playhead
        outPoint = t
        if let i = inPoint, i >= t { inPoint = nil }
    }

    public func clearMarks() {
        inPoint = nil
        outPoint = nil
    }

    public func goToIn() { if let inPoint { seekExact(inPoint) } }
    public func goToOut() { if let outPoint { seekExact(outPoint) } }

    /// In to Out; with no Out, up to the playhead (at live: up to now); with no In, the 10
    /// seconds before. Never older than the buffer.
    public var markedRange: CMTimeRange {
        ReplayRange.range(inPoint: inPoint, outPoint: outPoint, playhead: playhead, floor: bufferStart)
    }

    public var clipRange: CMTimeRange? {
        guard isActive, !ring.isEmpty || isRecording else { return nil }
        let range = markedRange
        guard range.isValid, range.duration >= frameDuration else { return nil }
        return range
    }

    /// Writes the marked moment to its own file in `folder` and adds it to the clip list,
    /// without stopping the recording. Clips from live are always files: the buffer they
    /// came from rolls away.
    @discardableResult
    public func makeClip(in store: ClipStore, folder: URL, mode: ExportMode) -> Bool {
        guard let range = clipRange else { return false }
        clearMarks()
        savingCount += 1
        pins += 1
        let destination = reserveDestination(in: folder)
        Task {
            defer {
                savingCount -= 1
                reservedNames.remove(destination)
                unpin()
            }
            // Take what is here now (trimming can't delete it while pinned), then wait for the newest frames.
            var segments = loadedSegments(overlapping: range)
            await waitUntilPlayable(range.end)
            let newest = segments.last?.segment.index ?? -1
            segments += loadedSegments(overlapping: range).filter { $0.segment.index > newest }
            guard let first = segments.first, let last = segments.last else {
                lastError = LiveError.nothingToClip.localizedDescription
                return
            }
            let kept = CMTimeRange(start: max(range.start, first.segment.start), end: min(range.end, last.segment.end))
            guard kept.duration >= frameDuration else {
                lastError = LiveError.nothingToClip.localizedDescription
                return
            }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let url = try await LiveClipExporter.export(segments, range: kept, to: destination, mode: mode)
                var clip = store.add(source: SourceRef(url: url), inPoint: .zero, outPoint: kept.duration)
                clip.exportedURL = url
                store.update(clip)
                lastSaved = url
            } catch {
                lastError = error.localizedDescription
            }
        }
        return true
    }

    /// The whole buffer as one clip.
    @discardableResult
    public func clipEntireBuffer(in store: ClipStore, folder: URL, mode: ExportMode) -> Bool {
        guard !ring.isEmpty else { return false }
        inPoint = bufferStart
        outPoint = isRecording ? liveEdge : playableEnd
        return makeClip(in: store, folder: folder, mode: mode)
    }

    private func loadedSegments(overlapping range: CMTimeRange) -> [LoadedSegment] {
        ring.overlapping(range).compactMap { loaded[$0.index] }
    }

    private func unpin() {
        pins -= 1
        guard pins == 0 else { return }
        for url in deferredDeletes { try? FileManager.default.removeItem(at: url) }
        deferredDeletes = []
    }

    /// "Live 2026-12-08 at 15.44.10.mov", numbered when two clips land in the same second.
    private func reserveDestination(in folder: URL) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let base = "Live \(formatter.string(from: .now))"
        var url = folder.appending(path: "\(base).mov")
        var n = 2
        while reservedNames.contains(url) || FileManager.default.fileExists(atPath: url.path) {
            url = folder.appending(path: "\(base) \(n).mov")
            n += 1
        }
        reservedNames.insert(url)
        return url
    }
}

/// Writes a range of the live buffer to a movie file: the segments it spans, stitched
/// into a composition, then passthrough (Fast) or HEVC (Exact) like any other export.
enum LiveClipExporter {
    static func export(_ segments: [LoadedSegment], range: CMTimeRange, to destination: URL, mode: ExportMode)
        async throws -> URL {
        guard let built = LiveComposition(segments) else { throw LiveError.nothingToClip }
        var preset = mode.preset
        if mode == .fast,
           await !AVAssetExportSession.compatibility(ofExportPreset: preset, with: built.composition, outputFileType: .mov) {
            preset = ExportMode.exact.preset
        }
        guard let session = AVAssetExportSession(asset: built.composition, presetName: preset) else {
            throw ExportError.cannotCreateSession
        }
        session.timeRange = CMTimeRange(start: range.start - built.origin, duration: range.duration)
        let temp = destination.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).mov")
        try await session.export(to: temp, as: .mov)
        try FileManager.default.moveItem(at: temp, to: destination)
        return destination
    }
}
