@preconcurrency import AVFoundation
import CoreMedia
import Foundation
import SoundAnalysis
import Speech

/// One decode of a video's audio, shared by three listeners: on-device transcription
/// (SpeechAnalyzer), sound classification (SoundAnalysis: laughter, applause, cheering…)
/// and a loudness envelope. Runs off the main actor; cancelling the task stops it.
enum AudioPass {
    struct Output: Sendable {
        var words: [Word]?
        var language: String?
        var sounds: [SoundEvent]?
        var loudness: [Float]
        var loudnessPerSecond: Int
        /// Why speech was skipped, if it was (no model for the language, unsupported Mac…).
        var speechNote: String?
    }

    static let loudnessPerSecond = 4

    static func run(url: URL, duration: CMTime, speech: Bool, sounds: Bool,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> Output {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            return Output(words: speech ? [] : nil, language: nil, sounds: sounds ? [] : nil,
                          loudness: [], loudnessPerSecond: loudnessPerSecond, speechNote: "This video has no sound.")
        }

        // Speech: pick the user's language if it has an on-device model, else English.
        var transcriber: SpeechTranscriber?
        var analyzer: SpeechAnalyzer?
        var language: String?
        var speechNote: String?
        if speech {
            do {
                let locale = await transcriptionLocale()
                guard let locale else { throw IndexError.speechUnavailable("No on-device transcription for this language.") }
                let t = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                          attributeOptions: [.audioTimeRange])
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [t]) {
                    try await request.downloadAndInstall()
                }
                transcriber = t
                analyzer = SpeechAnalyzer(modules: [t])
                language = locale.identifier(.bcp47)
            } catch {
                speechNote = "Transcription is unavailable: \(error.localizedDescription)"
            }
        }

        let speechFormat: AVAudioFormat?
        if let transcriber {
            speechFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
        } else {
            speechFormat = nil
        }
        let format = speechFormat
            ?? AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!

        // Reader decodes straight to the format the transcriber wants: mono PCM.
        let reader = try AVAssetReader(asset: asset)
        let isFloat = format.commonFormat == .pcmFormatFloat32
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: isFloat ? 32 : 16,
            AVLinearPCMIsFloatKey: isFloat,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw IndexError.unreadable("Can't read this video's audio.") }
        reader.add(output)

        // Transcriber input stream and results collector.
        let (inputs, inputBuilder) = AsyncStream<AnalyzerInput>.makeStream()
        var wordsTask: Task<[Word], any Error>?
        if let transcriber, let analyzer {
            try await analyzer.start(inputSequence: inputs)
            wordsTask = Task { try await collectWords(transcriber) }
        }

        // Sound classifier.
        let collector = SoundCollector()
        var soundAnalyzer: SNAudioStreamAnalyzer?
        if sounds {
            let analyzer = SNAudioStreamAnalyzer(format: format)
            let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
            try analyzer.add(request, withObserver: collector)
            soundAnalyzer = analyzer
        }

        guard reader.startReading() else { throw IndexError.unreadable(reader.error?.localizedDescription ?? "Can't read this video's audio.") }

        var loudness = LoudnessMeter(sampleRate: format.sampleRate, perSecond: loudnessPerSecond)
        var framePosition: AVAudioFramePosition = 0
        let total = max(1, duration.seconds)
        var lastReported = 0.0
        while let sample = output.copyNextSampleBuffer() {
            if Task.isCancelled {
                reader.cancelReading()
                inputBuilder.finish()
                await analyzer?.cancelAndFinishNow()
                throw CancellationError()
            }
            guard let buffer = pcmBuffer(sample, format: format) else { continue }
            loudness.add(buffer)
            soundAnalyzer?.analyze(buffer, atAudioFramePosition: framePosition)
            framePosition += AVAudioFramePosition(buffer.frameLength)
            if transcriber != nil { inputBuilder.yield(AnalyzerInput(buffer: buffer)) }

            let fraction = CMSampleBufferGetPresentationTimeStamp(sample).seconds / total
            if fraction - lastReported >= 0.01 { lastReported = fraction; progress(min(0.99, fraction)) }
        }
        inputBuilder.finish()
        soundAnalyzer?.completeAnalysis()

        var words: [Word]?
        if let analyzer, let wordsTask {
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            words = try await wordsTask.value
        } else if speech {
            words = nil
        }
        progress(1)
        return Output(words: words, language: language, sounds: sounds ? collector.events() : nil,
                      loudness: loudness.levels, loudnessPerSecond: loudnessPerSecond, speechNote: speechNote)
    }

    /// The user's language when it can be transcribed on device, otherwise US English.
    private static func transcriptionLocale() async -> Locale? {
        guard SpeechTranscriber.isAvailable else { return nil }
        if let match = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) { return match }
        return await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US"))
    }

    /// Final results only, one `Word` per timed run of text.
    private static func collectWords(_ transcriber: SpeechTranscriber) async throws -> [Word] {
        var words: [Word] = []
        for try await result in transcriber.results {
            let text = result.text
            for run in text.runs {
                guard let range = run.audioTimeRange else { continue }
                let piece = String(text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !piece.isEmpty else { continue }
                words.append(Word(piece, start: range.start, end: range.end))
            }
        }
        return words.sorted { $0.start < $1.start }
    }

    private static func pcmBuffer(_ sample: CMSampleBuffer, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }
}

public enum IndexError: Error, LocalizedError, Equatable {
    case unreadable(String)
    case speechUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let why), .speechUnavailable(let why): why
        }
    }
}

/// RMS level per bucket (a quarter second by default).
struct LoudnessMeter {
    private(set) var levels: [Float] = []
    private let bucketFrames: Int
    private var sum: Float = 0
    private var count = 0

    init(sampleRate: Double, perSecond: Int) {
        bucketFrames = max(1, Int(sampleRate) / max(1, perSecond))
    }

    mutating func add(_ buffer: AVAudioPCMBuffer) {
        let n = Int(buffer.frameLength)
        if let floats = buffer.floatChannelData?[0] {
            for i in 0..<n { push(floats[i]) }
        } else if let ints = buffer.int16ChannelData?[0] {
            for i in 0..<n { push(Float(ints[i]) / 32_768) }
        }
    }

    /// Feeds samples directly; for tests.
    mutating func add(samples: [Float]) { for s in samples { push(s) } }

    private mutating func push(_ sample: Float) {
        sum += sample * sample
        count += 1
        if count == bucketFrames {
            levels.append(min(1, (sum / Float(count)).squareRoot()))
            sum = 0
            count = 0
        }
    }
}

/// Collects SoundAnalysis windows and merges neighbours with the same label into events.
final class SoundCollector: NSObject, SNResultsObserving, @unchecked Sendable {
    private let lock = NSLock()
    private var windows: [SoundWindow] = []

    func request(_ request: any SNRequest, didProduce result: any SNResult) {
        guard let result = result as? SNClassificationResult,
              let top = result.classifications.first else { return }
        let window = SoundWindow(label: top.identifier, start: result.timeRange.start,
                                 end: result.timeRange.end, confidence: top.confidence)
        lock.withLock { windows.append(window) }
    }

    func events() -> [SoundEvent] {
        SoundEvents.merge(lock.withLock { windows })
    }
}

struct SoundWindow: Sendable {
    var label: String
    var start: CMTime
    var end: CMTime
    var confidence: Double
}

enum SoundEvents {
    /// Labels too common to be moments on their own.
    static let ignored: Set<String> = ["speech", "silence", "noise", "white_noise", "pink_noise", "hum", "breathing"]

    /// Windows of the same confident label that touch or nearly touch become one event.
    static func merge(_ windows: [SoundWindow], minimumConfidence: Double = 0.6,
                      gap: CMTime = CMTime(value: 1, timescale: 1)) -> [SoundEvent] {
        var events: [SoundEvent] = []
        var open: [String: SoundEvent] = [:]
        for w in windows.sorted(by: { $0.start < $1.start })
        where w.confidence >= minimumConfidence && !ignored.contains(w.label) {
            if var e = open[w.label], w.start <= e.end.time + gap {
                e.end = IndexTime(max(e.end.time, w.end))
                e.confidence = max(e.confidence, w.confidence)
                open[w.label] = e
            } else {
                if let e = open[w.label] { events.append(e) }
                open[w.label] = SoundEvent(w.label, start: w.start, end: w.end, confidence: w.confidence)
            }
        }
        events.append(contentsOf: open.values)
        return events.sorted { $0.start < $1.start }
    }
}
