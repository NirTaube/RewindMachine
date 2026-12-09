import AppIntents
import Foundation
import RewindCore
import RewindIntelligence
import UniformTypeIdentifiers

// Shortcuts, Siri and Spotlight. Each intent is a thin wrapper over a registry action,
// run as `.intent`, so exports and anything that can't be undone still ask in the app.
// Shortcuts only lists these once the installed app bundle carries their metadata
// (scripts/install.sh); `swift run` builds compile them but the system doesn't see them.

/// What intents reach: set once at launch.
@MainActor
enum IntentBridge {
    static var actions: ActionRegistry?
    static var store: ClipStore?
    static var assistant: Assistant?
    static var ui: AppUI?

    static func run(_ id: String, _ arguments: [String: JSONValue] = [:]) async throws -> JSONValue {
        guard let actions else { throw IntentProblem("Rewind Machine is still starting. Try again in a moment.") }
        do {
            return try await actions.perform(id, arguments, caller: .intent)
        } catch {
            throw IntentProblem(error.localizedDescription)
        }
    }
}

struct IntentProblem: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

// MARK: Clips as entities

struct ClipEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Clip")
    static let defaultQuery = ClipQuery()

    let id: UUID
    let name: String
    let length: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(length)")
    }

    init(_ clip: Clip) {
        id = clip.id
        name = clip.name
        length = Timecode.duration(clip.duration)
    }
}

struct ClipQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [ClipEntity] {
        let clips = IntentBridge.store?.clips ?? []
        return identifiers.compactMap { id in clips.first { $0.id == id }.map(ClipEntity.init) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [ClipEntity] {
        (IntentBridge.store?.clips ?? []).filter { $0.name.localizedCaseInsensitiveContains(string) }.map(ClipEntity.init)
    }

    @MainActor
    func suggestedEntities() async throws -> [ClipEntity] {
        (IntentBridge.store?.clips ?? []).prefix(30).map(ClipEntity.init)
    }
}

enum CaptionStyleChoice: String, AppEnum {
    case classic, bold, karaoke
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Caption Style")
    static let caseDisplayRepresentations: [CaptionStyleChoice: DisplayRepresentation] = [
        .classic: "Classic subtitles",
        .bold: "Bold social",
        .karaoke: "Karaoke (word by word)",
    ]
}

// MARK: Intents

struct AskRewindIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Rewind"
    static let description = IntentDescription("Tell Rewind Machine what to do in plain words, like “clip the last 30 seconds” or “top 3 highlights”.")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Request") var request: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let assistant = IntentBridge.assistant else { throw IntentProblem("Rewind Machine is still starting.") }
        IntentBridge.ui?.showAsk = true
        assistant.ask(request)
        return .result(dialog: "Asked Rewind Machine.")
    }
}

struct OpenVideoIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Video"
    static let description = IntentDescription("Open a video file in Rewind Machine.")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Video", supportedContentTypes: [.movie, .video]) var file: IntentFile

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let url = file.fileURL else { throw IntentProblem("That file isn't on this Mac.") }
        _ = try await IntentBridge.run("source.open", ["path": .string(url.path)])
        return .result()
    }
}

struct MakeClipIntent: AppIntent {
    static let title: LocalizedStringResource = "Make Clip"
    static let description = IntentDescription("Clip the open video: a range like 1:02 to 1:17, or the marks, or the last 10 seconds.")

    @Parameter(title: "Start", description: "Like 1:02 or playhead-30s. Leave empty for the In mark.") var start: String?
    @Parameter(title: "End", description: "Like 1:17 or playhead. Leave empty for the Out mark.") var end: String?
    @Parameter(title: "Name") var name: String?

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<ClipEntity> & ProvidesDialog {
        var args: [String: JSONValue] = [:]
        if let start { args["in"] = .string(start) }
        if let end { args["out"] = .string(end) }
        if let name { args["name"] = .string(name) }
        let made = try await IntentBridge.run("clip.make", args)
        guard let id = made["id"]?.stringValue.flatMap(UUID.init), let clip = IntentBridge.store?.clips.first(where: { $0.id == id })
        else { throw IntentProblem("The clip wasn't made.") }
        return .result(value: ClipEntity(clip), dialog: "Made \(clip.name).")
    }
}

struct FindHighlightsIntent: AppIntent {
    static let title: LocalizedStringResource = "Find Highlights"
    static let description = IntentDescription("Make clips of the best moments of the open video: laughs, cheers, loud reactions.")

    @Parameter(title: "How Many", default: 5, inclusiveRange: (1, 20)) var count: Int

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[ClipEntity]> & ProvidesDialog {
        let made = try await IntentBridge.run("highlights.make", ["count": .int(Int64(count))])
        let ids = Set((made.arrayValue ?? []).compactMap { $0["id"]?.stringValue.flatMap(UUID.init) })
        let clips = (IntentBridge.store?.clips ?? []).filter { ids.contains($0.id) }.map(ClipEntity.init)
        return .result(value: clips, dialog: "Made \(clips.count) highlight clips.")
    }
}

struct AddCaptionsIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Captions"
    static let description = IntentDescription("Caption a clip from what is said in it.")

    @Parameter(title: "Clip") var clip: ClipEntity?
    @Parameter(title: "Style", default: .classic) var style: CaptionStyleChoice

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        var args: [String: JSONValue] = ["style": .string(style.rawValue)]
        if let clip { args["clip"] = .string(clip.id.uuidString) }
        _ = try await IntentBridge.run("captions.add", args)
        return .result(dialog: "Added captions.")
    }
}

struct ExportClipsIntent: AppIntent {
    static let title: LocalizedStringResource = "Export Clips"
    static let description = IntentDescription("Export clips to Movies ▸ Rewind Machine.")

    @Parameter(title: "Clips") var clips: [ClipEntity]?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        var args: [String: JSONValue] = [:]
        if let clips, !clips.isEmpty { args["ids"] = .array(clips.map { .string($0.id.uuidString) }) }
        _ = try await IntentBridge.run("export.clips", args)
        return .result(dialog: "Exporting.")
    }
}

struct RewindShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AskRewindIntent(), phrases: ["Ask \(.applicationName)", "Tell \(.applicationName)"],
                    shortTitle: "Ask Rewind", systemImageName: "sparkles")
        AppShortcut(intent: FindHighlightsIntent(), phrases: ["Find highlights in \(.applicationName)",
                                                              "Make highlights with \(.applicationName)"],
                    shortTitle: "Find Highlights", systemImageName: "star")
        AppShortcut(intent: MakeClipIntent(), phrases: ["Clip that in \(.applicationName)", "Make a clip in \(.applicationName)"],
                    shortTitle: "Make Clip", systemImageName: "scissors")
        AppShortcut(intent: AddCaptionsIntent(), phrases: ["Add captions in \(.applicationName)"],
                    shortTitle: "Add Captions", systemImageName: "captions.bubble")
    }
}
