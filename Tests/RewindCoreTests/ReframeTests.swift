import CoreMedia
import Foundation
@testable import RewindCore
import Testing

private func t(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }

@Suite struct ReframeTests {
    let hd = CGSize(width: 1920, height: 1080)

    @Test func cropSizes() {
        #expect(Reframe(aspect: .vertical).cropSize(for: hd) == CGSize(width: 606, height: 1080))
        #expect(Reframe(aspect: .square).cropSize(for: hd) == CGSize(width: 1080, height: 1080))
        #expect(Reframe(aspect: .portrait).cropSize(for: hd) == CGSize(width: 864, height: 1080))
        // A vertical phone video to 16:9 crops the height instead.
        #expect(Reframe(aspect: .wide).cropSize(for: CGSize(width: 1080, height: 1920)) == CGSize(width: 1080, height: 606))
    }

    @Test func followsTheKeysInAStraightLine() {
        let r = Reframe(aspect: .vertical, keys: [.init(time: t(0), x: 0.2, y: 0.5), .init(time: t(2), x: 0.6, y: 0.5)])
        #expect(abs(r.center(at: 1).x - 0.4) < 1e-9)
        #expect(r.center(at: -1).x == 0.2)
        #expect(r.center(at: 9).x == 0.6)
        #expect(Reframe(aspect: .square).center(at: 3) == CGPoint(x: 0.5, y: 0.5))
    }

    @Test func cropStaysInsideTheFrame() {
        let edge = Reframe(aspect: .vertical, keys: [.init(time: t(0), x: 0.99, y: 0.5)])
        let rect = edge.cropRect(at: 0, source: hd)
        #expect(rect.maxX == hd.width)
        #expect(rect.minY == 0 && rect.height == hd.height)
        let left = Reframe(aspect: .vertical, keys: [.init(time: t(0), x: 0, y: 0.5)]).cropRect(at: 0, source: hd)
        #expect(left.minX == 0)
    }

    @Test func smoothingDropsJitter() {
        // A subject that wobbles a little around the middle gives one still key.
        let wobble = (0..<20).map { i in (Double(i) * 0.5, CGPoint(x: 0.5 + (i % 2 == 0 ? 0.01 : -0.01), y: 0.5)) }
        #expect(Reframe.smooth(wobble, step: 0.5).count == 1)
        // One that walks across the frame gives keys that follow it.
        let walk = (0..<20).map { i in (Double(i) * 0.5, CGPoint(x: 0.1 + Double(i) * 0.04, y: 0.5)) }
        let keys = Reframe.smooth(walk, step: 0.5)
        #expect(keys.count > 3)
        #expect(zip(keys, keys.dropFirst()).allSatisfy { $0.x < $1.x })
    }

    @Test func savedInTheClip() throws {
        var clip = Clip(name: "A", source: SourceRef(url: URL(fileURLWithPath: "/tmp/a.mov")), inPoint: t(0), outPoint: t(5))
        #expect(!clip.needsRender)
        clip.reframe = Reframe(aspect: .vertical, keys: [.init(time: t(1), x: 0.3, y: 0.5)])
        #expect(clip.needsRender)
        let back = try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(clip))
        #expect(back.reframe == clip.reframe)
    }
}
