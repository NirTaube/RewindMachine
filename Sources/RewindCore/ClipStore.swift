import CoreMedia
import Foundation
import Observation

/// The clip sidebar's data. A small JSON file in Application Support. No database.
@MainActor
@Observable
public final class ClipStore {
    public private(set) var clips: [Clip] = []
    private let fileURL: URL

    public init(fileURL: URL = ClipStore.defaultURL) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([Clip].self, from: data) {
            clips = saved
        }
    }

    public static var defaultURL: URL {
        URL.applicationSupportDirectory
            .appending(path: "RewindMachine", directoryHint: .isDirectory)
            .appending(path: "clips.json")
    }

    @discardableResult
    public func add(source: SourceRef, inPoint: CMTime, outPoint: CMTime) -> Clip {
        let clip = Clip(name: "Clip \(clips.count + 1)", source: source, inPoint: inPoint, outPoint: outPoint)
        clips.insert(clip, at: 0)
        save()
        return clip
    }

    public func update(_ clip: Clip) {
        guard let i = clips.firstIndex(where: { $0.id == clip.id }) else { return }
        clips[i] = clip
        save()
    }

    public func remove(_ ids: Set<Clip.ID>) {
        clips.removeAll { ids.contains($0.id) }
        save()
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(clips).write(to: fileURL, options: .atomic)
        } catch {
            print("ClipStore save failed: \(error)")
        }
    }
}
