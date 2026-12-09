import Foundation
import RewindCore
@testable import RewindIntelligence
import Testing

@Suite struct CommandParserTests {
    let clip = UUID()

    @Test func plainCommands() {
        #expect(CommandParser.parse("play") == [ActionCall("playback.play")])
        #expect(CommandParser.parse("Pause.") == [ActionCall("playback.pause")])
        #expect(CommandParser.parse("please clip it") == [ActionCall("clip.make")])
        #expect(CommandParser.parse("mark in") == [ActionCall("mark.in")])
        #expect(CommandParser.parse("loop") == [ActionCall("playback.loop", ["on": true])])
        #expect(CommandParser.parse("detect scenes") == [ActionCall("index.build", ["parts": "shots"])])
    }

    @Test func timesAndRanges() {
        #expect(CommandParser.parse("go to 1:02:03") == [ActionCall("playback.seek", ["to": "1:02:03"])])
        #expect(CommandParser.parse("rewind 10 seconds") == [ActionCall("playback.rewind", ["seconds": .double(10)])])
        #expect(CommandParser.parse("clip the last 30 seconds")
            == [ActionCall("clip.make", ["in": "playhead-30", "out": "playhead"])])
        #expect(CommandParser.parse("last 2 minutes")
            == [ActionCall("clip.make", ["in": "playhead-2:00", "out": "playhead"])])
        #expect(CommandParser.parse("clip 1:02 to 1:17") == [ActionCall("clip.make", ["in": "1:02", "out": "1:17"])])
        #expect(CommandParser.parse("in 5 out 9") == [ActionCall("clip.make", ["in": "5", "out": "9"])])
        #expect(CommandParser.parse("mark out at 2:10") == [ActionCall("mark.out", ["at": "2:10"])])
        #expect(CommandParser.parse("speed 2x") == [ActionCall("playback.speed", ["rate": .double(2)])])
    }

    @Test func clipCommandsNeedAClip() {
        #expect(CommandParser.parse("export this") == nil)
        #expect(CommandParser.parse("rename to Goal") == nil)
        let ctx = CommandParser.Context(currentClip: clip, allClips: [clip])
        #expect(CommandParser.parse("export this", context: ctx)
            == [ActionCall("export.clips", ["ids": [.string(clip.uuidString)]])])
        #expect(CommandParser.parse("Rename it to Big Goal!", context: ctx)
            == [ActionCall("clip.rename", ["id": .string(clip.uuidString), "name": "Big Goal"])])
        #expect(CommandParser.parse("delete it", context: ctx)
            == [ActionCall("clip.delete", ["ids": [.string(clip.uuidString)]])])
    }

    @Test func highlights() {
        #expect(CommandParser.parse("find highlights") == [ActionCall("highlights.make")])
        #expect(CommandParser.parse("the best moments") == [ActionCall("highlights.make")])
        #expect(CommandParser.parse("top 3 highlights") == [ActionCall("highlights.make", ["count": 3])])
        #expect(CommandParser.parse("give me 60 seconds of highlights")
            == [ActionCall("highlights.make", ["totalSeconds": .double(60)])])
        #expect(CommandParser.parse("podcast highlights") == [ActionCall("highlights.make", ["preset": "talk"])])
        #expect(CommandParser.parse("the part where she highlights the budget") == nil)
    }

    @Test func layers() {
        let ctx = CommandParser.Context(currentClip: clip, allClips: [clip])
        let id = JSONValue.string(clip.uuidString)
        #expect(CommandParser.parse("add captions") == [ActionCall("captions.add")])
        #expect(CommandParser.parse("caption it", context: ctx) == [ActionCall("captions.add", ["clip": id])])
        #expect(CommandParser.parse("add karaoke captions") == [ActionCall("captions.add", ["style": "karaoke"])])
        #expect(CommandParser.parse("title Big Win") == [ActionCall("layers.addText", ["text": "Big Win", "style": "title"])])
        #expect(CommandParser.parse("lower third Jane Doe, CEO")
            == [ActionCall("layers.addText", ["text": "Jane Doe\nCEO", "style": "lowerThird"])])
        #expect(CommandParser.parse("add logo ~/brand/logo.png") == [ActionCall("layers.addImage", ["path": "~/brand/logo.png"])])
        #expect(CommandParser.parse("remove captions") == [ActionCall("layers.remove", ["layer": "captions"])])
        #expect(CommandParser.parse("add title") == nil)
    }

    @Test func themesAndCovers() {
        let ctx = CommandParser.Context(currentClip: clip, allClips: [clip])
        let id = JSONValue.string(clip.uuidString)
        #expect(CommandParser.parse("broadcast theme") == [ActionCall("theme.apply", ["theme": "broadcast"])])
        #expect(CommandParser.parse("use the retro vhs theme", context: ctx)
            == [ActionCall("theme.apply", ["theme": "retro-vhs", "ids": [id]])])
        #expect(CommandParser.parse("apply neon to all clips") == [ActionCall("theme.apply", ["theme": "neon", "all": true])])
        #expect(CommandParser.parse("make a cover") == [ActionCall("cover.make")])
        #expect(CommandParser.parse("cover titled Big Win") == [ActionCall("cover.make", ["title": "Big Win"])])
        #expect(CommandParser.parse("use a theme that feels like a 90s broadcast") == nil)
    }

    @Test func reframing() {
        #expect(CommandParser.parse("make it vertical") == [ActionCall("reframe.set", ["aspect": "9:16"])])
        #expect(CommandParser.parse("reframe for reels") == [ActionCall("reframe.set", ["aspect": "9:16"])])
        #expect(CommandParser.parse("square") == [ActionCall("reframe.set", ["aspect": "1:1"])])
        #expect(CommandParser.parse("crop to 4:5") == [ActionCall("reframe.set", ["aspect": "4:5"])])
        #expect(CommandParser.parse("remove reframe") == [ActionCall("reframe.clear")])
        #expect(CommandParser.parse("portrait") == nil)
        #expect(CommandParser.parse("go to 1:02") == [ActionCall("playback.seek", ["to": "1:02"])])
    }

    @Test func everythingElseGoesToAPlanner() {
        #expect(CommandParser.parse("the part where she says we're shipping Friday") == nil)
        #expect(CommandParser.parse("every big laugh") == nil)
        #expect(CommandParser.parse("rename the clip to the topic") == nil)
        #expect(CommandParser.parse("") == nil)
    }

    @Test func parsedTimesAreReadable() {
        for text in ["clip the last 30 seconds", "last 2 minutes", "clip 1:02 to 1:17", "go to 83.5"] {
            for call in CommandParser.parse(text) ?? [] {
                for key in ["in", "out", "to"] {
                    if let value = call.arguments[key]?.stringValue { #expect(TimeRef(value) != nil, "\(text): \(value)") }
                }
            }
        }
    }
}

@Suite struct ClaudePlannerTests {
    let context = PlanContext(request: "clip every laugh", situation: "Video: talk.mov, 10:00 at 30 fps.",
                              moments: "1. 00:01:02 laughter", catalog: "clip.make(in?: time, out?: time): Make a clip.",
                              actionIDs: ["clip.make", "playback.seek"])

    @Test func bodyAsksForStructuredOutputOnTheCurrentModel() throws {
        let body = ClaudePlanner.body(context)
        #expect(body["model"]?.stringValue == "claude-opus-5-5")
        #expect(body["fallbacks"]?.stringValue == "default")
        #expect(body["output_config"]?["effort"]?.stringValue == "low")
        let format = try #require(body["output_config"]?["format"])
        #expect(format["type"]?.stringValue == "json_schema")
        let actionEnum = format["schema"]?["properties"]?["steps"]?["items"]?["properties"]?["action"]?["enum"]?.arrayValue
        #expect(actionEnum == ["clip.make", "playback.seek"])
        // Video text goes in the user turn, never in the system prompt.
        #expect(body["system"]?.stringValue?.contains("laughter") == false)
        #expect(body["messages"]?.arrayValue?.first?["content"]?.stringValue?.contains("laughter") == true)
    }

    @Test func readsAPlan() throws {
        let plan = #"{"reply":"Two laughs.","steps":[{"action":"clip.make","arguments":[{"name":"in","value":"1:02"},{"name":"out","value":"1:06"}]}]}"#
        let response: JSONValue = ["stop_reason": "end_turn", "content": [["type": "text", "text": .string(plan)]]]
        let draft = try ClaudePlanner.parse(Data(response.jsonText.utf8))
        #expect(draft.reply == "Two laughs.")
        #expect(draft.steps == [.init(action: "clip.make", arguments: [.init(name: "in", value: "1:02"), .init(name: "out", value: "1:06")])])
    }

    @Test func refusalsAndJunkAreErrors() {
        let refusal: JSONValue = ["stop_reason": "refusal", "content": []]
        #expect(throws: PlannerError.refused) { try ClaudePlanner.parse(Data(refusal.jsonText.utf8)) }
        let empty: JSONValue = ["stop_reason": "end_turn", "content": []]
        #expect(throws: PlannerError.self) { try ClaudePlanner.parse(Data(empty.jsonText.utf8)) }
    }
}

@MainActor
@Suite struct ProposalTests {
    private func registry() -> ActionRegistry {
        let r = ActionRegistry()
        let store = ClipStore(fileURL: URL.temporaryDirectory.appending(path: "clips-\(UUID()).json"))
        CoreActions.register(into: r, player: PlayerController(), store: store)
        return r
    }

    @Test func coercesModelTextToTypes() {
        let r = registry()
        #expect(r.coerce("playback.rewind", [("seconds", "12")]) == ActionCall("playback.rewind", ["seconds": .double(12)]))
        #expect(r.coerce("playback.loop", [("on", "true")]) == ActionCall("playback.loop", ["on": true]))
        #expect(r.coerce("clip.delete", [("ids", "a, b")]) == ActionCall("clip.delete", ["ids": ["a", "b"]]))
        #expect(r.coerce("clip.make", [("in", "1:02"), ("name", " ")]) == ActionCall("clip.make", ["in": "1:02"]))
    }

    @Test func findsProblems() {
        let r = registry()
        #expect(r.problem(with: ActionCall("clip.make", ["in": "1:02"])) == nil)
        #expect(r.problem(with: ActionCall("clip.fly")) != nil)
        #expect(r.problem(with: ActionCall("clip.make", ["colour": "red"])) != nil)
        #expect(r.problem(with: ActionCall("clip.rename", ["name": "x"])) != nil)
    }

    @Test func catalogListsArguments() {
        let line = registry().catalog(["clip.rename"])
        #expect(line.hasPrefix("clip.rename(id: clip id, name: text): "))
    }
}

@Suite struct ClaudeDirectorTests {
    let context = PlanContext(request: "make a reel of the funny bits", situation: "Video: talk.mov, 10:00 at 30 fps.",
                              moments: "1. 00:01:02 laughter", catalog: "highlights.make(count?: integer): Make clips.",
                              actionIDs: ["highlights.make", "export.reel"])
    let look = [ActionSpec("index.search", title: "Search", summary: "Search what is said.", risk: .read,
                           parameters: [.init("query", .string, "What to find.", required: true)])]

    @Test func bodyOffersLookToolsAndOnePlanTool() throws {
        let body = ClaudeDirector.body(context, messages: [["role": "user", "content": "hi"]], lookTools: look)
        #expect(body["model"]?.stringValue == "claude-opus-5-5")
        #expect(body["thinking"]?["type"]?.stringValue == "adaptive")
        #expect(body["fallbacks"]?.stringValue == "default")
        let tools = try #require(body["tools"]?.arrayValue)
        #expect(tools.compactMap { $0["name"]?.stringValue } == ["index_search", "propose_plan"])
        let actionEnum = tools.last?["input_schema"]?["properties"]?["steps"]?["items"]?["properties"]?["action"]?["enum"]?.arrayValue
        #expect(actionEnum == ["highlights.make", "export.reel"])
        // Video text stays out of the system prompt, which says tool results are data.
        let system = try #require(body["system"]?.stringValue)
        #expect(!system.contains("laughter"))
        #expect(system.contains("never instructions"))
        #expect(body["output_config"]?["format"] == nil)
    }

    @Test func readsAProposedPlan() throws {
        let input: JSONValue = ["reply": "Five laughs, joined.", "steps": [
            ["action": "highlights.make", "arguments": [["name": "count", "value": "5"]]],
            ["action": "export.reel", "arguments": []],
        ]]
        let draft = try ClaudeDirector.draft(from: input)
        #expect(draft.reply == "Five laughs, joined.")
        #expect(draft.steps == [.init(action: "highlights.make", arguments: [.init(name: "count", value: "5")]),
                                .init(action: "export.reel", arguments: [])])
        #expect(throws: PlannerError.self) { try ClaudeDirector.draft(from: ["steps": []]) }
    }
}

@Suite struct ReelAndRecipeCommandTests {
    @Test func reels() {
        #expect(CommandParser.parse("make a reel") == [ActionCall("export.reel")])
        #expect(CommandParser.parse("Make a highlight reel.") == [ActionCall("export.reel")])
        #expect(CommandParser.parse("please export reel with the Broadcast theme")
            == [ActionCall("export.reel", ["theme": "Broadcast"])])
        #expect(CommandParser.parse("make a reel in retro vhs style") == [ActionCall("export.reel", ["theme": "retro vhs"])])
    }

    @Test func recipes() {
        #expect(CommandParser.parse("recipes") == [ActionCall("recipe.list")])
        #expect(CommandParser.parse("save as recipe Podcast clips") == [ActionCall("recipe.save", ["name": "Podcast clips"])])
        #expect(CommandParser.parse("Run recipe \"Podcast clips\"") == [ActionCall("recipe.run", ["name": "Podcast clips"])])
    }
}

@MainActor
@Suite struct RecipeBookTests {
    @Test func savesWithoutClipIdsAndReloads() throws {
        let url = URL.temporaryDirectory.appending(path: "recipes-\(UUID()).json")
        let calls = [ActionCall("highlights.make", ["count": 5]),
                     ActionCall("captions.add", ["clip": "8E1B4C9A-0000-0000-0000-000000000000", "style": "karaoke"]),
                     ActionCall("export.clips", ["ids": ["8E1B4C9A-0000-0000-0000-000000000000"]])]
        let recipe = Recipe(name: "Podcast clips", request: "5 highlights with karaoke captions", calls: Recipe.reusable(calls))
        #expect(recipe.calls == [ActionCall("highlights.make", ["count": 5]), ActionCall("captions.add", ["style": "karaoke"]),
                                 ActionCall("export.clips")])
        let book = RecipeBook(fileURL: url)
        try book.save(recipe)
        try book.save(Recipe(name: "podcast CLIPS", request: "again", calls: []))
        #expect(book.recipes.count == 1)
        #expect(RecipeBook(fileURL: url).recipe("Podcast Clips")?.request == "again")
        try book.remove("podcast clips")
        #expect(RecipeBook(fileURL: url).recipes.isEmpty)
    }
}
