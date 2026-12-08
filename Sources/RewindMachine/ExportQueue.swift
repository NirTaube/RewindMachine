import Foundation
import Observation
import RewindCore

/// UI-side export state: which clips are exporting and how far along they are.
@MainActor
@Observable
final class ExportQueue {
    private(set) var progress: [Clip.ID: Double] = [:]
    var mode: ExportMode = .fast
    var lastError: String?

    @ObservationIgnored private let exporter = ClipExporter()

    static var folder: URL {
        URL.moviesDirectory.appending(path: "Rewind Machine", directoryHint: .isDirectory)
    }

    func export(_ clip: Clip, store: ClipStore) {
        guard progress[clip.id] == nil else { return }
        progress[clip.id] = 0
        let mode = mode
        Task {
            do {
                try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
                let safe = clip.name.replacingOccurrences(of: "/", with: "-")
                let dest = Self.folder.appending(path: "\(safe).mov")
                let url = try await exporter.export(clip, to: dest, mode: mode) { p in
                    Task { @MainActor in self.progress[clip.id] = p }
                }
                var done = clip
                done.exportedURL = url
                store.update(done)
            } catch {
                lastError = error.localizedDescription
            }
            progress[clip.id] = nil
        }
    }
}
