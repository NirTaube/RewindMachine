@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import QuartzCore
import UniformTypeIdentifiers
import Vision

/// A cover image for a clip: the best-looking frame (Vision's aesthetics score, which
/// also marks blurry and "utility" shots down), with an optional title in the clip's
/// theme, saved as a PNG for YouTube, Slack or a thumbnail.
public enum CoverMaker {
    public static var folder: URL {
        URL.moviesDirectory.appending(path: "Rewind Machine", directoryHint: .isDirectory)
    }

    /// Picks a frame, draws `title` on it and writes `<clip name> cover.png`. Returns the file.
    public static func make(for clip: Clip, title: String?, in folder: URL = folder, candidates: Int = 8) async throws -> URL {
        let asset = AVURLAsset(url: clip.source.resolve())
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1920, height: 1920)
        let tolerance = CMTime(value: 1, timescale: 10)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        var best: (CGImage, Float)?
        let n = max(1, candidates)
        for i in 0..<n {
            // Spread across the middle 80%: first and last frames are often transitions.
            let fraction = 0.1 + 0.8 * (Double(i) + 0.5) / Double(n)
            let time = clip.inPoint + CMTimeMultiplyByFloat64(clip.duration, multiplier: fraction)
            guard let grabbed = try? await generator.image(at: time) else { continue }
            let image = grabbed.image
            let score = await aesthetics(image)
            if best == nil || score > best!.1 { best = (image, score) }
        }
        guard let frame = best?.0 else { throw ActionError.unavailable("Couldn't read frames from this clip.") }

        let size = CGSize(width: frame.width, height: frame.height)
        guard let context = CGContext(data: nil, width: frame.width, height: frame.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ActionError.unavailable("Couldn't draw the cover.")
        }
        context.draw(frame, in: CGRect(origin: .zero, size: size))
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            let root = CALayer()
            root.frame = CGRect(origin: .zero, size: size)
            root.addSublayer(LayerRenderer.textCard(title, style: .title, placement: .bottom, size: size, look: clip.look, scale: 1))
            root.render(in: context)
        }
        guard let cover = context.makeImage() else { throw ActionError.unavailable("Couldn't draw the cover.") }

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = clip.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let url = folder.appending(path: "\(safe) cover.png")
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ActionError.unavailable("Couldn't write \(url.lastPathComponent).")
        }
        CGImageDestinationAddImage(dest, cover, nil)
        guard CGImageDestinationFinalize(dest) else { throw ActionError.unavailable("Couldn't write \(url.lastPathComponent).") }
        return url
    }

    /// -1...1, higher looks better; 0 when Vision can't say.
    static func aesthetics(_ image: CGImage) async -> Float {
        guard let result = try? await CalculateImageAestheticsScoresRequest().perform(on: image) else { return 0 }
        return result.isUtility ? result.overallScore - 0.5 : result.overallScore
    }
}
