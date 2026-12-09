@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
import Vision

/// A crop to another shape (9:16 for Reels, Shorts and TikTok; 1:1; 4:5) that follows
/// the subject: faces first, else what Vision finds most eye-catching. The path is
/// worked out once when it's set and saved in the clip, so export is quick and the
/// same every time.
public struct Reframe: Codable, Sendable, Equatable {
    public enum Aspect: String, Codable, Sendable, CaseIterable {
        case vertical = "9:16", square = "1:1", portrait = "4:5", wide = "16:9"
        public var ratio: Double { // width / height
            switch self {
            case .vertical: 9.0 / 16
            case .square: 1
            case .portrait: 4.0 / 5
            case .wide: 16.0 / 9
            }
        }
    }

    /// Where the crop is centered at a moment, as fractions of the frame (0...1, from the
    /// top left). Times are relative to the clip's In.
    public struct Key: Codable, Sendable, Equatable {
        public var time: StoredTime
        public var x: Double
        public var y: Double
        public init(time: CMTime, x: Double, y: Double) {
            self.time = StoredTime(time)
            self.x = x
            self.y = y
        }
    }

    public var aspect: Aspect
    public var keys: [Key]

    public init(aspect: Aspect, keys: [Key] = []) {
        self.aspect = aspect
        self.keys = keys.sorted { $0.time.time < $1.time.time }
    }

    /// The largest `aspect` rect that fits in `source`, in even pixel sizes.
    public func cropSize(for source: CGSize) -> CGSize {
        let ratio = aspect.ratio
        var w = source.width, h = source.height
        if w / h > ratio { w = h * ratio } else { h = w / ratio }
        func even(_ v: CGFloat) -> CGFloat { max(2, (v / 2).rounded(.down) * 2) }
        return CGSize(width: even(w), height: even(h))
    }

    /// The crop's center at `t` seconds into the clip, between keys in a straight line.
    public func center(at t: Double) -> CGPoint {
        guard let first = keys.first else { return CGPoint(x: 0.5, y: 0.5) }
        if t <= first.time.time.seconds { return CGPoint(x: first.x, y: first.y) }
        for (a, b) in zip(keys, keys.dropFirst()) {
            let ta = a.time.time.seconds, tb = b.time.time.seconds
            if t <= tb, tb > ta {
                let f = (t - ta) / (tb - ta)
                return CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
            }
        }
        let last = keys[keys.count - 1]
        return CGPoint(x: last.x, y: last.y)
    }

    /// The crop rect in the frame (top-left origin), kept inside it.
    public func cropRect(at t: Double, source: CGSize) -> CGRect {
        let size = cropSize(for: source), c = center(at: t)
        let x = min(max(0, c.x * source.width - size.width / 2), source.width - size.width)
        let y = min(max(0, c.y * source.height - size.height / 2), source.height - size.height)
        return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    // MARK: Following the subject

    /// Samples the clip, finds the subject in each frame, and smooths the path so the
    /// crop glides instead of twitching. `follow: false` keeps it centered.
    public static func analyze(_ clip: Clip, aspect: Aspect, follow: Bool = true) async throws -> Reframe {
        guard follow else { return Reframe(aspect: aspect) }
        let asset = AVURLAsset(url: clip.source.resolve())
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        let tolerance = CMTime(value: 1, timescale: 10)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        let length = clip.duration.seconds
        let step = max(0.5, length / 240) // at most 240 looks
        var samples: [(Double, CGPoint)] = []
        var t = 0.0
        while t <= length {
            let time = clip.inPoint + CMTime(seconds: t, preferredTimescale: 600)
            if let grabbed = try? await generator.image(at: time), let c = await subject(in: grabbed.image) {
                samples.append((t, c))
            }
            t += step
        }
        guard !samples.isEmpty else { return Reframe(aspect: aspect) }
        return Reframe(aspect: aspect, keys: smooth(samples, step: step))
    }

    /// The subject's center (top-left fractions): the biggest face, else the salient area.
    static func subject(in image: CGImage) async -> CGPoint? {
        if let faces = try? await DetectFaceRectanglesRequest().perform(on: image),
           let face = faces.max(by: { area($0.boundingBox.cgRect) < area($1.boundingBox.cgRect) }) {
            return flip(face.boundingBox.cgRect)
        }
        // Objectness first: its boxes hug the object. Attention saliency leans to the
        // middle of the frame (a square on the left third came back near center), so it
        // is only the fallback when no object stands out.
        for request in [SaliencyKind.objectness, .attention] {
            let boxes = await request.boxes(in: image)
            if let union = boxes.dropFirst().reduce(boxes.first, { $0?.union($1) }) { return flip(union) }
        }
        return nil
    }

    enum SaliencyKind {
        case objectness, attention

        func boxes(in image: CGImage) async -> [CGRect] {
            let observation: SaliencyImageObservation? = switch self {
            case .objectness: try? await GenerateObjectnessBasedSaliencyImageRequest().perform(on: image)
            case .attention: try? await GenerateAttentionBasedSaliencyImageRequest().perform(on: image)
            }
            return observation?.salientObjects.map(\.boundingBox.cgRect) ?? []
        }
    }

    static func area(_ r: CGRect) -> CGFloat { r.width * r.height }

    /// Vision's normalized rects start at the bottom left; ours at the top left.
    static func flip(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: 1 - r.midY) }

    /// A moving average over about two seconds, then a key every second or so, skipping
    /// keys that barely move so a still subject gives a still frame.
    static func smooth(_ samples: [(Double, CGPoint)], step: Double) -> [Key] {
        let radius = max(1, Int((1.0 / step).rounded()))
        var keys: [Key] = []
        for i in samples.indices {
            let lo = max(0, i - radius), hi = min(samples.count - 1, i + radius)
            let window = samples[lo...hi]
            let x = window.reduce(0) { $0 + $1.1.x } / Double(window.count)
            let y = window.reduce(0) { $0 + $1.1.y } / Double(window.count)
            let t = samples[i].0
            if let last = keys.last {
                let moved = abs(last.x - x) > 0.04 || abs(last.y - y) > 0.04
                let due = t - last.time.time.seconds >= 1
                guard moved, due || i == samples.count - 1 else { continue }
            }
            keys.append(Key(time: CMTime(seconds: t, preferredTimescale: 600), x: x, y: y))
        }
        return keys
    }
}
