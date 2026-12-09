import CoreTransferable
import Foundation
import Observation
import RewindCore
import UniformTypeIdentifiers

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

    @ObservationIgnored private var running: [Clip.ID: Task<URL, any Error>] = [:]

    func export(_ clip: Clip, store: ClipStore) { start(clip, store: store) }

    /// Joins `clips` into one movie named `name` in the export folder.
    func reel(_ clips: [Clip], name: String, theme: ClipTheme?) async throws -> URL {
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let named = Clip(name: name, source: clips[0].source, inPoint: .zero, outPoint: .zero)
        let dest = ExportNaming.destination(for: named, in: Self.folder) {
            self.reserved.contains($0) || FileManager.default.fileExists(atPath: $0.path)
        }
        reserved.insert(dest)
        defer { reserved.remove(dest) }
        do {
            let url = try await exporter.exportReel(clips, to: dest, theme: theme)
            lastExported = url
            return url
        } catch {
            lastError = error.localizedDescription
            throw error
        }
    }

    /// The clip as a file, for dragging it out of the app: its export if that still
    /// exists, otherwise it is exported now (joining an export already in flight).
    func file(for clip: Clip, store: ClipStore) async throws -> URL {
        let current = store.clips.first { $0.id == clip.id } ?? clip
        if let url = current.exportedURL, FileManager.default.fileExists(atPath: url.path) { return url }
        return try await start(current, store: store).value
    }

    @discardableResult
    private func start(_ clip: Clip, store: ClipStore) -> Task<URL, any Error> {
        if let task = running[clip.id] { return task }
        progress[clip.id] = 0
        let mode = mode
        let reserved = reserved
        let dest = ExportNaming.destination(for: clip, in: Self.folder) {
            reserved.contains($0) || FileManager.default.fileExists(atPath: $0.path)
        }
        self.reserved.insert(dest)
        let task = Task<URL, any Error> {
            defer {
                self.reserved.remove(dest)
                self.running[clip.id] = nil
                self.progress[clip.id] = nil
            }
            do {
                try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
                let url = try await exporter.export(clip, to: dest, mode: mode) { p in
                    Task { @MainActor in if self.running[clip.id] != nil { self.progress[clip.id] = p } }
                }
                // Keep any rename or retrim made while the export ran.
                if var current = store.clips.first(where: { $0.id == clip.id }),
                   current.inPoint == clip.inPoint, current.outPoint == clip.outPoint {
                    current.exportedURL = url
                    store.update(current)
                }
                lastExported = url
                return url
            } catch {
                lastError = error.localizedDescription
                throw error
            }
        }
        running[clip.id] = task
        return task
    }
}

/// What a clip is when it is dragged out of the sidebar: a movie file of just that clip.
/// The file is produced when the drop lands, so an unexported clip is exported on the way
/// out instead of handing over the whole source video.
struct ClipFile: Transferable {
    let clip: Clip
    let file: @Sendable (Clip) async throws -> URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .quickTimeMovie) { item in
            SentTransferredFile(try await item.file(item.clip))
        }
    }
}
