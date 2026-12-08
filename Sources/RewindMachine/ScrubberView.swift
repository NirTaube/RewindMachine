import CoreMedia
import RewindCore
import SwiftUI

/// Filmstrip scrubber with the in/out range and the playhead.
/// Dragging does tolerant, coalesced seeks; releasing lands on the exact frame.
struct ScrubberView: View {
    @Environment(PlayerController.self) private var player
    @Environment(\.displayScale) private var scale
    @State private var frames: [Int: CGImage] = [:]
    @State private var width: CGFloat = 0

    private let height: CGFloat = 64
    private let tile = CGSize(width: 96, height: 54)

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                filmstrip(width: geo.size.width)
                // Reads currentTime, so it's its own view: only it redraws at 60 Hz, not the filmstrip.
                RangeAndPlayhead(width: geo.size.width)
            }
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { player.scrub(to: time(at: $0.location.x, width: geo.size.width)) }
                    .onEnded { player.seekExact(time(at: $0.location.x, width: geo.size.width)) }
            )
            .onAppear { width = geo.size.width }
            .onChange(of: geo.size.width) { _, w in width = w }
        }
        .frame(height: height)
        .clipShape(.rect(cornerRadius: Theme.smallRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius).strokeBorder(Theme.stroke))
        .task(id: StripKey(url: player.source?.url, width: Int(width))) { await loadStrip() }
    }

    private func filmstrip(width: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<tileCount(width), id: \.self) { i in
                Group {
                    if let image = frames[i] {
                        Image(decorative: image, scale: scale).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Theme.surface
                    }
                }
                .frame(width: width / CGFloat(max(1, tileCount(width))), height: height)
                .clipped()
            }
        }
        .opacity(0.85)
    }

    // MARK: Math

    private func tileCount(_ width: CGFloat) -> Int { max(1, Int((width / tile.width).rounded(.up))) }

    private func time(at x: CGFloat, width: CGFloat) -> CMTime {
        let fraction = min(max(0, x / max(1, width)), 1)
        let d = player.duration
        return CMTime(value: CMTimeValue(Double(d.value) * fraction), timescale: d.timescale)
    }

    private func loadStrip() async {
        frames = [:]
        guard let url = player.source?.url, width > 0, player.duration.seconds > 0 else { return }
        let n = tileCount(width)
        let d = player.duration
        let times = (0..<n).map { i in
            CMTime(value: CMTimeValue(Double(d.value) * (Double(i) + 0.5) / Double(n)), timescale: d.timescale)
        }
        let size = CGSize(width: tile.width * scale, height: tile.height * scale)
        await AppThumbnails.shared.filmstrip(url: url, times: times, size: size) { i, image in
            frames[i] = image
        }
    }
}

/// The in/out range and the playhead. Split out of `ScrubberView` because both read
/// `currentTime` (the range's end follows the playhead until Out is set).
private struct RangeAndPlayhead: View {
    @Environment(PlayerController.self) private var player
    let width: CGFloat

    var body: some View {
        ZStack(alignment: .leading) {
            if player.inPoint != nil || player.outPoint != nil {
                let r = player.markedRange
                let x0 = x(for: r.start), x1 = x(for: r.end)
                Rectangle()
                    .fill(Theme.selection)
                    .overlay { Rectangle().strokeBorder(Theme.accentGradient, lineWidth: 2) }
                    .frame(width: max(2, x1 - x0))
                    .offset(x: x0)
            }
            Capsule()
                .fill(.white)
                .frame(width: 3)
                .shadow(color: Theme.accent.opacity(0.9), radius: 6)
                .offset(x: x(for: player.currentTime) - 1.5)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .allowsHitTesting(false)
    }

    private func x(for t: CMTime) -> CGFloat {
        guard player.duration.seconds > 0 else { return 0 }
        return CGFloat(t.seconds / player.duration.seconds) * width
    }
}

private struct StripKey: Equatable { let url: URL?; let width: Int }

/// One shared thumbnail cache for the timeline and the sidebar.
enum AppThumbnails {
    static let shared = Thumbnails()
}
