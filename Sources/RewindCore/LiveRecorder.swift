@preconcurrency import AVFoundation
@preconcurrency import ScreenCaptureKit
import os

/// Captures a live source and writes it as a rolling run of short segment files, while
/// feeding every frame to a preview renderer. Recording never stops to make a clip: the
/// past is already on disk, a segment at a time.
///
/// All capture state lives on `queue` (the capture callbacks run there), which is why
/// this is `@unchecked Sendable`.
final class LiveRecorder: NSObject, @unchecked Sendable {
    enum Event: Sendable {
        case started(width: Int, height: Int, fps: Double)
        case segment(LiveSegment)
        case segmentFailed(index: Int)
        case failed(String)
        /// The camera or card was unplugged (or stopped sending): recording has stopped and
        /// every finished segment is kept.
        case sourceLost(String)
        /// The audio device went away; video keeps recording, silent.
        case audioLost(String)
    }

    struct Configuration: Sendable {
        var source: LiveSource
        /// Camera and capture-card sources: the microphone or the card's audio. Nil records no audio.
        var audioDeviceID: String?
        /// Camera and capture-card sources: the size and frame rate to ask for. Nil keeps the device's own.
        var format: LiveFormat?
        /// Display sources: record what the Mac is playing (never Rewind Machine's own sound).
        var systemAudio: Bool
        var folder: URL
        /// Short segments keep the newest scrubbable moment close to live.
        var segmentLength = CMTime(value: 2, timescale: 1)
    }

    private let config: Configuration
    private let onEvent: @Sendable (Event) -> Void
    private let preview: AVSampleBufferVideoRenderer?
    private let queue = DispatchQueue(label: "RewindMachine.live-capture", qos: .userInteractive)

    // Capture state: queue only.
    private var stream: SCStream?
    private var session: AVCaptureSession?
    private var heartbeat: DispatchSourceTimer?
    private var observers: [any NSObjectProtocol] = []
    private var fps: Double = 60
    private var withAudio = false
    private var stopped = false
    private var origin: CMTime?
    private var size = (width: 0, height: 0)
    private var current: SegmentWriter?
    /// The previous segment stays open briefly after a roll, for audio that is still on
    /// its way: closing it at once would leave a click at every boundary.
    private var draining: SegmentWriter?
    private var drainDeadline: UInt64 = 0
    private var nextIndex = 0
    private var rollRequested = false
    private var lastFrame: (pixels: CVPixelBuffer, format: CMVideoFormatDescription)?
    private var lastVideoPTS = CMTime.invalid
    private var lastVideoArrival: UInt64 = 0

    private let latest = OSAllocatedUnfairLock(initialState: CMTime.invalid)

    init(config: Configuration, preview: AVSampleBufferVideoRenderer?, onEvent: @escaping @Sendable (Event) -> Void) {
        self.config = config
        self.preview = preview
        self.onEvent = onEvent
    }

    /// Live time of the newest captured frame. Any thread.
    var latestTime: CMTime { latest.withLock { $0 } }

    // MARK: Start and stop

    func start() async throws {
        switch config.source {
        case .display(let id): try await startScreen(id)
        case .device(let id): try await startDevice(id)
        }
        queue.async { self.startHeartbeat() }
    }

    /// Closes the open segments and stops capture. Returns how many segments were
    /// started, so the caller knows when the last one has arrived.
    func stop() async -> Int {
        let (stream, session, count) = queue.sync { () -> (SCStream?, AVCaptureSession?, Int) in
            stopped = true
            heartbeat?.cancel()
            heartbeat = nil
            if let draining { finish(draining) }
            draining = nil
            if let current {
                current.end = lastVideoPTS + Timecode.frame(fps: fps)
                finish(current)
            }
            current = nil
            lastFrame = nil
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers = []
            return (self.stream, self.session, nextIndex)
        }
        try? await stream?.stopCapture()
        session?.stopRunning()
        return count
    }

    /// Ends the current segment at the next frame, so the moment just captured becomes
    /// playable now instead of up to two seconds from now.
    func requestRoll() { queue.async { self.rollRequested = true } }

    private func startScreen(_ id: CGDirectDisplayID) async throws {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw LiveError.screenPermission
        }
        guard let display = content.displays.first(where: { $0.displayID == id }) else {
            throw LiveError.sourceUnavailable
        }
        // Leave our own window out, or recording the screen it is on shows a hall of mirrors.
        let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])

        let sc = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        var w = filter.contentRect.width * scale, h = filter.contentRect.height * scale
        // Native pixels up to 4K: a 5K or 6K display is scaled to 3840 on its long edge.
        let longest = max(w, h)
        if longest > 3840 { w *= 3840 / longest; h *= 3840 / longest }
        sc.width = max(2, Int(w) / 2 * 2)
        sc.height = max(2, Int(h) / 2 * 2)
        sc.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        sc.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange // what the encoder wants: no conversion
        sc.queueDepth = 8
        sc.showsCursor = true
        if config.systemAudio {
            sc.capturesAudio = true
            sc.sampleRate = 48_000
            sc.channelCount = 2
            sc.excludesCurrentProcessAudio = true
        }

        let stream = SCStream(filter: filter, configuration: sc, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if config.systemAudio { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
        let audio = config.systemAudio
        queue.sync {
            self.stream = stream
            self.fps = 60
            self.withAudio = audio
        }
        try await stream.startCapture()
    }

    private func startDevice(_ id: String) async throws {
        guard await AVCaptureDevice.requestAccess(for: .video) else { throw LiveError.cameraPermission }
        guard let device = AVCaptureDevice(uniqueID: id) else { throw LiveError.sourceUnavailable }

        let session = AVCaptureSession()
        session.beginConfiguration()
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw LiveError.sourceUnavailable }
        session.addInput(input)

        let video = AVCaptureVideoDataOutput()
        video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        video.alwaysDiscardsLateVideoFrames = true
        video.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(video) else { throw LiveError.sourceUnavailable }
        session.addOutput(video)

        var audioOn = false
        var mic: AVCaptureDevice?
        if let micID = config.audioDeviceID, await AVCaptureDevice.requestAccess(for: .audio) {
            if micID == device.uniqueID {
                // A muxed card carries its sound on the same input: no second input to add.
                mic = device
            } else if let other = AVCaptureDevice(uniqueID: micID),
                      let micInput = try? AVCaptureDeviceInput(device: other), session.canAddInput(micInput) {
                session.addInput(micInput)
                mic = other
            }
        }
        if mic != nil {
            let audio = AVCaptureAudioDataOutput()
            // Same format the segments store, so the writer only re-packs samples.
            audio.audioSettings = SegmentWriter.audioSettings
            audio.setSampleBufferDelegate(self, queue: queue)
            if session.canAddOutput(audio) {
                session.addOutput(audio)
                audioOn = true
            }
        }
        // The chosen size and rate. Set after the input joins the session (or the session's
        // preset overrides it) and hold the lock until it is running, or it reverts.
        var locked = false
        if let format = config.format, let found = format.match(in: device),
           (try? device.lockForConfiguration()) != nil {
            locked = true
            device.activeFormat = found.0
            device.activeVideoMinFrameDuration = found.1
            device.activeVideoMaxFrameDuration = found.1
        }
        session.commitConfiguration()
        watch(device: device, audio: mic, session: session)

        let frame = device.activeVideoMinFrameDuration
        let fps = frame.isNumeric && frame.seconds > 0 ? 1 / frame.seconds : 30
        queue.sync {
            self.session = session
            self.fps = fps
            self.withAudio = audioOn
        }
        session.startRunning() // blocks until running; we're off the main thread here
        if locked { device.unlockForConfiguration() }
    }

    /// Unplugging the card (or its audio) mid-recording ends things cleanly instead of
    /// leaving a frozen picture: open segments are closed so everything up to the last
    /// frame stays in the buffer.
    private func watch(device: AVCaptureDevice, audio: AVCaptureDevice?, session: AVCaptureSession) {
        let center = NotificationCenter.default
        let videoID = device.uniqueID, videoName = device.localizedName
        let audioID = audio?.uniqueID, audioName = audio?.localizedName ?? "The audio device"
        let lost = center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil,
                                      queue: nil) { [weak self] note in
            guard let self, let gone = (note.object as? AVCaptureDevice)?.uniqueID else { return }
            if gone == videoID {
                self.onEvent(.sourceLost("\(videoName) was disconnected. Recording stopped; everything up to that moment is still in the buffer."))
            } else if gone == audioID {
                self.onEvent(.audioLost("\(audioName) was disconnected. Recording continues without sound."))
            }
        }
        let failed = center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session,
                                        queue: nil) { [weak self] note in
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
            self?.onEvent(.sourceLost("\(videoName) stopped sending video (\(error?.localizedDescription ?? "capture error")). Recording stopped; the buffer is kept."))
        }
        queue.sync { observers = [lost, failed] }
    }

    // MARK: Samples (queue)

    private func handleVideo(_ buffer: CMSampleBuffer) {
        guard !stopped, let pixels = buffer.imageBuffer else { return }
        let pts = buffer.presentationTimeStamp
        guard pts.isNumeric, !(lastVideoPTS.isNumeric && pts <= lastVideoPTS) else { return }
        showPreview(buffer)
        if let format = buffer.formatDescription { lastFrame = (pixels, format) }
        write(buffer, at: pts, pixels: pixels)
    }

    private func write(_ buffer: CMSampleBuffer, at pts: CMTime, pixels: CVPixelBuffer) {
        if origin == nil {
            origin = pts
            size = (CVPixelBufferGetWidth(pixels), CVPixelBufferGetHeight(pixels))
            onEvent(.started(width: size.width, height: size.height, fps: fps))
            current = makeWriter(at: pts)
        } else if rollRequested || current.map({ pts - $0.start >= config.segmentLength }) ?? true {
            roll(at: pts)
        }
        current?.appendVideo(buffer)
        lastVideoPTS = pts
        lastVideoArrival = DispatchTime.now().uptimeNanoseconds
        if let origin { latest.withLock { $0 = pts - origin } }
    }

    private func handleAudio(_ buffer: CMSampleBuffer) {
        guard !stopped, withAudio, origin != nil else { return }
        let start = buffer.presentationTimeStamp
        guard start.isNumeric else { return }
        let end = buffer.duration.isNumeric ? start + buffer.duration : start
        if let draining {
            if start < draining.end { draining.appendAudio(buffer) }
            // Audio arrives in order: once a buffer reaches past the boundary, the old segment has all of its sound.
            if end >= draining.end {
                finish(draining)
                self.draining = nil
            }
        }
        // A buffer that straddles the boundary goes to both; each writer trims it to its own range.
        if let current, end > current.start { current.appendAudio(buffer) }
    }

    private func roll(at pts: CMTime) {
        rollRequested = false
        if let draining { finish(draining) }
        draining = nil
        if let old = current {
            old.end = pts
            if withAudio {
                draining = old
                drainDeadline = DispatchTime.now().uptimeNanoseconds + 300_000_000
            } else {
                finish(old)
            }
        }
        current = makeWriter(at: pts)
    }

    private func makeWriter(at start: CMTime) -> SegmentWriter? {
        let index = nextIndex
        nextIndex += 1
        let url = config.folder.appending(path: String(format: "segment-%06d.mov", index))
        do {
            return try SegmentWriter(index: index, url: url, start: start, width: size.width, height: size.height,
                                     fps: fps, withAudio: withAudio)
        } catch {
            onEvent(.segmentFailed(index: index))
            return nil
        }
    }

    private func finish(_ writer: SegmentWriter) {
        guard let origin else { return }
        let segment = LiveSegment(index: writer.index, url: writer.url,
                                  start: writer.start - origin, end: writer.end - origin)
        let onEvent = onEvent
        writer.finish { ok in onEvent(ok ? .segment(segment) : .segmentFailed(index: segment.index)) }
    }

    // MARK: Heartbeat (queue, 10 Hz)

    private func startHeartbeat() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        heartbeat = timer
    }

    private func tick() {
        guard !stopped else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        if let draining, now > drainDeadline {
            finish(draining) // the audio stopped: don't hold the segment back
            self.draining = nil
        }
        // A still screen sends no frames. Repeat the last one so segments keep rolling
        // and the live edge keeps moving. Timed off the stream's own clock.
        let idle = now - lastVideoArrival
        if stream != nil, let lastFrame, lastVideoPTS.isNumeric,
           idle > 200_000_000 || (rollRequested && idle > 50_000_000) {
            let pts = lastVideoPTS + CMTime(value: CMTimeValue(idle), timescale: 1_000_000_000)
            let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
            if let buffer = try? CMSampleBuffer(imageBuffer: lastFrame.pixels, formatDescription: lastFrame.format,
                                                sampleTiming: timing) {
                write(buffer, at: pts, pixels: lastFrame.pixels)
            }
        }
    }

    // MARK: Preview

    private func showPreview(_ buffer: CMSampleBuffer) {
        guard let preview else { return }
        if preview.status == .failed || preview.requiresFlushToResumeDecoding { preview.flush() }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        preview.enqueue(buffer)
    }

    private static func isCompleteFrame(_ buffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw)
        else { return false }
        return status == .complete
    }
}

extension LiveRecorder: SCStreamOutput, SCStreamDelegate {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .screen: if Self.isCompleteFrame(sampleBuffer) { handleVideo(sampleBuffer) }
        case .audio: handleAudio(sampleBuffer)
        default: break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        // Most often the display was unplugged or the screen locked.
        onEvent(.sourceLost("Screen recording stopped (\(error.localizedDescription)). Everything up to that moment is still in the buffer."))
    }
}

extension LiveRecorder: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output is AVCaptureAudioDataOutput { handleAudio(sampleBuffer) } else { handleVideo(sampleBuffer) }
    }
}
