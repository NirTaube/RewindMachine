import Foundation
import Observation
import RewindCore

/// A saved plan to run again on another video: "Podcast clips: find 5 highlights,
/// karaoke captions, Broadcast theme, vertical, export". Saved from whatever the Ask bar
/// last did, without the clip ids, so it applies to whatever is open when it runs.
public struct Recipe: Codable, Sendable, Equatable, Identifiable {
    public var id: String { name.lowercased() }
    public var name: String
    /// What was asked when it was saved, for people reading the list.
    public var request: String
    public var calls: [ActionCall]
    public var created: Date

    public init(name: String, request: String, calls: [ActionCall], created: Date = .now) {
        self.name = name
        self.request = request
        self.calls = calls
        self.created = created
    }

    /// Ids name one clip of one video, so a recipe leaves them out; at run time each step
    /// that needs a clip gets the one being previewed or the newest (often the one the
    /// previous step just made).
    public static func reusable(_ calls: [ActionCall]) -> [ActionCall] {
        calls.map { call in
            var c = call
            for key in ["clip", "id", "ids"] { c.arguments[key] = nil }
            return c
        }
    }
}

@MainActor
@Observable
public final class RecipeBook {
    public private(set) var recipes: [Recipe] = []
    @ObservationIgnored private let fileURL: URL

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "RewindMachine/Recipes.json")
    }

    public init(fileURL: URL = RecipeBook.defaultURL) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode([Recipe].self, from: data) {
            recipes = saved
        }
    }

    public func recipe(_ name: String) -> Recipe? { recipes.first { $0.id == name.lowercased() } }

    public func save(_ recipe: Recipe) throws {
        recipes.removeAll { $0.id == recipe.id }
        recipes.append(recipe)
        try write()
    }

    public func remove(_ name: String) throws {
        recipes.removeAll { $0.id == name.lowercased() }
        try write()
    }

    private func write() throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(recipes).write(to: fileURL, options: .atomic)
    }
}

@MainActor
public enum RecipeActions {
    public static func register(into r: ActionRegistry, assistant: Assistant, book: RecipeBook,
                                player: PlayerController, store: ClipStore) {
        r.register(.init("recipe.list", title: "Recipes", summary: "Saved recipes: plans to run again on any video.", risk: .read)) { _ in
            .array(book.recipes.map { recipe in
                ["name": .string(recipe.name), "request": .string(recipe.request),
                 "steps": .array(recipe.calls.map { .string(assistant.describe($0)) })]
            })
        }
        r.register(.init("recipe.save", title: "Save Recipe",
                         summary: "Save what the Ask bar just did as a recipe with a name, to run again on other videos.",
                         risk: .reversible, parameters: [.init("name", .string, "What to call it.", required: true)])) { args in
            let name = try args.requireString("name").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 60 else { throw ActionError.invalidArgument("name", "1 to 60 characters") }
            guard let last = assistant.lastDone, !last.calls.isEmpty else {
                throw ActionError.unavailable("Do something with the Ask bar first; then save it as a recipe.")
            }
            let recipe = Recipe(name: name, request: last.request, calls: Recipe.reusable(last.calls))
            try book.save(recipe)
            return ["name": .string(name), "steps": .int(Int64(recipe.calls.count))]
        }
        r.register(.init("recipe.run", title: "Run Recipe", summary: "Run a saved recipe on the open video.",
                         risk: .costly, parameters: [.init("name", .string, "The recipe.", required: true)])) { args in
            let name = try args.requireString("name")
            guard let recipe = book.recipe(name) else { throw ActionError.invalidArgument("name", "no recipe called \(name)") }
            var results: [JSONValue] = []
            for var call in recipe.calls {
                // Steps that need a clip get the one being previewed, else the newest.
                if let spec = r.spec(call.action) {
                    for p in spec.parameters where p.required && p.kind == .clipID && call.arguments[p.name] == nil {
                        guard let clip = player.previewedClip(in: store) ?? store.clips.first else { break }
                        call.arguments[p.name] = .string(clip.id.uuidString)
                    }
                    for p in spec.parameters where p.required && p.kind == .clipIDs && call.arguments[p.name] == nil {
                        guard let clip = player.previewedClip(in: store) ?? store.clips.first else { break }
                        call.arguments[p.name] = .array([.string(clip.id.uuidString)])
                    }
                }
                results.append(try await r.perform(call.action, call.arguments, caller: .assistant))
            }
            return ["recipe": .string(recipe.name), "steps": .int(Int64(results.count))]
        }
        r.register(.init("recipe.delete", title: "Delete Recipe", summary: "Delete a saved recipe.", risk: .destructive,
                         parameters: [.init("name", .string, "The recipe.", required: true)])) { args in
            let name = try args.requireString("name")
            guard book.recipe(name) != nil else { throw ActionError.invalidArgument("name", "no recipe called \(name)") }
            try book.remove(name)
            return ["deleted": .string(name)]
        }
    }
}
