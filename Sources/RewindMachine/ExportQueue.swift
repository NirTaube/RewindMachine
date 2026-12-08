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
    private(set) var lastExported: URL?
    /// Destinations of exports still in flight, so two queued clips can't pick the same file.
    @ObservationIgnored private var reserved: Set<URL> = []

    @ObservationIgnored private let exporter = ClipExporter()

    static var folder: URL {
        URL.moviesDirectory.appending(path: "Rewind Machine", directoryHint: .isDirectory)
    }

    func export(_ clip: Clip, store: ClipStore) {
        guard progress[clip.id] == nil else { return }
        progress[clip.id] = 0
        let mode = mode
        let reserved = reserved
        let dest = ExportNaming.destination(for: clip, in: Self.folder) {
            reserved.contains($0) || FileManager.default.fileExists(atPath: $0.path)
        }
        self.reserved.insert(dest)
        Task {
            defer { self.reserved.remove(dest) }
            do {
                try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
                let url = try await exporter.export(clip, to: dest, mode: mode) { p in
                    Task { @MainActor in self.progress[clip.id] = p }
                }
                // Keep any rename or retrim made while the export ran.
                if var current = store.clips.first(where: { $0.id == clip.id }) {
                    if current.inPoint == clip.inPoint, current.outPoint == clip.outPoint {
                        current.exportedURL = url
                        store.update(current)
                    }
                }
                lastExported = url
            } catch {
                lastError = error.localizedDescription
            }
            progress[clip.id] = nil
        }
    }
}
