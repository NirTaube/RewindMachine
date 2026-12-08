@preconcurrency import AVFoundation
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

        var preset = mode.preset
        if mode == .fast,
           await !AVAssetExportSession.compatibility(ofExportPreset: preset, with: asset, outputFileType: .mov) {
            preset = ExportMode.exact.preset // passthrough can't write this source into .mov
        }
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw ExportError.cannotCreateSession
        }
        session.timeRange = clip.timeRange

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
        progress?(1)
        return destination
    }
}
