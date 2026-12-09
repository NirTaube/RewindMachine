@preconcurrency import AVFoundation

/// Writes one segment of the live buffer: hardware HEVC video and 16-bit PCM audio
/// in a .mov. Only ever touched on the recorder's capture queue.
final class SegmentWriter {
    let index: Int
    let url: URL
    /// Capture-clock time of the first frame. The session starts here, so the file's
    /// time zero is this frame.
    let start: CMTime
    /// Capture-clock time the segment ends: the next segment's first frame.
    var end: CMTime = .invalid
    private(set) var droppedFrames = 0

    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let audio: AVAssetWriterInput?

    init(index: Int, url: URL, start: CMTime, width: Int, height: Int, fps: Double, withAudio: Bool) throws {
        self.index = index
        self.url = url
        self.start = start
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)

        // ~0.06 bits per pixel per frame is clean HEVC for screen and camera content:
        // 1080p60 ≈ 7.5 Mb/s, 4K60 ≈ 30 Mb/s.
        let bitrate = min(max(Double(width * height) * fps * 0.06, 3_000_000), 50_000_000)
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(bitrate),
                AVVideoExpectedSourceFrameRateKey: Int(fps.rounded()),
                // A keyframe every second: seeks into the buffer land fast, and Fast
                // (passthrough) clips start close to the In point.
                AVVideoMaxKeyFrameIntervalDurationKey: 1,
                // No B-frames: lower encode latency, and frames come out in order.
                AVVideoAllowFrameReorderingKey: false,
            ] as [String: Any],
        ])
        video.expectsMediaDataInRealTime = true
        guard writer.canAdd(video) else { throw writer.error ?? LiveError.emptySegment }
        writer.add(video)

        if withAudio {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.audioSettings)
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) { writer.add(input); audio = input } else { audio = nil }
        } else {
            audio = nil
        }

        guard writer.startWriting() else { throw writer.error ?? LiveError.emptySegment }
        writer.startSession(atSourceTime: start)
    }

    /// PCM, not AAC: every AAC segment would start with encoder priming, which clicks at
    /// each segment boundary when they are played back to back. 48 kHz stereo 16-bit is
    /// 192 KB/s. Fixed, so the writer needs no format hint from the first sample.
    static var audioSettings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
    }

    func appendVideo(_ buffer: CMSampleBuffer) {
        guard writer.status == .writing else { return }
        // Realtime: never wait for the encoder. A frame it can't take is dropped.
        if !video.isReadyForMoreMediaData || !video.append(buffer) { droppedFrames += 1 }
    }

    /// Audio that starts a little before `start` is fine: the writer trims it to the session.
    func appendAudio(_ buffer: CMSampleBuffer) {
        guard writer.status == .writing, let audio, audio.isReadyForMoreMediaData else { return }
        audio.append(buffer)
    }

    /// Ends the segment at `end` and finishes the file in the background.
    func finish(completion: @escaping @Sendable (Bool) -> Void) {
        guard writer.status == .writing, end.isNumeric, end > start else {
            writer.cancelWriting()
            completion(false)
            return
        }
        video.markAsFinished()
        audio?.markAsFinished()
        writer.endSession(atSourceTime: end)
        nonisolated(unsafe) let writer = writer
        writer.finishWriting { completion(writer.status == .completed) }
    }
}
