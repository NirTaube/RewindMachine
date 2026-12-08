@preconcurrency import AVFoundation
import CoreVideo

/// Finds hard cuts so the magnet can snap marks to them. Runs only when asked
/// ("Detect scenes"): it decodes the whole video once at thumbnail size with the
/// hardware decoder, off the main actor, and compares the brightness of neighbouring frames.
public actor SceneDetector {
    public init() {}

    /// Times of the first frame of each new scene. `progress` goes 0...1.
    /// Cancelling the calling task stops the decode and returns what was found so far.
    public func cuts(
        url: URL,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async -> [CMTime] {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let duration = try? await asset.load(.duration), duration.seconds > 0,
              let reader = try? AVAssetReader(asset: asset) else { return [] }

        // Tiny luma-first frames: enough to see a cut, cheap to compare.
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: 64,
            kCVPixelBufferHeightKey as String: 36,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }

        var finder = CutFinder()
        var previous: [UInt8]?
        var lastReported = 0.0
        while let buffer = output.copyNextSampleBuffer() {
            if Task.isCancelled { reader.cancelReading(); break }
            guard let pixels = CMSampleBufferGetImageBuffer(buffer), let luma = Self.luma(pixels) else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(buffer)
            if let previous, previous.count == luma.count {
                finder.add(difference: Self.difference(previous, luma), at: time)
            }
            previous = luma
            let fraction = time.seconds / duration.seconds
            if fraction - lastReported >= 0.01 { lastReported = fraction; progress?(min(1, fraction)) }
        }
        progress?(1)
        return finder.cuts
    }

    private static func luma(_ buffer: CVPixelBuffer) -> [UInt8]? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        var out = [UInt8](repeating: 0, count: width * height)
        out.withUnsafeMutableBytes { dest in
            for row in 0..<height {
                dest.baseAddress!.advanced(by: row * width)
                    .copyMemory(from: base.advanced(by: row * stride), byteCount: width)
            }
        }
        return out
    }

    /// Mean absolute brightness change per pixel, 0...1.
    private static func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        var sum = 0
        for i in a.indices { sum += abs(Int(a[i]) - Int(b[i])) }
        return Double(sum) / Double(a.count * 255)
    }
}

/// Decides which frame-to-frame differences are cuts. A cut is a jump that is big in
/// absolute terms and several times the recent motion, so fast action and camera pans
/// don't count. Separate from the reader so it can be tested without a media file.
struct CutFinder {
    private(set) var cuts: [CMTime] = []
    private var recent: [Double] = []
    private var lastCut: CMTime?

    let threshold: Double
    let ratio: Double
    let minimumGap: CMTime

    init(threshold: Double = 0.12, ratio: Double = 3, minimumGap: CMTime = CMTime(value: 1, timescale: 2)) {
        self.threshold = threshold
        self.ratio = ratio
        self.minimumGap = minimumGap
    }

    mutating func add(difference: Double, at time: CMTime) {
        let average = recent.isEmpty ? 0 : recent.reduce(0, +) / Double(recent.count)
        let farEnough = lastCut.map { time - $0 >= minimumGap } ?? true
        let isJump = difference >= threshold && difference >= average * ratio
        if isJump, farEnough {
            cuts.append(time)
            lastCut = time
            recent.removeAll(keepingCapacity: true) // the new scene has its own motion level
        } else if isJump {
            // A flash too close to the last cut: not a cut, and not motion either, so it
            // must not raise the average and hide the next real cut.
        } else {
            recent.append(difference)
            if recent.count > 12 { recent.removeFirst() }
        }
    }
}
