@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import RewindCore

private func seconds(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600) }

private func segment(_ i: Int, length: Double = 2) -> LiveSegment {
    LiveSegment(index: i, url: URL(filePath: "/tmp/segment-\(i).mov"),
                start: seconds(Double(i) * length), end: seconds(Double(i + 1) * length))
}

@Suite struct SegmentRingTests {
    @Test func keepsAtLeastTheCapacity() {
        var ring = SegmentRing(capacity: seconds(6))
        var removed: [LiveSegment] = []
        for i in 0..<6 { removed += ring.append(segment(i)) } // 0–12 s in 2 s pieces
        #expect(ring.start == seconds(6))
        #expect(ring.end == seconds(12))
        #expect(removed.map(\.index) == [0, 1, 2])
    }

    @Test func shrinkingDropsTheOldest() {
        var ring = SegmentRing(capacity: seconds(60))
        for i in 0..<10 { _ = ring.append(segment(i)) }
        let removed = ring.setCapacity(seconds(4))
        #expect(removed.count == 8)
        #expect(ring.duration == seconds(4))
    }

    @Test func findsTheSegmentAtATime() {
        var ring = SegmentRing(capacity: seconds(600))
        for i in 0..<100 { _ = ring.append(segment(i)) }
        #expect(ring.segment(at: seconds(0))?.index == 0)
        #expect(ring.segment(at: seconds(37.9))?.index == 18)
        #expect(ring.segment(at: seconds(38))?.index == 19)
        #expect(ring.segment(at: seconds(200)) == nil)
    }

    @Test func overlapping() {
        var ring = SegmentRing(capacity: seconds(600))
        for i in 0..<5 { _ = ring.append(segment(i)) }
        let hit = ring.overlapping(CMTimeRange(start: seconds(3), end: seconds(6)))
        #expect(hit.map(\.index) == [1, 2])
    }
}

@Suite struct LiveFormatTests {
    @Test func labels() {
        #expect(LiveFormat(width: 1920, height: 1080, fps: 60).label == "1920×1080 · 60 fps")
        #expect(LiveFormat(width: 1920, height: 1080, fps: 59.94).label == "1920×1080 · 59.94 fps")
    }
}

@Suite struct ReplayRangeTests {
    @Test func noMarksIsTheLastTenSeconds() {
        let r = ReplayRange.range(inPoint: nil, outPoint: nil, playhead: seconds(30))
        #expect(r.start == seconds(20))
        #expect(r.end == seconds(30))
    }

    @Test func neverOlderThanTheBuffer() {
        let r = ReplayRange.range(inPoint: nil, outPoint: nil, playhead: seconds(30), floor: seconds(25))
        #expect(r.start == seconds(25))
    }

    @Test func inWithoutOutRunsToThePlayhead() {
        let r = ReplayRange.range(inPoint: seconds(12), outPoint: nil, playhead: seconds(40))
        #expect(r.start == seconds(12))
        #expect(r.end == seconds(40))
    }
}

/// Writes real HEVC segments the way the recorder does, then checks they stitch back
/// together at the right times and that a range across segment boundaries exports.
@Suite(.serialized) struct LiveSegmentIOTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "RewindMachineTests-\(UUID().uuidString)")

    private func frame(at pts: CMTime) throws -> CMSampleBuffer {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_32BGRA, attributes, &buffer)
        let pixels = try #require(buffer)
        let format = try CMVideoFormatDescription(imageBuffer: pixels)
        let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: pts,
                                        decodeTimeStamp: .invalid)
        return try CMSampleBuffer(imageBuffer: pixels, formatDescription: format, sampleTiming: timing)
    }

    /// Three one-second segments at 30 fps, on a capture clock that starts at 100 s.
    private func writeSegments() async throws -> [LiveSegment] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clockStart = CMTime(value: 100 * 30, timescale: 30)
        var segments: [LiveSegment] = []
        for s in 0..<3 {
            let start = clockStart + CMTime(value: CMTimeValue(s * 30), timescale: 30)
            let url = folder.appending(path: "segment-\(s).mov")
            let writer = try SegmentWriter(index: s, url: url, start: start, width: 320, height: 180, fps: 30,
                                           withAudio: false)
            for f in 0..<30 {
                writer.appendVideo(try frame(at: start + CMTime(value: CMTimeValue(f), timescale: 30)))
                try await Task.sleep(for: .milliseconds(3)) // realtime input: give the encoder room
            }
            writer.end = start + CMTime(value: 30, timescale: 30)
            let ok = await withCheckedContinuation { c in writer.finish { c.resume(returning: $0) } }
            #expect(ok)
            segments.append(LiveSegment(index: s, url: url, start: start - clockStart, end: writer.end - clockStart))
        }
        return segments
    }

    @Test func segmentsStitchAndExport() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let segments = try await writeSegments()
        var loaded: [LoadedSegment] = []
        for s in segments { loaded.append(try await LoadedSegment.load(s)) }

        let built = try #require(LiveComposition(loaded))
        #expect(built.origin == .zero)
        let duration = try await built.composition.load(.duration)
        #expect(abs(duration.seconds - 3) < 0.05)

        // A gap where a segment failed keeps the later one at its own time.
        let gapped = try #require(LiveComposition([loaded[0], loaded[2]]))
        let gappedDuration = try await gapped.composition.load(.duration)
        #expect(abs(gappedDuration.seconds - 3) < 0.05)

        let out = folder.appending(path: "clip.mov")
        let range = CMTimeRange(start: seconds(0.5), end: seconds(2.5))
        _ = try await LiveClipExporter.export(loaded, range: range, to: out, mode: .fast)
        let clipDuration = try await AVURLAsset(url: out).load(.duration)
        #expect(abs(clipDuration.seconds - 2) < 0.1)
    }
}
