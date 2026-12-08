@preconcurrency import AVFoundation
import CoreGraphics

/// Small, cached frames for the filmstrip and the clip sidebar. Runs off the main actor.
public actor Thumbnails {
    private let cache = NSCache<NSString, CGImage>()
    private var assets: [URL: AVURLAsset] = [:]

    public init() { cache.countLimit = 2_000 }

    /// Filmstrip frames: nearest keyframe is fine and much faster.
    /// Calls `deliver` as each frame arrives so the strip fills in progressively.
    public func filmstrip(
        url: URL,
        times: [CMTime],
        size: CGSize,
        deliver: @Sendable @MainActor (Int, CGImage) -> Void
    ) async {
        let gen = generator(url: url, size: size, exact: false)
        var index: [String: Int] = [:] // keyed by value/timescale (CMTime isn't reliably Hashable)
        var pending: [CMTime] = []
        for (i, t) in times.enumerated() {
            if let hit = cache.object(forKey: key(url, t, size)) {
                await deliver(i, hit)
            } else {
                index[id(t)] = i
                pending.append(t)
            }
        }
        guard !index.isEmpty else { return }
        for await result in gen.images(for: pending) {
            if Task.isCancelled { return }
            guard let image = try? result.image, let i = index[id(result.requestedTime)] else { continue }
            cache.setObject(image, forKey: key(url, result.requestedTime, size))
            await deliver(i, image)
        }
    }

    /// One exact frame, e.g. a clip's in-point for its sidebar row.
    public func frame(url: URL, at time: CMTime, size: CGSize) async -> CGImage? {
        let k = key(url, time, size)
        if let hit = cache.object(forKey: k) { return hit }
        guard let image = try? await generator(url: url, size: size, exact: true).image(at: time).image else {
            return nil
        }
        cache.setObject(image, forKey: k)
        return image
    }

    private func generator(url: URL, size: CGSize, exact: Bool) -> AVAssetImageGenerator {
        // One asset per source: a sidebar of 500 clips from one file opens it once, not 500 times.
        // shortcut: never evicted, fine for the handful of sources a session uses; bound it if that changes.
        let asset = assets[url] ?? AVURLAsset(url: url)
        assets[url] = asset
        let gen = AVAssetImageGenerator(asset: asset)
        gen.maximumSize = size // only what we draw, never full frames
        gen.appliesPreferredTrackTransform = true
        let tolerance: CMTime = exact ? .zero : .positiveInfinity
        gen.requestedTimeToleranceBefore = tolerance
        gen.requestedTimeToleranceAfter = tolerance
        return gen
    }

    private func id(_ t: CMTime) -> String { "\(t.value)/\(t.timescale)" }

    private func key(_ url: URL, _ t: CMTime, _ size: CGSize) -> NSString {
        "\(url.path)#\(id(t))@\(Int(size.width))" as NSString
    }
}
