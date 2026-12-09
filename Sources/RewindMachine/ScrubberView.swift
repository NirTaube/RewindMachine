import AppKit
import CoreMedia
import Observation
import RewindCore
import RewindIndex
import SwiftUI

/// The timeline card: header (zoom, magnet, Detect scenes, selection), the scrubber, and
/// the overview strip. Zooming shows a window of the file; the window pages along with the
/// playhead so the filmstrip reloads rarely, not every frame.
struct TimelineView: View {
    @Environment(PlayerController.self) private var player
    @State private var zoomLevel = 0.0 // zoom = 2^level, 1× to 32×
    @State private var viewStart: CMTime = .zero
    @State private var scenes = SceneScan()
    @AppStorage("snapping") private var snapping = true

    private static let maxZoomLevel = 5.0

    private var viewport: Viewport {
        Viewport(duration: player.duration, zoom: pow(2, zoomLevel), start: viewStart)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            ScrubberView(viewport: viewport, cuts: scenes.cuts, snapping: snapping)
            OverviewBar(viewport: viewport) { center in setStart(around: center) }
        }
        .padding(.horizontal, Theme.spacing)
        .padding(.top, 10)
        .padding(.bottom, Theme.gap)
        .background(Theme.timelineFill, in: .rect(cornerRadius: Theme.spacing))
        .overlay(RoundedRectangle(cornerRadius: Theme.spacing).strokeBorder(Theme.stroke))
        .background {
            // Leaf: reads currentTime, pages the zoomed window when the playhead leaves it.
            PlayheadFollower(viewport: viewport) { t in setStart(around: t, lead: 0.1) }
        }
        .onChange(of: player.source?.url) {
            zoomLevel = 0
            viewStart = .zero
            scenes.reset()
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            Text("Timeline")
                .font(Theme.sectionLabel)
                .tracking(0.8)
                .textCase(.uppercase)
                .foregroundStyle(Theme.textTertiary)
                .padding(.trailing, 8)

            Group {
                Button("Zoom Out", systemImage: "minus.magnifyingglass") { zoom(by: -1) }
                    .buttonStyle(IconButtonStyle())
                    .disabled(zoomLevel <= 0)
                Slider(value: Binding(get: { zoomLevel }, set: { zoom(to: $0) }), in: 0...Self.maxZoomLevel)
                    .controlSize(.mini)
                    .tint(Theme.accent)
                    .frame(width: 96)
                    .help("Zoom \(Int(pow(2, zoomLevel).rounded()))×")
                Button("Zoom In", systemImage: "plus.magnifyingglass") { zoom(by: 1) }
                    .buttonStyle(IconButtonStyle())
                    .disabled(zoomLevel >= Self.maxZoomLevel)

                Button { snapping.toggle() } label: {
                    MagnetIcon().frame(width: 15, height: 15)
                }
                .buttonStyle(IconButtonStyle(kind: .glass, isOn: snapping))
                .help(snapping ? "Snapping on: marks and playhead snap to cuts and clip edges"
                               : "Snapping off")

                Button { scenes.toggle(url: player.source?.url) } label: {
                    if let progress = scenes.progress {
                        ButtonLabel(title: "Detecting… \(Int(progress * 100))%", systemImage: "xmark")
                    } else {
                        ButtonLabel(title: scenes.found == nil ? "Detect scenes" : "\(scenes.cuts.count) scenes",
                                    systemImage: "sparkles")
                    }
                }
                .buttonStyle(RMButtonStyle())
                .help(scenes.progress == nil ? "Find hard cuts so marks can snap to them" : "Stop detecting")
            }
            .disabled(player.source == nil)

            SelectionInfo().padding(.leading, 8)
            Spacer(minLength: 0)
        }
        .frame(height: 32)
    }

    // MARK: Zoom

    private func zoom(by step: Double) { zoom(to: (zoomLevel + step).rounded()) }

    private func zoom(to level: Double) {
        zoomLevel = min(max(0, level), Self.maxZoomLevel)
        setStart(around: player.currentTime) // read in an action, not in body: no 60 Hz dependency
    }

    /// Puts `time` at `lead` (0...1) of the visible window, clamped to the file.
    private func setStart(around time: CMTime, lead: Double = 0.5) {
        let length = viewport.length
        let start = time - CMTimeMultiplyByFloat64(length, multiplier: lead)
        let latest = max(.zero, player.duration - length)
        viewStart = min(max(.zero, start), latest)
    }
}

// MARK: - Viewport

/// The visible window of the file. All position math goes through here.
struct Viewport: Equatable {
    let duration: CMTime
    let start: CMTime
    let length: CMTime

    init(duration: CMTime, zoom: Double, start: CMTime) {
        self.duration = duration
        let length = zoom <= 1 ? duration : CMTimeMultiplyByFloat64(duration, multiplier: 1 / zoom)
        self.length = length
        self.start = zoom <= 1 ? .zero : min(max(.zero, start), max(.zero, duration - length))
    }

    var end: CMTime { start + length }
    var isZoomed: Bool { length < duration }

    func x(for time: CMTime, width: CGFloat) -> CGFloat {
        let l = length.seconds
        guard l > 0, time.isNumeric else { return 0 }
        return CGFloat((time - start).seconds / l) * width
    }

    /// The time under `x`, in the asset's own timescale.
    func time(atX x: CGFloat, width: CGFloat) -> CMTime {
        let fraction = Double(min(max(0, x / max(1, width)), 1))
        let t = start + CMTimeMultiplyByFloat64(length, multiplier: fraction)
        return CMTimeConvertScale(t, timescale: duration.timescale, method: .roundHalfAwayFromZero)
    }

    /// The span of time covered by `points` of timeline: the magnet's reach.
    func span(points: CGFloat, width: CGFloat) -> CMTime {
        CMTimeMultiplyByFloat64(length, multiplier: Double(points / max(1, width)))
    }
}

// MARK: - Scrubber

/// Ruler, clip markers, filmstrip, waveform, the in/out selection with handles, and the
/// playhead. Dragging does tolerant, coalesced seeks; releasing lands on the exact frame.
struct ScrubberView: View {
    @Environment(PlayerController.self) private var player
    @Environment(ClipStore.self) private var store
    @Environment(IndexController.self) private var index
    let viewport: Viewport
    let cuts: [CMTime]
    let snapping: Bool
    @State private var peaks: [Float] = []
    /// Highlight score per half second, once the video is analyzed.
    @State private var heat: [Float] = []
    /// Set for the length of one click or drag: true when it began with Shift held.
    @State private var selecting: Bool?

    var body: some View {
        let layout = ScrubberLayout(hasWaveform: !peaks.isEmpty)
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .topLeading) {
                if player.source == nil {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Theme.stroke, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .background(Theme.surfaceInset.opacity(0.6), in: .rect(cornerRadius: 8))
                        .frame(height: layout.stripHeight)
                        .offset(y: layout.stripY)
                } else {
                    Ruler(viewport: viewport).frame(height: layout.rulerHeight)
                    ClipMarkers(viewport: viewport, clips: clipsInSource)
                        .frame(height: 4)
                        .offset(y: layout.markersY)
                    Filmstrip(viewport: viewport, cuts: cuts)
                        .frame(height: layout.stripHeight)
                        .offset(y: layout.stripY)
                    if !heat.isEmpty {
                        HeatStrip(viewport: viewport, heat: heat)
                            .frame(height: 4)
                            .offset(y: layout.stripY + layout.stripHeight - 4)
                    }
                    if layout.hasWaveform {
                        WaveformLane(viewport: viewport, peaks: peaks)
                            .frame(height: layout.waveHeight)
                            .offset(y: layout.waveY)
                    }
                    // Read currentTime, so they are leaf views: the filmstrip never redraws at 60 Hz.
                    RangeOverlay(viewport: viewport, layout: layout, snap: snap)
                    Playhead(viewport: viewport, layout: layout)
                }
            }
            .frame(width: width, height: layout.height, alignment: .topLeading)
            .contentShape(.rect)
            .coordinateSpace(.named(ScrubberLayout.space))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        // Shift decides once, at mouse down, whether this drag selects or scrubs.
                        if selecting == nil { selecting = NSEvent.modifierFlags.contains(.shift) }
                        let t = snap(viewport.time(atX: value.location.x, width: width), width)
                        player.scrub(to: selecting == true ? player.extendSelection(to: t) : t)
                    }
                    .onEnded { value in
                        let t = snap(viewport.time(atX: value.location.x, width: width), width)
                        player.seekExact(selecting == true ? player.extendSelection(to: t) : t)
                        selecting = nil
                    }
            )
            .help("Click to move the playhead. Shift-click to select from the playhead to there, or to move the nearer mark.")
        }
        .frame(height: layout.height)
        .clipped()
        .animation(.easeOut(duration: 0.2), value: layout.hasWaveform)
        .task(id: player.source?.url) {
            peaks = []
            guard let url = player.source?.url else { return }
            peaks = await AppWaveform.shared.peaks(url: url, count: 4_000)
        }
        .task(id: index.index?.updatedAt) {
            // Off the main thread (a few ms per hour of video); redone only when the analysis changes.
            guard let i = index.index else { heat = []; return }
            heat = await Task.detached(priority: .utility) { Highlights.curve(i) }.value
        }
    }

    private var clipsInSource: [Clip] {
        guard let url = player.source?.url else { return [] }
        return store.clips.filter { $0.source.url == url }
    }

    /// The magnet: within 8 pt of a scene cut or a clip edge, land on it.
    private func snap(_ time: CMTime, _ width: CGFloat) -> CMTime {
        guard snapping else { return time }
        let candidates = Snapping.candidates(cuts: cuts, clips: store.clips, source: player.source)
        return Snapping.snap(time, to: candidates, tolerance: viewport.span(points: 8, width: width))
    }
}

/// Vertical layout of the scrubber, from the Figma frame (184 pt with the waveform lane).
struct ScrubberLayout: Equatable {
    static let space = "scrubber"
    let hasWaveform: Bool
    let rulerHeight: CGFloat = 22
    let markersY: CGFloat = 26
    let stripY: CGFloat = 36
    let stripHeight: CGFloat = 64
    var waveY: CGFloat { stripY + stripHeight + 6 }
    let waveHeight: CGFloat = 44
    /// Bottom of the media lanes; the selection and dimming cover down to here.
    var laneBottom: CGFloat { hasWaveform ? waveY + waveHeight : stripY + stripHeight }
    var flagsY: CGFloat { laneBottom + 10 }
    var height: CGFloat { flagsY + 24 }
}

/// Time labels and ticks. Picks a major step that leaves at least ~110 pt between labels.
private struct Ruler: View {
    let viewport: Viewport
    private static let steps: [Double] = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600]

    var body: some View {
        Canvas { context, size in
            let seconds = viewport.length.seconds
            guard seconds > 0, size.width > 0 else { return }
            let pointsPerSecond = size.width / seconds
            let major = Self.steps.first { $0 * pointsPerSecond >= 110 } ?? Self.steps.last!
            let minor = major / 5
            let sub = minor / 2
            let start = viewport.start.seconds
            var t = (start / sub).rounded(.down) * sub
            let end = start + seconds
            while t <= end + sub {
                let x = (t - start) * pointsPerSecond
                let isMajor = abs(t / major - (t / major).rounded()) < 1e-6
                let isMinor = abs(t / minor - (t / minor).rounded()) < 1e-6
                let (h, color): (CGFloat, Color) = isMajor ? (12, Theme.textTertiary)
                    : isMinor ? (7, Theme.strokeStrong) : (4, Theme.stroke)
                context.fill(Path(CGRect(x: x, y: size.height - h, width: 1, height: h)), with: .color(color))
                if isMajor {
                    let label = Text(Timecode.ruler(seconds: t)).font(Theme.monoSmall).foregroundStyle(Theme.textTertiary)
                    context.draw(label, at: CGPoint(x: x + 4, y: 0), anchor: .topLeading)
                }
                t += sub
            }
        }
        .allowsHitTesting(false)
    }
}

/// Existing clips of this file, as colored bars above the filmstrip.
private struct ClipMarkers: View {
    let viewport: Viewport
    let clips: [Clip]

    var body: some View {
        Canvas { context, size in
            for clip in clips {
                let x0 = viewport.x(for: clip.inPoint, width: size.width)
                let x1 = viewport.x(for: clip.outPoint, width: size.width)
                guard x1 >= 0, x0 <= size.width else { continue }
                let rect = CGRect(x: x0, y: 0, width: max(2, x1 - x0), height: size.height)
                context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(Theme.clipColor(for: clip)))
            }
        }
        .allowsHitTesting(false)
    }
}

/// Thumbnail tiles across the visible window, plus scene cuts once detected.
private struct Filmstrip: View {
    @Environment(PlayerController.self) private var player
    @Environment(\.displayScale) private var scale
    let viewport: Viewport
    let cuts: [CMTime]
    @State private var frames: [Int: CGImage] = [:]
    @State private var width: CGFloat = 0

    private static let tileWidth: CGFloat = 72
    private static let gap: CGFloat = 2

    var body: some View {
        let count = Self.tileCount(width)
        HStack(spacing: Self.gap) {
            ForEach(0..<count, id: \.self) { i in
                Group {
                    if let image = frames[i] {
                        Image(decorative: image, scale: scale).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Theme.surfaceRaised
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            }
        }
        .clipShape(.rect(cornerRadius: 4))
        .overlay { cutLines }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
        .task(id: StripKey(url: player.source?.url, width: Int(width), viewport: viewport)) { await load() }
        .allowsHitTesting(false)
    }

    private var cutLines: some View {
        Canvas { context, size in
            for cut in cuts {
                let x = viewport.x(for: cut, width: size.width)
                guard x >= 0, x <= size.width else { continue }
                context.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: size.height)),
                             with: .color(Theme.sceneCut))
            }
        }
    }

    private static func tileCount(_ width: CGFloat) -> Int {
        max(1, Int(((width + gap) / (tileWidth + gap)).rounded(.up)))
    }

    private func load() async {
        frames = [:]
        guard let url = player.source?.url, width > 0, viewport.length.seconds > 0 else { return }
        let n = Self.tileCount(width)
        let times = (0..<n).map { i in
            viewport.time(atX: (CGFloat(i) + 0.5) / CGFloat(n) * width, width: width)
        }
        // 16:9 at the strip height; tiles crop it. Only the pixels we draw.
        let size = CGSize(width: 114 * scale, height: 64 * scale)
        await AppThumbnails.shared.filmstrip(url: url, times: times, size: size) { i, image in
            frames[i] = image
        }
    }
}

private struct StripKey: Equatable {
    let url: URL?
    let width: Int
    let viewport: Viewport
}

/// Audio peaks as 2 pt bars every 4 pt, in an inset well.
/// The highlight score along the bottom of the filmstrip: brighter is more worth clipping.
private struct HeatStrip: View {
    let viewport: Viewport
    let heat: [Float]

    var body: some View {
        Canvas { context, size in
            let total = viewport.duration.seconds
            guard total > 0, !heat.isEmpty else { return }
            let startFraction = viewport.start.seconds / total
            let lengthFraction = viewport.length.seconds / total
            let top = heat.max() ?? 0
            guard top > 0 else { return }
            var x: CGFloat = 0
            while x < size.width {
                let f0 = startFraction + lengthFraction * Double(x / size.width)
                let f1 = startFraction + lengthFraction * Double((x + 3) / size.width)
                let i0 = min(heat.count - 1, max(0, Int(f0 * Double(heat.count))))
                let i1 = min(heat.count - 1, max(i0, Int(f1 * Double(heat.count))))
                let level = Double((heat[i0...i1].max() ?? 0) / top)
                if level > 0.2 {
                    context.fill(Path(CGRect(x: x, y: 0, width: 3, height: size.height)),
                                 with: .color(Theme.heat.opacity(level * level)))
                }
                x += 3
            }
        }
        .allowsHitTesting(false)
        .help("Highlights: brighter is more worth clipping. AI ▸ Find Highlights makes clips of the best.")
    }
}

private struct WaveformLane: View {
    let viewport: Viewport
    let peaks: [Float]

    var body: some View {
        Canvas { context, size in
            let total = viewport.duration.seconds
            guard total > 0, !peaks.isEmpty else { return }
            let startFraction = viewport.start.seconds / total
            let lengthFraction = viewport.length.seconds / total
            let mid = size.height / 2
            var x: CGFloat = 2
            while x < size.width {
                let f0 = startFraction + lengthFraction * Double((x - 2) / size.width)
                let f1 = startFraction + lengthFraction * Double((x + 2) / size.width)
                let i0 = min(peaks.count - 1, max(0, Int(f0 * Double(peaks.count))))
                let i1 = min(peaks.count - 1, max(i0, Int(f1 * Double(peaks.count))))
                let level = CGFloat(peaks[i0...i1].max() ?? 0)
                let h = max(2, level * (size.height - 8))
                context.fill(Path(roundedRect: CGRect(x: x - 1, y: mid - h / 2, width: 2, height: h), cornerRadius: 1),
                             with: .color(Theme.textTertiary.opacity(0.55)))
                x += 4
            }
        }
        .background(Theme.surfaceInset, in: .rect(cornerRadius: 8))
        .allowsHitTesting(false)
    }
}

// MARK: - Selection and playhead (60 Hz leaf views)

/// Dimming outside the marks, the amber selection, draggable handles, and the IN/OUT flags.
private struct RangeOverlay: View {
    @Environment(PlayerController.self) private var player
    let viewport: Viewport
    let layout: ScrubberLayout
    let snap: (CMTime, CGFloat) -> CMTime

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            if player.inPoint != nil || player.outPoint != nil {
                let range = player.markedRange
                let x0 = viewport.x(for: range.start, width: width)
                let x1 = max(x0 + 2, viewport.x(for: range.end, width: width))
                let laneTop = layout.stripY, laneHeight = layout.laneBottom - layout.stripY

                ZStack(alignment: .topLeading) {
                    Group {
                        Theme.dim
                            .frame(width: max(0, x0), height: laneHeight)
                            .offset(y: laneTop)
                        Theme.dim
                            .frame(width: max(0, width - x1), height: laneHeight)
                            .offset(x: x1, y: laneTop)
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Theme.selection.opacity(0.08))
                            .strokeBorder(Theme.selection, lineWidth: 2)
                            .shadow(color: Theme.selection.opacity(0.35), radius: 7)
                            .frame(width: x1 - x0, height: laneHeight + 4)
                            .offset(x: x0, y: laneTop - 2)

                        Flag(label: "IN", time: range.start, fps: player.fps)
                            .offset(x: x0 - 6, y: layout.flagsY)
                        Flag(label: "OUT", time: range.end, fps: player.fps)
                            .frame(width: max(0, x1 + 6), alignment: .trailing)
                            .offset(y: layout.flagsY)
                        if x1 - x0 > 220 {
                            DurationChip(duration: range.duration)
                                .frame(width: max(0, x0 + x1), alignment: .center)
                                .offset(y: layout.flagsY - 1)
                        }
                    }
                    .allowsHitTesting(false)

                    Handle()
                        .frame(height: laneHeight + 4)
                        .offset(x: x0 - 6, y: laneTop - 2)
                        .gesture(handleDrag(width: width, isIn: true))
                    Handle()
                        .frame(height: laneHeight + 4)
                        .offset(x: x1 - 6, y: laneTop - 2)
                        .gesture(handleDrag(width: width, isIn: false))
                }
            }
        }
    }

    /// Dragging a handle moves that mark and shows the frame under it; release lands exact.
    private func handleDrag(width: CGFloat, isIn: Bool) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(ScrubberLayout.space))
            .onChanged { value in player.scrub(to: move(isIn: isIn, toX: value.location.x, width: width)) }
            .onEnded { value in player.seekExact(move(isIn: isIn, toX: value.location.x, width: width)) }
    }

    private func move(isIn: Bool, toX x: CGFloat, width: CGFloat) -> CMTime {
        let frame = player.frameDuration
        var t = snap(viewport.time(atX: x, width: width), width)
        if isIn {
            if let out = player.outPoint { t = min(t, out - frame) }
            t = max(.zero, t)
            player.inPoint = t
        } else {
            let range = player.markedRange
            t = min(max(t, range.start + frame), player.duration)
            // Fix the In too, so it stops following "last 10 seconds" once Out moves.
            if player.inPoint == nil { player.inPoint = range.start }
            player.outPoint = t
        }
        return t
    }
}

private struct Handle: View {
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
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Theme.topHighlight(0.5, depth: 0.1))
            }
            .shadow(color: Theme.dropShadow, radius: 3, y: 2)
            .frame(width: 12)
            .scaleEffect(x: hovering ? 1.15 : 1, y: 1)
            .contentShape(.rect)
            .pointerStyle(.columnResize)
            .onHover { hovering = $0 }
            .animation(.snappy(duration: 0.15), value: hovering)
    }
}

private struct Flag: View {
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

private struct DurationChip: View {
    let duration: CMTime

    var body: some View {
        Text(Timecode.seconds(duration))
            .font(Theme.monoSmall)
            .foregroundStyle(Theme.selection)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Theme.surfaceRaised, in: .capsule)
            .overlay(Capsule().strokeBorder(Theme.selection.opacity(0.5)))
            .fixedSize()
    }
}

/// White line with a cyan glow and a pin on top.
private struct Playhead: View {
    @Environment(PlayerController.self) private var player
    let viewport: Viewport
    let layout: ScrubberLayout

    var body: some View {
        GeometryReader { geo in
            let x = viewport.x(for: player.currentTime, width: geo.size.width)
            let height = layout.laneBottom + 4
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Theme.playheadGlow)
                    .frame(width: 6, height: height - 8)
                    .blur(radius: 3)
                    .offset(y: 8)
                RoundedRectangle(cornerRadius: 1)
                    .fill(Theme.playhead)
                    .frame(width: 2, height: height - 10)
                    .offset(y: 10)
                PlayheadCap()
                    .fill(Theme.playhead)
                    .frame(width: 14, height: 16)
                    .shadow(color: Theme.accentEnd.opacity(0.6), radius: 4)
            }
            .frame(width: 14)
            .offset(x: x - 7)
            .opacity(x < -7 || x > geo.size.width + 7 ? 0 : 1)
        }
        .allowsHitTesting(false)
    }
}

/// A rounded tab that points down into the line.
private struct PlayheadCap: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let body = rect.height * 0.62
        p.addRoundedRect(in: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: body),
                         cornerSize: CGSize(width: 3, height: 3))
        p.move(to: CGPoint(x: rect.minX + 2, y: body - 0.5))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - 2, y: body - 0.5))
        p.closeSubpath()
        return p
    }
}

/// Invisible: watches the playhead and asks to page the zoomed window when it leaves.
private struct PlayheadFollower: View {
    @Environment(PlayerController.self) private var player
    let viewport: Viewport
    let page: (CMTime) -> Void

    var body: some View {
        Color.clear
            .onChange(of: player.currentTime) { _, t in
                guard viewport.isZoomed, t < viewport.start || t > viewport.end else { return }
                page(t)
            }
    }
}

/// "Selection 00:01:02:12 → 00:01:17:05 14.8s" in the header. Both times can be typed
/// over to set the marks exactly; with no marks yet they are empty fields.
private struct SelectionInfo: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        if player.source != nil {
            let marked = player.inPoint != nil || player.outPoint != nil
            let range = player.markedRange
            let fps = player.fps
            HStack(spacing: 4) {
                Text("Selection").font(Theme.caption).foregroundStyle(Theme.selection).padding(.trailing, 4)
                TimecodeField(time: marked ? range.start : nil, placeholder: "In",
                              format: { Timecode.editable($0, fps: fps) },
                              parse: { Timecode.parse($0, fps: fps) },
                              commit: { player.setIn($0) })
                Text("→").font(Theme.timecodeFont).foregroundStyle(Theme.textTertiary)
                TimecodeField(time: marked ? range.end : nil, placeholder: "Out",
                              format: { Timecode.editable($0, fps: fps) },
                              parse: { Timecode.parse($0, fps: fps) },
                              commit: { player.setOut($0) })
                if marked {
                    Text(Timecode.seconds(range.duration)).font(Theme.timecodeFont).foregroundStyle(Theme.selection)
                        .padding(.leading, 4)
                }
            }
            .monospacedDigit()
            .lineLimit(1)
            .padding(.horizontal, 6)
            .frame(height: 26)
            .background(Theme.selection.opacity(marked ? 0.1 : 0.04), in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.selection.opacity(marked ? 0.35 : 0.18)))
            .fixedSize()
            .transition(.opacity)
        }
    }
}

// MARK: - Overview

/// The whole file at a glance: every clip, and the zoomed window. Click or drag to move the window.
private struct OverviewBar: View {
    @Environment(PlayerController.self) private var player
    @Environment(ClipStore.self) private var store
    let viewport: Viewport
    let moveTo: (CMTime) -> Void

    var body: some View {
        let whole = Viewport(duration: player.duration, zoom: 1, start: .zero)
        // Read outside the Canvas renderer so Observation tracks them.
        let url = player.source?.url
        let clips = store.clips.filter { $0.source.url == url }
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                Canvas { context, size in
                    for clip in clips {
                        let x0 = whole.x(for: clip.inPoint, width: size.width)
                        let x1 = whole.x(for: clip.outPoint, width: size.width)
                        let rect = CGRect(x: x0, y: 3, width: max(3, x1 - x0), height: 4)
                        context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(Theme.clipColor(for: clip)))
                    }
                }
                if viewport.isZoomed {
                    let x0 = whole.x(for: viewport.start, width: width)
                    let x1 = whole.x(for: viewport.end, width: width)
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Theme.viewportFill)
                        .strokeBorder(Theme.viewportStroke)
                        .frame(width: max(8, x1 - x0))
                        .offset(x: x0)
                }
            }
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { moveTo(whole.time(atX: $0.location.x, width: width)) },
                including: viewport.isZoomed ? .all : .none
            )
        }
        .frame(height: 10)
        .background(Theme.surfaceInset, in: .rect(cornerRadius: 5))
        .opacity(player.source == nil ? 0.3 : 1)
    }
}

// MARK: - Bits

/// A horseshoe magnet: the snapping toggle.
private struct MagnetIcon: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let lw = w * 0.2
            Path { p in
                p.move(to: CGPoint(x: lw / 2 + w * 0.08, y: h * 0.1))
                p.addLine(to: CGPoint(x: lw / 2 + w * 0.08, y: h * 0.55))
                p.addArc(center: CGPoint(x: w / 2, y: h * 0.55), radius: w / 2 - lw / 2 - w * 0.08,
                         startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
                p.addLine(to: CGPoint(x: w - lw / 2 - w * 0.08, y: h * 0.1))
            }
            .stroke(.foreground, style: StrokeStyle(lineWidth: lw, lineCap: .butt))
        }
    }
}

extension Theme {
    /// A stable color per clip (from its id), so markers don't reshuffle when clips are added.
    static func clipColor(for clip: Clip) -> Color {
        clipColors[Int(clip.id.uuid.0) % clipColors.count]
    }
}

/// Scene detection state for the Detect scenes button. A main-actor class so the
/// detector's progress callback can update it.
@MainActor
@Observable
final class SceneScan {
    private(set) var cuts: [CMTime] = []
    /// 0...1 while detecting.
    private(set) var progress: Double?
    /// The file the cuts belong to; nil until a scan finishes.
    private(set) var found: URL?
    @ObservationIgnored private var task: Task<Void, Never>?

    func toggle(url: URL?) {
        if task != nil { reset(); return }
        guard let url else { return }
        progress = 0
        task = Task {
            let cuts = await AppSceneDetector.shared.cuts(url: url) { p in
                Task { @MainActor in if self.task != nil { self.progress = p } }
            }
            guard !Task.isCancelled else { return }
            self.cuts = cuts
            self.found = url
            self.progress = nil
            self.task = nil
        }
    }

    func reset() {
        task?.cancel()
        task = nil
        progress = nil
        cuts = []
        found = nil
    }
}

/// One shared instance of each media actor for the whole app.
enum AppThumbnails { static let shared = Thumbnails() }
enum AppWaveform { static let shared = Waveform() }
enum AppSceneDetector { static let shared = SceneDetector() }
