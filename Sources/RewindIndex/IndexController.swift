import CoreMedia
import Foundation
import Observation
import RewindCore

/// Builds and holds the index of the open video. Analysis runs in the background at low
/// priority and saves as each part finishes, so quitting halfway keeps what was done.
@MainActor
@Observable
public final class IndexController {
    public enum Phase: Equatable, Sendable {
        case idle
        /// What is running ("Finding cuts", "Listening") and how far along, 0...1.
        case running(String, Double)
        case failed(String)
    }

    public private(set) var index: MediaIndex?
    public private(set) var phase: Phase = .idle
    /// Why a part came back empty (no sound, no model for the language…).
    public private(set) var note: String?

    @ObservationIgnored private var url: URL?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let store: IndexStore
    @ObservationIgnored private var generation = 0

    public init(store: IndexStore = IndexStore()) { self.store = store }

    public var isRunning: Bool { if case .running = phase { true } else { false } }

    /// Call when the open file changes: loads its saved index, if any.
    public func open(_ url: URL?) {
        guard url != self.url else { return }
        cancel()
        self.url = url
        note = nil
        index = url.flatMap { store.load(IndexStore.key(for: $0)) }
    }

    public func cancel() {
        task?.cancel()
        task = nil
        generation += 1
        if isRunning { phase = .idle }
    }

    /// Analyzes the parts of the open video that aren't done yet (or `force`s them again).
    /// Returns when finished; callers that don't want to wait run it in a Task.
    public func build(_ parts: IndexParts = .all, duration: CMTime, force: Bool = false) async throws {
        guard let url else { throw ActionError.unavailable("No video is open.") }
        let existing = index ?? MediaIndex(sourcePath: url.path, key: IndexStore.key(for: url), duration: duration)
        let todo = force ? parts : parts.subtracting(existing.parts)
        guard !todo.isEmpty else { return }

        task?.cancel()
        generation += 1
        let gen = generation
        let store = store
        // Low priority: analysis must never cost playback or scrubbing a frame.
        let job = Task<Void, Never>(priority: .utility) {
            var current = existing
            current.duration = IndexTime(duration)
            do {
                if todo.contains(.shots) {
                    self.report(gen, "Finding cuts", 0)
                    let cuts = await SceneDetector().cuts(url: url) { p in
                        Task { @MainActor in self.report(gen, "Finding cuts", p) }
                    }
                    try Task.checkCancellation()
                    current.shots = cuts.map(IndexTime.init)
                    current.updatedAt = .now
                    try? store.save(current)
                    self.publish(gen, current)
                }
                if !todo.intersection([.speech, .sounds]).isEmpty {
                    self.report(gen, "Listening", 0)
                    let out = try await AudioPass.run(url: url, duration: duration,
                                                      speech: todo.contains(.speech), sounds: todo.contains(.sounds)) { p in
                        Task { @MainActor in self.report(gen, "Listening", p) }
                    }
                    if todo.contains(.speech), let words = out.words {
                        current.words = words
                        current.language = out.language
                    }
                    if todo.contains(.sounds) { current.sounds = out.sounds }
                    current.loudness = out.loudness
                    current.loudnessPerSecond = out.loudnessPerSecond
                    current.updatedAt = .now
                    try? store.save(current)
                    self.publish(gen, current, note: out.speechNote)
                }
                self.finish(gen, nil)
            } catch is CancellationError {
                self.finish(gen, nil)
            } catch {
                self.finish(gen, error.localizedDescription)
            }
        }
        task = job
        await job.value
        if case .failed(let why) = phase, generation == gen { throw ActionError.unavailable(why) }
    }

    private func report(_ gen: Int, _ what: String, _ fraction: Double) {
        guard gen == generation else { return }
        phase = .running(what, fraction)
    }

    private func publish(_ gen: Int, _ index: MediaIndex, note: String? = nil) {
        guard gen == generation else { return }
        self.index = index
        if let note { self.note = note }
    }

    private func finish(_ gen: Int, _ error: String?) {
        guard gen == generation else { return }
        phase = error.map(Phase.failed) ?? .idle
        task = nil
    }

    /// Forgets the open video's index, on disk too.
    public func reset() {
        cancel()
        if let index { store.delete(index.key) }
        index = nil
        note = nil
    }
}
