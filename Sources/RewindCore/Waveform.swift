@preconcurrency import AVFoundation

/// Audio peaks for the lane under the filmstrip. Decodes the first audio track once,
/// off the main actor, down-mixed to mono at a low sample rate: the lane is a few
/// hundred points wide, so full-rate audio would be wasted work.
public actor Waveform {
    private let cache = NSCache<NSString, Box>()
    private final class Box { let peaks: [Float]; init(_ p: [Float]) { peaks = p } }

    public init() {}

    /// `count` peaks in 0...1 covering the whole file, or an empty array when the file
    /// has no audio or can't be read. Cancelling the calling task stops the decode.
    public func peaks(url: URL, count: Int) async -> [Float] {
        guard count > 0 else { return [] }
        let key = "\(url.path)#\(count)" as NSString
        if let hit = cache.object(forKey: key) { return hit.peaks }

        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let duration = try? await asset.load(.duration), duration.seconds > 0,
              let reader = try? AVAssetReader(asset: asset) else { return [] }

        let sampleRate = 8_000.0
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }

        let total = max(1, Int(duration.seconds * sampleRate))
        var builder = PeakBuilder(count: count, totalSamples: total)
        while let buffer = output.copyNextSampleBuffer() {
            if Task.isCancelled { reader.cancelReading(); return [] }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var samples = [Int16](repeating: 0, count: length / 2)
            let status = samples.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
            }
            if status == kCMBlockBufferNoErr { builder.add(samples) }
        }
        guard reader.status == .completed else { return [] }
        let peaks = builder.peaks
        cache.setObject(Box(peaks), forKey: key)
        return peaks
    }
}

/// Folds a stream of samples into a fixed number of peaks. Separate from the reader so
/// it can be tested without a media file.
struct PeakBuilder {
    private(set) var peaks: [Float]
    private let totalSamples: Int
    private var seen = 0

    init(count: Int, totalSamples: Int) {
        peaks = [Float](repeating: 0, count: max(1, count))
        self.totalSamples = max(1, totalSamples)
    }

    mutating func add(_ samples: [Int16]) {
        let count = peaks.count
        for sample in samples {
            let bucket = min(count - 1, seen * count / totalSamples)
            let level = Float(abs(Int32(sample))) / 32_768
            if level > peaks[bucket] { peaks[bucket] = level }
            seen += 1
        }
    }
}
