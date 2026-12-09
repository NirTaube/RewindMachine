@preconcurrency import AVFoundation
import QuartzCore
import Foundation

public enum ExportMode: String, CaseIterable, Codable, Sendable {
    /// Copies compressed samples. Near disk speed, zero quality loss.
    /// Starts exactly on the in-point in players that respect edit lists.
    case fast
    /// Hardware HEVC re-encode. Exact everywhere, about realtime or faster.
    case exact

    var preset: String {
        switch self {
        case .fast: AVAssetExportPresetPassthrough
        case .exact: AVAssetExportPresetHEVCHighestQuality
        }
    }
}

public enum ExportError: Error {
    case cannotCreateSession
}

/// Exports clips one at a time (an actor is a serial queue), so two exports never
/// fight over the media engine.
public actor ClipExporter {
    public init() {}

    /// Writes `clip` to `destination`. Writes to a temp file first and moves it into
    /// place, so a crash never leaves a half-written clip.
    public func export(
        _ clip: Clip,
        to destination: URL,
        mode: ExportMode = .fast,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        let asset = AVURLAsset(
            url: clip.source.resolve(),
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])

        let session: AVAssetExportSession
        if !clip.needsRender {
            var preset = mode.preset
            if mode == .fast,
               await !AVAssetExportSession.compatibility(ofExportPreset: preset, with: asset, outputFileType: .mov) {
                preset = ExportMode.exact.preset // passthrough can't write this source into .mov
            }
            guard let s = AVAssetExportSession(asset: asset, presetName: preset) else {
                throw ExportError.cannotCreateSession
            }
            s.timeRange = clip.timeRange
            session = s
        } else {
            // Burned-in layers and reframing need new pixels: always Exact, whatever the toolbar says.
            session = try await layeredSession(clip, asset)
        }

        let temp = destination.deletingLastPathComponent()
            .appending(path: ".\(UUID().uuidString).mov")
        // AVAssetExportSession isn't Sendable, but its `states` stream is meant to be
        // read while `export` runs on another task.
        nonisolated(unsafe) let observed = session
        let watcher = Task {
            guard let progress else { return }
            for await state in observed.states(updateInterval: 0.1) {
                if case .exporting(let p) = state { progress(p.fractionCompleted) }
            }
        }
        defer { watcher.cancel() }

        try await session.export(to: temp, as: .mov)
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: destination)
        }
        // Captions also go beside the movie as real subtitles (.srt).
        _ = try? Subtitles.writeSidecar(for: clip, beside: destination)
        progress?(1)
        return destination
    }

    /// Clips one after another into a single movie (a highlight reel), each with its own
    /// layers and reframe, in the first clip's shape. `theme` restyles every clip's layers.
    public func exportReel(_ clips: [Clip], to destination: URL, theme: ClipTheme? = nil,
                           progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        guard !clips.isEmpty else { throw ExportError.cannotCreateSession }
        let session = try await renderSession(clips, theme: theme)
        let temp = destination.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).mov")
        nonisolated(unsafe) let observed = session
        let watcher = Task {
            guard let progress else { return }
            for await state in observed.states(updateInterval: 0.1) {
                if case .exporting(let p) = state { progress(p.fractionCompleted) }
            }
        }
        defer { watcher.cancel() }
        try await session.export(to: temp, as: .mov)
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: destination)
        }
        progress?(1)
        return destination
    }

    /// Just the clip, starting at zero, cropped to its reframe and with its layers
    /// rendered over the video.
    private func layeredSession(_ clip: Clip, _ asset: AVURLAsset) async throws -> AVAssetExportSession {
        try await renderSession([clip], theme: nil)
    }

    /// One piece of a render: a clip placed at `start` on the output timeline.
    private struct Segment {
        let clip: Clip
        let start: CMTime
        let display: CGSize
        /// Natural frame → upright frame with its origin at zero.
        let upright: CGAffineTransform
    }

    /// The clips back to back on one video and one audio track, each shown upright,
    /// cropped to its reframe and fitted to the render size, with all layers on top.
    private func renderSession(_ clips: [Clip], theme: ClipTheme?) async throws -> AVAssetExportSession {
        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw ExportError.cannotCreateSession }

        var segments: [Segment] = []
        var cursor = CMTime.zero
        for clip in clips {
            let asset = AVURLAsset(url: clip.source.resolve(), options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let video = try await asset.loadTracks(withMediaType: .video).first else { continue }
            try videoTrack.insertTimeRange(clip.timeRange, of: video, at: cursor)
            if let audio = try await asset.loadTracks(withMediaType: .audio).first {
                try audioTrack.insertTimeRange(clip.timeRange, of: audio, at: cursor)
            }
            let transform = try await video.load(.preferredTransform)
            let natural = try await video.load(.naturalSize)
            let shown = CGRect(origin: .zero, size: natural).applying(transform)
            segments.append(Segment(clip: clip, start: cursor,
                                    display: CGSize(width: abs(shown.width), height: abs(shown.height)),
                                    upright: transform.concatenating(CGAffineTransform(translationX: -shown.minX, y: -shown.minY))))
            cursor = cursor + clip.duration
        }
        guard let first = segments.first else { throw ExportError.cannotCreateSession }
        if audioTrack.segments.isEmpty { composition.removeTrack(audioTrack) }

        var video = try await AVVideoComposition.Configuration(for: composition)
        let render = first.clip.reframe?.cropSize(for: first.display) ?? first.display
        video.renderSize = render

        // Each segment: upright, then its crop (moving with the reframe's keys), then
        // scaled to fit the render size and centered.
        video.instructions = segments.map { seg in
            let duration = seg.clip.duration.seconds
            func crop(_ t: Double) -> CGRect {
                seg.clip.reframe?.cropRect(at: t, source: seg.display) ?? CGRect(origin: .zero, size: seg.display)
            }
            // A transform only moves the picture; the crop rectangle is what hides the
            // rest of the frame. It's in the track's own pixels, before its rotation.
            func sourceCrop(_ t: Double) -> CGRect { crop(t).applying(seg.upright.inverted()) }
            func at(_ t: Double) -> CGAffineTransform {
                let crop = crop(t)
                let scale = min(render.width / crop.width, render.height / crop.height)
                let dx = (render.width - crop.width * scale) / 2, dy = (render.height - crop.height * scale) / 2
                return seg.upright
                    .concatenating(CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
                    .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                    .concatenating(CGAffineTransform(translationX: dx, y: dy))
            }
            var layer = AVVideoCompositionLayerInstruction.Configuration(trackID: videoTrack.trackID)
            layer.setTransform(at(0), at: seg.start)
            layer.setCropRectangle(sourceCrop(0), at: seg.start)
            if let reframe = seg.clip.reframe {
                let times = ([0] + reframe.keys.map { $0.time.time.seconds } + [duration]).filter { $0 >= 0 && $0 <= duration }
                for (a, b) in zip(times, times.dropFirst()) where b > a {
                    let range = CMTimeRange(start: seg.start + CMTime(seconds: a, preferredTimescale: 600),
                                            end: seg.start + CMTime(seconds: b, preferredTimescale: 600))
                    layer.addTransformRamp(.init(timeRange: range, start: at(a), end: at(b)))
                    layer.addCropRectangleRamp(.init(timeRange: range, start: sourceCrop(a), end: sourceCrop(b)))
                }
            }
            let instruction = AVVideoCompositionInstruction.Configuration(
                layerInstructions: [AVVideoCompositionLayerInstruction(configuration: layer)],
                timeRange: CMTimeRange(start: seg.start, duration: seg.clip.duration))
            return AVVideoCompositionInstruction(configuration: instruction)
        }

        if segments.contains(where: { !$0.clip.layers.isEmpty }) {
            let parent = CALayer(), videoLayer = CALayer()
            parent.frame = CGRect(origin: .zero, size: render)
            videoLayer.frame = parent.frame
            parent.addSublayer(videoLayer)
            for seg in segments where !seg.clip.layers.isEmpty {
                let offset = seg.start.seconds
                parent.addSublayer(LayerRenderer.overlay(
                    for: seg.clip.layers, duration: seg.clip.duration, size: render,
                    begin: offset > 0 ? offset : AVCoreAnimationBeginTimeAtZero,
                    look: theme?.look ?? seg.clip.look))
            }
            video.animationTool = AVVideoCompositionCoreAnimationTool(
                configuration: .init(postProcessingAsVideoLayer: videoLayer, containingLayer: parent))
        }

        guard let session = AVAssetExportSession(asset: composition, presetName: ExportMode.exact.preset) else {
            throw ExportError.cannotCreateSession
        }
        session.videoComposition = AVVideoComposition(configuration: video)
        return session
    }
}
