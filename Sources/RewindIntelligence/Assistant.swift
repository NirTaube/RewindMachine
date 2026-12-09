import CoreMedia
import Foundation
import Observation
import RewindCore
import RewindIndex

/// The Ask bar's brain. Exact commands run at once (no model). Anything else becomes a
/// Proposal from a planner (Apple's on-device model, or Claude when the person turned
/// cloud AI on and added a key) that the person accepts or dismisses.
@MainActor
@Observable
public final class Assistant {
    public enum Phase: Equatable {
        case idle
        case thinking(String)
        /// A plan waiting for Accept or Dismiss.
        case proposing(UUID)
        /// What happened, or the answer to a question.
        case done(String)
        case failed(String)
    }

    public private(set) var phase: Phase = .idle
    public private(set) var proposal: Proposal?
    /// The last plan or command that ran to the end, for "save as recipe".
    public private(set) var lastDone: Proposal?
    /// Prefer Claude over the on-device model when cloud AI is on and a key is set.
    public private(set) var preferCloud: Bool

    @ObservationIgnored private let actions: ActionRegistry
    @ObservationIgnored private let player: PlayerController
    @ObservationIgnored private let store: ClipStore
    @ObservationIgnored private let index: IndexController
    @ObservationIgnored private let keys: AIKeys
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var task: Task<Void, Never>?
    static let preferCloudKey = "ai.preferCloudForAsk"

    /// The actions a planner may choose from. Read-only ones are run by the planner's
    /// context instead (search results are already in the prompt).
    public static let plannerActions = [
        "playback.seek", "playback.play", "playback.pause", "playback.loop", "playback.speed",
        "mark.set", "mark.in", "mark.out", "mark.clear", "mark.playRange",
        "clip.make", "clip.rename", "clip.trim", "clip.delete", "clip.preview",
        "export.clips", "index.build", "index.clipMatches", "highlights.make",
        "captions.add", "layers.addText", "layers.remove", "theme.apply", "theme.create", "cover.make", "reframe.set", "reframe.clear", "export.reel", "recipe.run",
    ]

    public init(actions: ActionRegistry, player: PlayerController, store: ClipStore, index: IndexController,
                keys: AIKeys, defaults: UserDefaults = .standard) {
        self.actions = actions
        self.player = player
        self.store = store
        self.index = index
        self.keys = keys
        self.defaults = defaults
        preferCloud = defaults.bool(forKey: Self.preferCloudKey)
    }

    public func setPreferCloud(_ on: Bool) {
        preferCloud = on
        defaults.set(on, forKey: Self.preferCloudKey)
    }

    /// Which planner will answer, or why none can.
    public var plannerStatus: String {
        switch choosePlanner() {
        case .success(let p): p.name
        case .failure(let e): e.localizedDescription
        }
    }

    // MARK: Asking

    public func ask(_ text: String) {
        let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { return }
        task?.cancel()
        proposal = nil

        let context = CommandParser.Context(currentClip: player.previewedClipID, allClips: store.clips.map(\.id))
        if let calls = CommandParser.parse(request, context: context) {
            // An exact command is the person's own instruction: run it now.
            let p = Proposal(request: request, calls: calls, reply: "", planner: "Instant")
            phase = .thinking("Doing it")
            task = Task {
                do {
                    let results = try await actions.perform(p, caller: .assistant)
                    if !p.calls.contains(where: { $0.action.hasPrefix("recipe.") }) { lastDone = p }
                    phase = .done(outcome(of: p, results))
                } catch {
                    phase = .failed(error.localizedDescription)
                }
            }
            return
        }

        let planner: any Planner
        switch choosePlanner() {
        case .success(let p): planner = p
        case .failure(let e): phase = .failed(e.localizedDescription); return
        }
        phase = .thinking(planner.name)
        let planContext = makeContext(request)
        task = Task {
            do {
                let draft = try await planner.plan(planContext)
                try Task.checkCancellation()
                let p = validate(draft, request: request, planner: planner.name)
                if p.calls.isEmpty {
                    phase = .done(p.reply.isEmpty ? "Nothing to do." : p.reply)
                } else {
                    proposal = p
                    phase = .proposing(p.id)
                }
            } catch is CancellationError {
                phase = .idle
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    /// Runs the waiting proposal.
    public func accept() {
        guard let p = proposal else { return }
        proposal = nil
        phase = .thinking("Doing it")
        task = Task {
            do {
                let results = try await actions.perform(p, caller: .assistant)
                if !p.calls.contains(where: { $0.action.hasPrefix("recipe.") }) { lastDone = p }
                phase = .done(p.reply.isEmpty ? outcome(of: p, results) : p.reply)
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    public func dismiss() {
        task?.cancel()
        task = nil
        proposal = nil
        phase = .idle
    }

    // MARK: Planning

    private func choosePlanner() -> Result<any Planner, PlannerError> {
        let claudeKey = keys.key(for: .anthropic, sendingTo: ClaudePlanner.endpoint)
        let onDeviceProblem = OnDevicePlanner.unavailableReason
        if preferCloud, let claudeKey { return .success(director(claudeKey)) }
        if onDeviceProblem == nil { return .success(OnDevicePlanner()) }
        if let claudeKey { return .success(director(claudeKey)) }
        return .failure(.unavailable((onDeviceProblem ?? "No model is available.")
            + " Or turn on cloud models and add a Claude key in Settings."))
    }

    /// What Director mode may look at before it plans. All read only; highlights.find
    /// may analyze the video on this Mac first.
    public static let lookActions = [
        "state.get", "clip.list", "source.list", "index.status", "index.transcript", "index.search",
        "index.sounds", "index.shots", "highlights.find", "theme.list", "layers.list",
    ]

    private func director(_ key: String) -> ClaudeDirector {
        let specs = Self.lookActions.compactMap { actions.spec($0) }
        let actions = actions
        return ClaudeDirector(key: key, lookTools: specs) { id, args in
            try await actions.perform(id, args, caller: .assistant, allowing: [.read, .costly])
        }
    }

    func makeContext(_ request: String) -> PlanContext {
        PlanContext(request: request, situation: situation(), moments: moments(for: request),
                    catalog: actions.catalog(Self.plannerActions),
                    actionIDs: Self.plannerActions.filter { actions.spec($0) != nil })
    }

    /// The open video, playhead, marks, clips and analysis, in a few lines.
    private func situation() -> String {
        guard let source = player.source else { return "No video is open." }
        let fps = player.fps
        func tc(_ t: CMTime?) -> String { t.map { Timecode.editable($0, fps: fps) } ?? "none" }
        var lines = [
            "Video: \(source.url.lastPathComponent), length \(tc(player.duration)), \(Int(fps.rounded())) fps.",
            "Playhead \(tc(player.currentTime)). In \(tc(player.inPoint)). Out \(tc(player.outPoint)).",
        ]
        if let id = player.previewedClipID { lines.append("Open clip: \(id.uuidString)") }
        let clips = store.clips.filter { $0.source.url == source.url }.prefix(12)
        if !clips.isEmpty {
            lines.append("Clips of this video (newest first):")
            for c in clips {
                lines.append("- \(c.id.uuidString) \"\(c.name)\" \(tc(c.inPoint)) to \(tc(c.outPoint))")
            }
        }
        if let i = index.index, !i.parts.isEmpty {
            lines.append("Analyzed: \(i.parts.description).")
        } else {
            lines.append("Not analyzed yet (no transcript or sounds).")
        }
        return lines.joined(separator: "\n")
    }

    /// The best index matches for the request, numbered, with clip edges.
    private func moments(for request: String) -> String {
        guard let i = index.index else { return "" }
        let fps = player.fps
        return IndexSearch.search(request, in: i, limit: 8).enumerated().map { n, m in
            let r = IndexSearch.clipRange(for: m, in: i)
            let quote = m.text.count > 160 ? String(m.text.prefix(160)) + "…" : m.text
            return "m\(n + 1) \(m.kind.rawValue) at \(Timecode.editable(m.start, fps: fps)): \"\(quote)\" (clip in \(Timecode.editable(r.start, fps: fps)), clip out \(Timecode.editable(r.end, fps: fps)))"
        }.joined(separator: "\n")
    }

    /// Drops steps that aren't allowed or don't fit an action, and keeps the rest.
    func validate(_ draft: PlanDraft, request: String, planner: String) -> Proposal {
        var calls: [ActionCall] = []
        var dropped: [String] = []
        for step in draft.steps.prefix(20) {
            guard Self.plannerActions.contains(step.action) else {
                dropped.append("\(step.action) isn't available to the assistant")
                continue
            }
            let call = actions.coerce(step.action, step.arguments.map { ($0.name, $0.value) })
            if let problem = actions.problem(with: call) { dropped.append(problem); continue }
            calls.append(call)
        }
        return Proposal(request: request, calls: calls, reply: draft.reply, planner: planner, dropped: dropped)
    }

    /// "Made 4 clips: ★ Goal, ★ Cheering…" when steps made clips, else the step titles.
    private func outcome(of p: Proposal, _ results: [JSONValue]) -> String {
        let made = results.flatMap { $0.arrayValue ?? [] }.compactMap { $0["name"]?.stringValue }
        if !made.isEmpty, p.calls.contains(where: { $0.action == "highlights.make" || $0.action == "index.clipMatches" }) {
            let names = made.prefix(4).joined(separator: ", ") + (made.count > 4 ? "…" : "")
            return "Made \(made.count) clip\(made.count == 1 ? "" : "s"): \(names)"
        }
        return summary(of: p)
    }

    /// "Make Clip · Rename Clip" for a finished instant command.
    private func summary(of p: Proposal) -> String {
        p.calls.map { actions.spec($0.action)?.title ?? $0.action }.joined(separator: " · ")
    }

    /// A step as a person reads it: "Make Clip  in 00:01:02:00 · out 00:01:05:10 · name Goal".
    public func describe(_ call: ActionCall) -> String {
        let title = actions.spec(call.action)?.title ?? call.action
        let args = call.arguments.sorted { $0.key < $1.key }.map { key, value -> String in
            let text = value.stringValue ?? value.arrayValue.map { "\($0.count) items" } ?? value.jsonText
            let shortID = UUID(uuidString: text).flatMap { id in store.clips.first { $0.id == id }?.name }
            return "\(key) \(shortID ?? text)"
        }
        return args.isEmpty ? title : "\(title)  " + args.joined(separator: " · ")
    }
}
