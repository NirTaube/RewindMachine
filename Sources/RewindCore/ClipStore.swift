import CoreMedia
import Foundation
import Observation

/// The clip sidebar's data. A small JSON file in Application Support. No database.
@MainActor
@Observable
public final class ClipStore {
    public private(set) var clips: [Clip] = []
    private let fileURL: URL
    /// Set by the app so deleting clips can be undone with ⌘Z. Nil in tests and headless use.
    @ObservationIgnored public weak var undoManager: UndoManager?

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
        let clip = Clip(name: Self.nextName(after: clips.map(\.name)), source: source, inPoint: inPoint, outPoint: outPoint)
        clips.insert(clip, at: 0)
        save()
        registerUndo("Make Clip") { $0.remove([clip.id]) }
        return clip
    }

    /// Renames a clip; ⌘Z puts the old name back.
    public func rename(_ id: Clip.ID, to name: String) {
        guard var clip = clips.first(where: { $0.id == id }), clip.name != name else { return }
        clip.name = name
        replace(clip, actionName: "Rename Clip")
    }

    /// Replaces a clip's titles, captions and pictures (undoable). Its export no longer
    /// matches, so the clip goes back to "not exported".
    public func setLayers(_ id: Clip.ID, _ layers: [Layer], actionName: String = "Change Layers") {
        guard var clip = clips.first(where: { $0.id == id }), clip.layers != layers else { return }
        clip.layers = layers
        clip.exportedURL = nil
        replace(clip, actionName: actionName)
    }

    /// Crops a clip to another shape, or back to the source's (nil). Undoable.
    public func setReframe(_ id: Clip.ID, _ reframe: Reframe?) {
        guard var clip = clips.first(where: { $0.id == id }), clip.reframe != reframe else { return }
        clip.reframe = reframe
        clip.exportedURL = nil
        replace(clip, actionName: reframe == nil ? "Remove Reframe" : "Reframe")
    }

    /// Styles clips with `theme` (nil goes back to Rewind), as one undo step.
    public func setTheme(_ ids: [Clip.ID], _ theme: ClipTheme?) {
        for id in ids {
            guard var clip = clips.first(where: { $0.id == id }), clip.theme != theme else { continue }
            clip.theme = theme
            if !clip.layers.isEmpty { clip.exportedURL = nil }
            replace(clip, actionName: "Apply Theme")
        }
    }

    /// Saves `clip` over the stored one and registers the old one as its undo.
    private func replace(_ clip: Clip, actionName: String) {
        guard let old = clips.first(where: { $0.id == clip.id }), old != clip else { return }
        update(clip)
        registerUndo(actionName) { $0.replace(old, actionName: actionName) }
    }

    /// Registers an undo step when an undo group can take one (the app's event-based
    /// grouping, or a group a test or a batch opened).
    private func registerUndo(_ name: String, _ undo: @escaping @MainActor (ClipStore) -> Void) {
        guard let undoManager, undoManager.groupsByEvent || undoManager.groupingLevel > 0 else { return }
        undoManager.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated { undo(store) }
        }
        undoManager.setActionName(name)
    }

    public func update(_ clip: Clip) {
        guard let i = clips.firstIndex(where: { $0.id == clip.id }) else { return }
        clips[i] = clip
        save()
    }

    /// Typed in/out for a clip in the sidebar. Clamped with the same rules as the marks
    /// (`duration` is the source's length when known, `.zero` when not). A changed clip
    /// loses its export, which no longer matches. Returns the clip as saved.
    @discardableResult
    public func retime(_ id: Clip.ID, inPoint: CMTime? = nil, outPoint: CMTime? = nil,
                       duration: CMTime = .zero, frame: CMTime) -> Clip? {
        guard var clip = clips.first(where: { $0.id == id }) else { return nil }
        if let inPoint {
            clip.inPoint = PlayerController.clampIn(inPoint, out: clip.outPoint, duration: duration, frame: frame)
        }
        if let outPoint {
            clip.outPoint = PlayerController.clampOut(outPoint, in: clip.inPoint, duration: duration, frame: frame)
        }
        guard let old = clips.first(where: { $0.id == id }),
              old.inPoint != clip.inPoint || old.outPoint != clip.outPoint else { return clip }
        clip.exportedURL = nil
        replace(clip, actionName: "Change Clip Times")
        return clip
    }

    public func remove(_ ids: Set<Clip.ID>) {
        let removed = clips.enumerated().filter { ids.contains($0.element.id) }.map { ($0.offset, $0.element) }
        guard !removed.isEmpty else { return }
        clips.removeAll { ids.contains($0.id) }
        save()
        undoManager?.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated { store.restore(removed) }
        }
        undoManager?.setActionName(removed.count == 1 ? "Delete Clip" : "Delete Clips")
    }

    /// Puts deleted clips back where they were. `removed` is in ascending index order.
    private func restore(_ removed: [(Int, Clip)]) {
        for (index, clip) in removed { clips.insert(clip, at: min(index, clips.count)) }
        save()
        let ids = Set(removed.map { $0.1.id })
        undoManager?.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated { store.remove(ids) }
        }
    }

    /// "Clip N" with N one past the highest number in use, so names stay unique after deletes.
    nonisolated static func nextName(after names: [String]) -> String {
        let highest = names.compactMap { name -> Int? in
            guard name.hasPrefix("Clip ") else { return nil }
            return Int(name.dropFirst(5))
        }.max() ?? 0
        return "Clip \(highest + 1)"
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
