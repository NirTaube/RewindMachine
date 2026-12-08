import CoreMedia
import Foundation
import Testing
@testable import RewindCore

@Suite struct TimecodeTests {
    @Test func formatsMinutesSecondsFrames() {
        let t = CMTime(value: 75 * 30 + 12, timescale: 30) // 1:15 and 12 frames
        #expect(Timecode.string(t, fps: 30) == "01:15:12")
    }

    @Test func includesHoursWhenNeeded() {
        #expect(Timecode.string(CMTime(value: 3_661, timescale: 1), fps: 24) == "1:01:01:00")
    }

    @Test func shortDuration() {
        #expect(Timecode.duration(CMTime(value: 74, timescale: 10)) == "0:07.4")
        #expect(Timecode.duration(CMTime(value: 723, timescale: 1)) == "12:03")
    }
}

@Suite struct ClipTests {
    @Test func ordersInAndOut() {
        let src = SourceRef(url: URL(filePath: "/tmp/x.mov"))
        let clip = Clip(name: "a", source: src,
                        inPoint: CMTime(value: 900, timescale: 600),
                        outPoint: CMTime(value: 300, timescale: 600))
        #expect(clip.inPoint < clip.outPoint)
        #expect(clip.duration == CMTime(value: 600, timescale: 600))
    }

    @Test func roundTripsThroughJSONWithoutDrift() throws {
        let src = SourceRef(url: URL(filePath: "/tmp/x.mov"))
        let clip = Clip(name: "a", source: src,
                        inPoint: CMTime(value: 1001, timescale: 30000),
                        outPoint: CMTime(value: 90090, timescale: 30000))
        let back = try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(clip))
        #expect(back == clip)
    }

    @Test func resolvesMovedFileThroughBookmark() throws {
        let dir = URL.temporaryDirectory.appending(path: "resolve-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let original = dir.appending(path: "a.mov"), moved = dir.appending(path: "b.mov")
        try Data([0]).write(to: original)
        let src = SourceRef(url: original)
        #expect(src.resolve() == original)
        try FileManager.default.moveItem(at: original, to: moved)
        #expect(src.resolve().resolvingSymlinksInPath().path == moved.resolvingSymlinksInPath().path)
    }

    @MainActor @Test func storePersists() {
        let file = URL.temporaryDirectory.appending(path: "clips-\(UUID()).json")
        let store = ClipStore(fileURL: file)
        store.add(source: SourceRef(url: URL(filePath: "/tmp/x.mov")),
                  inPoint: .zero, outPoint: CMTime(value: 2, timescale: 1))
        #expect(ClipStore(fileURL: file).clips.count == 1)
    }
}

@Suite @MainActor struct ClipFlowTests {
    private func tempStore() -> ClipStore {
        ClipStore(fileURL: URL.temporaryDirectory.appending(path: "clips-\(UUID()).json"))
    }
    private let src = SourceRef(url: URL(filePath: "/tmp/x.mov"))
    private func t(_ seconds: Int64) -> CMTime { CMTime(value: seconds, timescale: 1) }

    @Test func namesStayUniqueAfterDeletes() {
        #expect(ClipStore.nextName(after: []) == "Clip 1")
        #expect(ClipStore.nextName(after: ["Clip 3", "Goal", "Clip 1"]) == "Clip 4")
    }

    @MainActor @Test func deleteCanBeUndoneInPlace() {
        let store = tempStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let a = store.add(source: src, inPoint: t(0), outPoint: t(1))
        let b = store.add(source: src, inPoint: t(1), outPoint: t(2))
        let c = store.add(source: src, inPoint: t(2), outPoint: t(3))
        undo.beginUndoGrouping()
        store.remove([a.id, c.id])
        undo.endUndoGrouping()
        #expect(store.clips.map(\.id) == [b.id])
        undo.undo()
        #expect(store.clips.map(\.id) == [c.id, b.id, a.id])
        undo.redo()
        #expect(store.clips.map(\.id) == [b.id])
    }

    @MainActor @Test func nothingToClipWithoutASource() {
        let player = PlayerController()
        #expect(player.clipRange == nil)
        #expect(player.makeClip(in: tempStore()) == nil)
    }
}

@Suite struct ExportNamingTests {
    private let folder = URL(filePath: "/tmp/out", directoryHint: .isDirectory)
    private func clip(_ name: String, exported: URL? = nil) -> Clip {
        Clip(name: name, source: SourceRef(url: URL(filePath: "/tmp/x.mov")),
             inPoint: .zero, outPoint: CMTime(value: 1, timescale: 1), exportedURL: exported)
    }

    @Test func sanitizesNames() {
        #expect(ExportNaming.baseName(for: "a/b:c") == "a-b-c")
        #expect(ExportNaming.baseName(for: "  ") == "Clip")
        #expect(ExportNaming.baseName(for: ".hidden") == "hidden")
    }

    @Test func neverPicksATakenFile() {
        let taken: Set<String> = ["Goal.mov", "Goal 2.mov"]
        let dest = ExportNaming.destination(for: clip("Goal"), in: folder) { taken.contains($0.lastPathComponent) }
        #expect(dest.lastPathComponent == "Goal 3.mov")
    }

    @Test func reExportReusesItsOwnFile() {
        let own = folder.appending(path: "Goal 2.mov")
        let dest = ExportNaming.destination(for: clip("Goal", exported: own), in: folder) { _ in true }
        #expect(dest == own)
    }

    @Test func renamedClipGetsANewFile() {
        let own = folder.appending(path: "Goal.mov")
        let dest = ExportNaming.destination(for: clip("Save", exported: own), in: folder) { _ in false }
        #expect(dest.lastPathComponent == "Save.mov")
    }
}

@Suite struct TimelineEngineTests {
    private func t(_ value: Int64, _ scale: Int32 = 30) -> CMTime { CMTime(value: value, timescale: scale) }

    @Test func snapsToTheNearestCandidateWithinReach() {
        let cuts = [t(30), t(90), t(100)]
        #expect(Snapping.snap(t(93), to: cuts, tolerance: t(5)) == t(90))
        #expect(Snapping.snap(t(97), to: cuts, tolerance: t(5)) == t(100))
        #expect(Snapping.snap(t(60), to: cuts, tolerance: t(5)) == t(60))
        #expect(Snapping.snap(t(60), to: [], tolerance: t(5)) == t(60))
    }

    @Test func snapCandidatesIncludeClipEdgesOfTheSameSource() {
        let a = SourceRef(url: URL(filePath: "/tmp/a.mov")), b = SourceRef(url: URL(filePath: "/tmp/b.mov"))
        let clips = [Clip(name: "1", source: a, inPoint: t(10), outPoint: t(20)),
                     Clip(name: "2", source: b, inPoint: t(40), outPoint: t(50))]
        #expect(Snapping.candidates(cuts: [t(5)], clips: clips, source: a) == [t(5), t(10), t(20)])
    }

    @Test func peaksFillEveryBucketAcrossChunks() {
        var builder = PeakBuilder(count: 4, totalSamples: 8)
        builder.add([0, 16_384, 0, 0])
        builder.add([-32_768, 0, 8_192, 0])
        #expect(builder.peaks == [0.5, 0, 1, 0.25])
    }

    @Test func findsCutsButIgnoresSteadyMotion() {
        var finder = CutFinder()
        let scores: [Double] = [0.02, 0.03, 0.02, 0.40, 0.02, 0.03, 0.10, 0.11, 0.10, 0.11]
        for (i, score) in scores.enumerated() { finder.add(difference: score, at: t(Int64(i) * 30)) }
        #expect(finder.cuts == [t(90)])
    }

    @Test func cutsRespectTheMinimumGap() {
        var finder = CutFinder()
        finder.add(difference: 0.5, at: t(30))
        finder.add(difference: 0.5, at: t(31)) // a flash: one frame later
        finder.add(difference: 0.5, at: t(60))
        #expect(finder.cuts == [t(30), t(60)])
    }
}

@Suite @MainActor struct SelectionTests {
    private func t(_ seconds: Int64) -> CMTime { CMTime(value: seconds, timescale: 1) }

    @Test func shiftClickSelectsFromThePlayhead() {
        let player = PlayerController() // playhead at zero
        player.extendSelection(to: t(5))
        #expect(player.inPoint == .zero)
        #expect(player.outPoint == t(5))
    }

    @Test func shiftClickMovesTheNearerMark() {
        let player = PlayerController()
        player.inPoint = t(10)
        player.outPoint = t(20)
        player.extendSelection(to: t(26)) // past the end: grows
        #expect(player.outPoint == t(26))
        player.extendSelection(to: t(4)) // before the start: grows
        #expect(player.inPoint == t(4))
        player.extendSelection(to: t(22)) // inside, nearer the end: shrinks
        #expect(player.inPoint == t(4))
        #expect(player.outPoint == t(22))
    }

    @Test func selectionNeverCollapsesBelowOneFrame() {
        let player = PlayerController()
        player.extendSelection(to: .zero) // click exactly on the playhead
        #expect(player.outPoint! - player.inPoint! == player.frameDuration)
        player.inPoint = t(10)
        player.outPoint = t(20)
        player.extendSelection(to: t(20) + player.frameDuration) // nudge out, then drag it onto in
        player.outPoint = t(11)
        player.extendSelection(to: t(11))
        #expect(player.outPoint! > player.inPoint!)
    }
}
