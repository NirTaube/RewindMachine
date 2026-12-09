import CoreMedia
import Foundation
import Testing
@testable import RewindCore

@Suite struct TimeRefTests {
    private let ctx = TimeContext(playhead: CMTime(value: 60, timescale: 1),
                                  inPoint: CMTime(value: 10, timescale: 1),
                                  outPoint: CMTime(value: 20, timescale: 1),
                                  duration: CMTime(value: 120, timescale: 1), fps: 30)

    private func seconds(_ text: String) throws -> Double {
        try TimeResolver.resolve(text, in: ctx).seconds
    }

    @Test func readsTimecodesSecondsAndFrames() throws {
        #expect(try seconds("01:02") == 62)
        #expect(try seconds("83.5") == 83.5)
        #expect(try seconds("5s") == 5)
        #expect(try seconds("f90") == 3)
        #expect(try seconds("00:00:01:15") == 1.5)
    }

    @Test func readsNamedPointsAndOffsets() throws {
        #expect(try seconds("playhead") == 60)
        #expect(try seconds("in") == 10)
        #expect(try seconds("out") == 20)
        #expect(try seconds("end") == 120)
        #expect(try seconds("in+15f") == 10.5)
        #expect(try seconds("out-2s") == 18)
        #expect(try seconds("-10s") == 50)
    }

    @Test func clampsToTheVideo() throws {
        #expect(try seconds("end+30") == 120)
        #expect(try seconds("start-5") == 0)
        #expect(try seconds("9:00") == 120)
    }

    @Test func typedTimesLandOnFrames() throws {
        // 0.51 s at 30 fps is between frames 15 and 16; it lands on 15.
        let t = try TimeResolver.resolve("0.51", in: ctx)
        let frame = Timecode.frame(fps: 30)
        #expect(t.timescale == frame.timescale)
        #expect(t.value % frame.value == 0)
        #expect(t.value / frame.value == 15)
    }

    @Test func rejectsNonsense() {
        #expect(TimeRef("banana") == nil)
        #expect(TimeRef("") == nil)
        #expect(TimeRef("in+") == nil)
        #expect(throws: TimeResolveError.self) { try TimeResolver.resolve("1:75", in: ctx) }
    }

    @Test func missingMarksSayWhich() {
        let bare = TimeContext(playhead: .zero, duration: .zero, fps: 30)
        #expect(throws: TimeResolveError.noMark("In")) { try TimeResolver.resolve(TimeRef.inPoint, in: bare) }
    }
}

@Suite struct JSONValueTests {
    @Test func roundTrips() throws {
        let value: JSONValue = ["a": 1, "b": [true, "x", nil], "c": .double(1.5)]
        #expect(try JSONValue.parse(value.jsonText) == value)
    }

    @Test func numbersReadAsTimes() {
        #expect(JSONValue.double(83.5).stringValue == "83.5")
        #expect(JSONValue.int(12).stringValue == "12")
    }
}

@Suite @MainActor struct ActionRegistryTests {
    private func registry() -> (ActionRegistry, PlayerController, ClipStore) {
        let player = PlayerController()
        let store = ClipStore(fileURL: URL.temporaryDirectory.appending(path: "clips-\(UUID()).json"))
        let r = ActionRegistry()
        CoreActions.register(into: r, player: player, store: store)
        return (r, player, store)
    }

    @Test func everySpecHasASchema() {
        let (r, _, _) = registry()
        #expect(r.specs.count > 15)
        for spec in r.specs {
            #expect(spec.inputSchema["type"] == "object")
            #expect(!spec.summary.isEmpty)
        }
    }

    @Test func unknownActionsAndArgumentsAreErrors() async {
        let (r, _, _) = registry()
        await #expect(throws: ActionError.unknownAction("nope")) { try await r.perform("nope", caller: .cli) }
        await #expect(throws: ActionError.invalidArgument("bogus", "playback.pause has no such argument")) {
            try await r.perform("playback.pause", ["bogus": 1], caller: .cli)
        }
        await #expect(throws: ActionError.missingArgument("to")) { try await r.perform("playback.seek", caller: .cli) }
    }

    @Test func readOnlyCallersCantChangeAnything() async throws {
        let (r, _, _) = registry()
        _ = try await r.perform("clip.list", caller: .mcp("Agent"), allowing: [.read])
        await #expect(throws: ActionError.self) {
            try await r.perform("mark.clear", caller: .mcp("Agent"), allowing: [.read])
        }
        #expect(r.history.last?.outcome == .declined)
    }

    @Test func outwardActionsNeedAYesFromThePerson() async throws {
        let (r, _, _) = registry()
        var ran = 0
        r.register(.init("test.share", title: "Share", summary: "Test.", risk: .outward)) { _ in ran += 1; return .null }

        // Nobody to ask: declined.
        await #expect(throws: ActionError.declined("Share")) { try await r.perform("test.share", caller: .assistant) }
        // The person asking for it themselves needs no extra prompt.
        try await r.perform("test.share", caller: .ui)
        #expect(ran == 1)

        let confirmer = FixedConfirmer(answer: false)
        r.confirmer = confirmer
        await #expect(throws: ActionError.declined("Share")) { try await r.perform("test.share", caller: .mcp("Agent")) }
        confirmer.answer = true
        try await r.perform("test.share", caller: .mcp("Agent"))
        #expect(ran == 2)
        #expect(confirmer.asked == 2)
    }

    @Test func clipActionsNeedAVideo() async {
        let (r, _, _) = registry()
        await #expect(throws: ActionError.unavailable("No video is open.")) { try await r.perform("clip.make", caller: .assistant) }
    }

    @Test func renameAndDeleteThroughActions() async throws {
        let (r, _, store) = registry()
        let clip = store.add(source: SourceRef(url: URL(filePath: "/tmp/x.mov")),
                             inPoint: .zero, outPoint: CMTime(value: 2, timescale: 1))
        try await r.perform("clip.rename", ["id": .string(clip.id.uuidString), "name": "Goal"], caller: .assistant)
        #expect(store.clips.first?.name == "Goal")
        let result = try await r.perform("clip.delete", ["ids": [.string(clip.id.uuidString)]], caller: .assistant)
        #expect(result["deleted"] == 1)
        #expect(store.clips.isEmpty)
        #expect(r.history.map(\.actionID) == ["clip.rename", "clip.delete"])
    }

    @Test func renameCanBeUndone() {
        let store = ClipStore(fileURL: URL.temporaryDirectory.appending(path: "clips-\(UUID()).json"))
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        undo.beginUndoGrouping()
        let clip = store.add(source: SourceRef(url: URL(filePath: "/tmp/x.mov")), inPoint: .zero, outPoint: CMTime(value: 1, timescale: 1))
        undo.endUndoGrouping()
        undo.beginUndoGrouping()
        store.rename(clip.id, to: "Goal")
        undo.endUndoGrouping()
        undo.undo()
        #expect(store.clips.first?.name == clip.name)
        undo.undo()
        #expect(store.clips.isEmpty)
    }
}

@MainActor
private final class FixedConfirmer: ActionConfirming {
    var answer: Bool
    var asked = 0
    init(answer: Bool) { self.answer = answer }
    func confirm(_ spec: ActionSpec, arguments: ActionArguments, caller: Caller) async -> Bool {
        asked += 1
        return answer
    }
}

@Suite @MainActor struct AIKeysTests {
    private let fakeKey = "sk-ant-test-0000000000000000000000000000" // not a real key

    private func keys(env: [String: String] = [:]) -> AIKeys {
        let defaults = UserDefaults(suiteName: "test-\(UUID())")!
        return AIKeys(store: MemorySecretStore(), defaults: defaults, environment: env)
    }

    @Test func savesCleanedKeysAndShowsThemRedacted() throws {
        let k = keys()
        try k.save("  \"\(fakeKey)\"\n", for: .anthropic)
        #expect(k.saved[.anthropic] == "sk-ant-…0000")
        #expect(k.source(of: .anthropic) == "Keychain")
    }

    @Test func rejectsThingsThatAreNotKeys() {
        let k = keys()
        #expect(throws: SecretStoreError.badFormat(.anthropic)) { try k.save("hello", for: .anthropic) }
        #expect(throws: SecretStoreError.badFormat(.anthropic)) { try k.save("sk-ant-has spaces in it 0000000", for: .anthropic) }
    }

    @Test func keyOnlyGoesToTheProvidersHostWithCloudOn() throws {
        let k = keys()
        try k.save(fakeKey, for: .anthropic)
        let api = URL(string: "https://api.anthropic.com/v1/messages")!
        #expect(k.key(for: .anthropic, sendingTo: api) == nil) // cloud AI is off by default
        k.setCloudAllowed(true)
        #expect(k.key(for: .anthropic, sendingTo: api) == fakeKey)
        #expect(k.key(for: .anthropic, sendingTo: URL(string: "http://api.anthropic.com/v1/messages")!) == nil)
        #expect(k.key(for: .anthropic, sendingTo: URL(string: "https://api.anthropic.com.evil.example/v1")!) == nil)
        #expect(k.key(for: .anthropic, sendingTo: URL(string: "https://user:pw@api.anthropic.com/v1")!) == nil)
        #expect(k.key(for: .anthropic, sendingTo: URL(string: "https://api.anthropic.com:8443/v1")!) == nil)
    }

    @Test func fallsBackToTheEnvironment() {
        let k = keys(env: ["ANTHROPIC_API_KEY": fakeKey])
        k.setCloudAllowed(true)
        #expect(k.source(of: .anthropic) == "ANTHROPIC_API_KEY")
        #expect(k.key(for: .anthropic, sendingTo: URL(string: "https://api.anthropic.com/v1/models")!) == fakeKey)
    }

    @Test func scrubsKeysOutOfText() {
        let text = "failed with header x-api-key: \(fakeKey)"
        #expect(!SecretHygiene.scrub(text, removing: [fakeKey]).contains(fakeKey))
    }
}
