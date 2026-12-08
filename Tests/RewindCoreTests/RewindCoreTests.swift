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
