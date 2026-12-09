import CoreMedia
import RewindCore
import SwiftUI

/// The timeline card in live mode. It always shows the whole buffer, oldest moment on
/// the left, live on the right, so it grows and then rolls as recording goes on.
struct LiveTimeline: View {
    @Environment(LiveController.self) private var live
    @AppStorage("liveBufferMinutes") private var bufferMinutes = 10

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            LiveTrack()
        }
        .padding(.horizontal, Theme.spacing)
        .padding(.top, 10)
        .padding(.bottom, Theme.gap)
        .background(Theme.timelineFill, in: .rect(cornerRadius: Theme.spacing))
        .overlay(RoundedRectangle(cornerRadius: Theme.spacing).strokeBorder(Theme.stroke))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Live buffer")
                .font(Theme.sectionLabel)
                .tracking(0.8)
                .textCase(.uppercase)
                .foregroundStyle(Theme.textTertiary)
                .padding(.trailing, 4)

            Menu {
                ForEach(LiveBufferLength.choices, id: \.self) { minutes in
                    Button(LiveBufferLength.label(minutes)) {
                        bufferMinutes = minutes
                        live.setCapacity(LiveBufferLength.time(minutes))
                    }
                }
            } label: {
                ButtonLabel(title: "Keep last \(LiveBufferLength.label(bufferMinutes))", systemImage: "clock.arrow.circlepath")
            }
            .menuStyle(.button)
            .buttonStyle(RMButtonStyle())
            .fixedSize()
            .help("How much of the past stays on disk to rewind into")

            LiveStats()
            LiveSelectionInfo().padding(.leading, 4)
            Spacer(minLength: 0)
        }
        .frame(height: 32)
    }
}

enum LiveBufferLength {
    static let choices = [5, 10, 30, 60]
    static func label(_ minutes: Int) -> String { minutes == 60 ? "1 hour" : "\(minutes) min" }
    static func time(_ minutes: Int) -> CMTime { CMTime(value: CMTimeValue(minutes * 60), timescale: 1) }
}

/// "03:12 kept · 412 MB". Changes every segment, not every frame.
private struct LiveStats: View {
    @Environment(LiveController.self) private var live

    var body: some View {
        Text("\(Timecode.ruler(seconds: live.ring.duration.seconds)) kept · "
             + ByteCountFormatter.string(fromByteCount: live.bytesOnDisk, countStyle: .file))
            .font(Theme.monoSmall)
            .foregroundStyle(Theme.textTertiary)
            .monospacedDigit()
            .fixedSize()
    }
}

private struct LiveSelectionInfo: View {
    @Environment(LiveController.self) private var live

    var body: some View {
        if live.inPoint != nil || live.outPoint != nil {
            let range = live.markedRange
            HStack(spacing: 8) {
                Text("Selection").font(Theme.caption).foregroundStyle(Theme.selection)
                Text(Timecode.string(range.start, fps: live.fps) + " → "
                     + (live.outPoint == nil && live.isAtLive ? "now" : Timecode.string(range.end, fps: live.fps)))
                    .font(Theme.timecodeFont)
                    .foregroundStyle(Theme.textPrimary)
                Text(Timecode.seconds(range.duration)).font(Theme.timecodeFont).foregroundStyle(Theme.selection)
            }
            .monospacedDigit()
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Theme.selection.opacity(0.1), in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.selection.opacity(0.35)))
            .fixedSize()
        }
    }
}

// MARK: - Window

/// The span of live time the track shows: the whole buffer, at least 10 seconds wide
/// so the first moments of a recording aren't stretched across the screen.
struct LiveWindow: Equatable {
    let start: CMTime
    let end: CMTime

    init(start: CMTime, newest: CMTime) {
        self.start = start
        end = max(newest, start + CMTime(value: 10, timescale: 1))
    }

    var length: CMTime { end - start }

    func x(for time: CMTime, width: CGFloat) -> CGFloat {
        let l = length.seconds
        guard l > 0, time.isNumeric else { return 0 }
        return CGFloat((time - start).seconds / l) * width
    }

    func time(atX x: CGFloat, width: CGFloat) -> CMTime {
        let fraction = Double(min(max(0, x / max(1, width)), 1))
        return start + CMTimeMultiplyByFloat64(length, multiplier: fraction)
    }
}

// MARK: - Track

private enum LiveLayout {
    static let space = "liveTrack"
    static let rulerHeight: CGFloat = 18
    static let stripY: CGFloat = 24
    static let stripHeight: CGFloat = 60
    static var stripBottom: CGFloat { stripY + stripHeight }
    static var flagsY: CGFloat { stripBottom + 10 }
    static var height: CGFloat { flagsY + 22 }
}

/// Ruler, filmstrip of the buffer, the still-recording tail, In/Out, playhead and the live
/// edge. Redraws at the live edge's 30 Hz while recording; it is all Canvas and a few shapes.
private struct LiveTrack: View {
    @Environment(LiveController.self) private var live

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let window = LiveWindow(start: live.bufferStart, newest: live.isRecording ? live.liveEdge : live.playableEnd)
            ZStack(alignment: .topLeading) {
                LiveRuler(window: window, recording: live.isRecording)
                    .frame(height: LiveLayout.rulerHeight)
                LiveFilmstrip(window: window)
                    .frame(height: LiveLayout.stripHeight)
                    .offset(y: LiveLayout.stripY)
                if live.ring.isEmpty {
                    Text(live.phase == .starting ? "Starting…" : "Buffering the first seconds…")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textTertiary)
                        .frame(width: width, height: LiveLayout.stripHeight)
                        .offset(y: LiveLayout.stripY)
                }
                LiveRangeOverlay(window: window)
                LivePlayhead(window: window)
            }
            .frame(width: width, height: LiveLayout.height, alignment: .topLeading)
            .contentShape(.rect)
            .coordinateSpace(.named(LiveLayout.space))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { live.scrub(to: window.time(atX: $0.location.x, width: width)) }
                    .onEnded { live.seekExact(window.time(atX: $0.location.x, width: width)) }
            )
        }
        .frame(height: LiveLayout.height)
    }
}

/// Labels count back from the newest moment: −0:30, −1:00… and LIVE at the right edge.
private struct LiveRuler: View {
    let window: LiveWindow
    let recording: Bool

    var body: some View {
        Canvas { context, size in
            let seconds = window.length.seconds
            guard seconds > 0 else { return }
            let perSecond = size.width / seconds
            let steps: [Double] = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800]
            let step = steps.first { $0 * perSecond >= 90 } ?? 3600
            var k = 1.0
            while k * step <= seconds {
                let x = size.width - k * step * perSecond
                context.fill(Path(CGRect(x: x, y: size.height - 6, width: 1, height: 6)), with: .color(Theme.strokeStrong))
                let label = Text("−" + Timecode.ruler(seconds: k * step)).font(Theme.monoSmall).foregroundStyle(Theme.textTertiary)
                context.draw(label, at: CGPoint(x: x + 4, y: 0), anchor: .topLeading)
                k += 1
            }
        }
        .overlay(alignment: .topTrailing) {
            if recording {
                Text("LIVE")
                    .font(Theme.monoSmall)
                    .fontWeight(.bold)
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Theme.live, in: .rect(cornerRadius: 4))
                    .shadow(color: Theme.liveGlow, radius: 5)
                    .offset(y: -2)
            }
        }
    }
}

/// One frame per tile, from the segment under it. Past the newest finished segment, a
/// red wash: that part is still being written.
private struct LiveFilmstrip: View {
    @Environment(LiveController.self) private var live
    let window: LiveWindow

    var body: some View {
        let ring = live.ring
        let thumbnails = live.thumbnails
        let playableEnd = live.playableEnd
        Canvas { context, size in
            let shape = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 8)
            context.clip(to: shape)
            context.fill(shape, with: .color(Theme.surfaceRaised))

            let tileWidth = size.height * 16 / 9
            let tiles = Int((size.width / tileWidth).rounded(.up))
            for i in 0..<max(0, tiles) {
                let rect = CGRect(x: CGFloat(i) * tileWidth, y: 0, width: tileWidth, height: size.height)
                let t = window.time(atX: rect.midX, width: size.width)
                guard t < playableEnd, let segment = ring.segment(at: t),
                      let image = thumbnails[segment.index] else { continue }
                var tile = context
                tile.clip(to: Path(rect))
                tile.draw(Image(decorative: image, scale: 1), in: Self.fill(rect, image: image))
                tile.fill(Path(CGRect(x: rect.maxX - 1, y: 0, width: 1, height: size.height)),
                          with: .color(.black.opacity(0.35)))
            }

            let tailX = ring.isEmpty ? 0 : window.x(for: playableEnd, width: size.width)
            if tailX < size.width {
                context.fill(Path(CGRect(x: tailX, y: 0, width: size.width - tailX, height: size.height)),
                             with: .color(Theme.liveTail))
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.stroke))
    }

    /// Aspect fill, centered.
    private static func fill(_ rect: CGRect, image: CGImage) -> CGRect {
        let aspect = CGFloat(image.width) / CGFloat(max(1, image.height))
        let width = max(rect.width, rect.height * aspect)
        let height = width / aspect
        return CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
    }
}

/// Dimming outside the marks, the amber selection with draggable handles, and IN/OUT
/// flags. With no Out while live, the selection runs to the live edge.
private struct LiveRangeOverlay: View {
    @Environment(LiveController.self) private var live
    let window: LiveWindow

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            if live.inPoint != nil || live.outPoint != nil {
                let range = live.markedRange
                let x0 = window.x(for: range.start, width: width)
                let x1 = max(x0 + 2, window.x(for: range.end, width: width))
                let top = LiveLayout.stripY, height = LiveLayout.stripHeight

                ZStack(alignment: .topLeading) {
                    Group {
                        Theme.dim.frame(width: max(0, x0), height: height).offset(y: top)
                        Theme.dim.frame(width: max(0, width - x1), height: height).offset(x: x1, y: top)
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Theme.selection.opacity(0.08))
                            .strokeBorder(Theme.selection, lineWidth: 2)
                            .shadow(color: Theme.selection.opacity(0.35), radius: 7)
                            .frame(width: x1 - x0, height: height + 4)
                            .offset(x: x0, y: top - 2)
                        LiveFlag(label: "IN", time: range.start, fps: live.fps)
                            .offset(x: x0 - 6, y: LiveLayout.flagsY)
                        LiveFlag(label: "OUT", time: range.end, fps: live.fps)
                            .frame(width: max(0, x1 + 6), alignment: .trailing)
                            .offset(y: LiveLayout.flagsY)
                    }
                    .allowsHitTesting(false)

                    LiveHandle()
                        .frame(height: height + 4)
                        .offset(x: x0 - 6, y: top - 2)
                        .gesture(handleDrag(width: width, isIn: true))
                    LiveHandle()
                        .frame(height: height + 4)
                        .offset(x: x1 - 6, y: top - 2)
                        .gesture(handleDrag(width: width, isIn: false))
                }
            }
        }
    }

    private func handleDrag(width: CGFloat, isIn: Bool) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(LiveLayout.space))
            .onChanged { live.scrub(to: move(isIn: isIn, toX: $0.location.x, width: width)) }
            .onEnded { live.seekExact(move(isIn: isIn, toX: $0.location.x, width: width)) }
    }

    private func move(isIn: Bool, toX x: CGFloat, width: CGFloat) -> CMTime {
        let frame = live.frameDuration
        var t = window.time(atX: x, width: width)
        if isIn {
            if let out = live.outPoint { t = min(t, out - frame) }
            t = max(live.bufferStart, t)
            live.inPoint = t
        } else {
            let range = live.markedRange
            t = min(max(t, range.start + frame), live.isRecording ? live.liveEdge : live.playableEnd)
            if live.inPoint == nil { live.inPoint = range.start }
            live.outPoint = t
        }
        return t
    }
}

/// White playhead with a cyan glow when behind; at live it becomes a red line on the edge.
private struct LivePlayhead: View {
    @Environment(LiveController.self) private var live
    let window: LiveWindow

    var body: some View {
        GeometryReader { geo in
            let atLive = live.isAtLive && live.isRecording
            let x = min(geo.size.width, window.x(for: live.playhead, width: geo.size.width))
            let color = atLive ? Theme.live : Theme.playhead
            let height = LiveLayout.stripBottom + 4
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(atLive ? Theme.liveGlow : Theme.playheadGlow)
                    .frame(width: 6, height: height - 18)
                    .blur(radius: 3)
                    .offset(y: 18)
                RoundedRectangle(cornerRadius: 1)
                    .fill(color)
                    .frame(width: 2, height: height - 20)
                    .offset(y: 20)
            }
            .frame(width: 14)
            .offset(x: x - 7)
            .opacity(live.isActive && !live.ring.isEmpty || atLive ? 1 : 0)
        }
        .allowsHitTesting(false)
    }
}

/// Matches the file timeline's handle.
private struct LiveHandle: View {
    @State private var hovering = false

    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(Theme.handleFill)
            .overlay {
                HStack(spacing: 1) {
                    Capsule().fill(Theme.handleGrip).frame(width: 1.5, height: 22)
                    Capsule().fill(Theme.handleGrip).frame(width: 1.5, height: 22)
                }
            }
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.topHighlight(0.5, depth: 0.1)) }
            .shadow(color: Theme.dropShadow, radius: 3, y: 2)
            .frame(width: 12)
            .scaleEffect(x: hovering ? 1.15 : 1, y: 1)
            .contentShape(.rect)
            .pointerStyle(.columnResize)
            .onHover { hovering = $0 }
            .animation(.snappy(duration: 0.15), value: hovering)
    }
}

private struct LiveFlag: View {
    let label: String
    let time: CMTime
    let fps: Double

    var body: some View {
        HStack(spacing: 5) {
            Text(label).fontWeight(.bold)
            Text(Timecode.string(time, fps: fps))
        }
        .font(Theme.monoSmall)
        .foregroundStyle(Theme.surfaceInset)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Theme.selection, in: .rect(cornerRadius: 5))
        .fixedSize()
    }
}
