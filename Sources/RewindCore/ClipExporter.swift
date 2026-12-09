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

    /// Just the clip, starting at zero, cropped to its reframe and with its layers
    /// rendered over the video.
    private func layeredSession(_ clip: Clip, _ asset: AVURLAsset) async throws -> AVAssetExportSession {
        let composition = AVMutableComposition()
        var videoTrack: AVMutableCompositionTrack?
        var transform = CGAffineTransform.identity
        var natural = CGSize.zero
        for type in [AVMediaType.video, .audio] {
            for track in try await asset.loadTracks(withMediaType: type) {
                guard let copy = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
                else { continue }
                try copy.insertTimeRange(clip.timeRange, of: track, at: .zero)
                if type == .video, videoTrack == nil {
                    transform = try await track.load(.preferredTransform)
                    natural = try await track.load(.naturalSize)
                    copy.preferredTransform = transform
                    videoTrack = copy
                }
            }
        }
        var video = try await AVVideoComposition.Configuration(for: composition)

        if let reframe = clip.reframe, let videoTrack {
            // The upright frame, then the moving crop: one transform per key, ramped between them.
            let shown = CGRect(origin: .zero, size: natural).applying(transform)
            let display = CGSize(width: abs(shown.width), height: abs(shown.height))
            let upright = transform.concatenating(CGAffineTransform(translationX: -shown.minX, y: -shown.minY))
            video.renderSize = reframe.cropSize(for: display)
            func at(_ t: Double) -> CGAffineTransform {
                let crop = reframe.cropRect(at: t, source: display)
                return upright.concatenating(CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
            }
            var layer = AVVideoCompositionLayerInstruction.Configuration(trackID: videoTrack.trackID)
            let times = ([0] + reframe.keys.map { $0.time.time.seconds } + [clip.duration.seconds])
                .filter { $0 >= 0 && $0 <= clip.duration.seconds }
            layer.setTransform(at(0), at: .zero)
            for (a, b) in zip(times, times.dropFirst()) where b > a {
                let range = CMTimeRange(start: CMTime(seconds: a, preferredTimescale: 600),
                                        end: CMTime(seconds: b, preferredTimescale: 600))
                layer.addTransformRamp(.init(timeRange: range, start: at(a), end: at(b)))
            }
            let instruction = AVVideoCompositionInstruction.Configuration(
                layerInstructions: [AVVideoCompositionLayerInstruction(configuration: layer)],
                timeRange: CMTimeRange(start: .zero, duration: composition.duration))
            video.instructions = [AVVideoCompositionInstruction(configuration: instruction)]
        }

        let size = video.renderSize
        if !clip.layers.isEmpty {
            let parent = CALayer(), videoLayer = CALayer()
            parent.frame = CGRect(origin: .zero, size: size)
            videoLayer.frame = parent.frame
            parent.addSublayer(videoLayer)
            parent.addSublayer(LayerRenderer.overlay(for: clip.layers, duration: clip.duration, size: size,
                                                     begin: AVCoreAnimationBeginTimeAtZero, look: clip.look))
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
