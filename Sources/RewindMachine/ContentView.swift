import RewindCore
import RewindIndex
import SwiftUI
import UniformTypeIdentifiers

/// The window: title bar, clip sidebar, editor (stage, transport, timeline), status bar.
struct ContentView: View {
    @Environment(PlayerController.self) private var player
    @Environment(ExportQueue.self) private var exports
    @Environment(LiveController.self) private var live
    @Environment(AppUI.self) private var ui
    @Environment(IndexController.self) private var index
    @State private var importing = false
    @State private var selection: Set<Clip.ID> = []
    @State private var dropTargeted = false
    @AppStorage("showSidebar") private var showSidebar = true
    @AppStorage("sidebarWidth") private var sidebarWidth = 320.0

    var body: some View {
        VStack(spacing: 0) {
            TitleBar(showSidebar: $showSidebar) { importing = true }
            HStack(spacing: 0) {
                if showSidebar {
                    ClipSidebar(selection: $selection)
                        .frame(width: sidebarWidth)
                        .transition(.move(edge: .leading))
                    SidebarDivider(width: $sidebarWidth)
                }
                editor
            }
            .frame(maxHeight: .infinity)
            StatusBar()
        }
        .background(Theme.background)
        .ignoresSafeArea(.container, edges: .top)
        .background(WindowChrome())
        .fileImporter(isPresented: $importing, allowedContentTypes: [.movie, .video]) { result in
            if case .success(let url) = result { open(url) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            open(url)
            return true
        } isTargeted: { targeted in
            withAnimation(.easeOut(duration: 0.18)) { dropTargeted = targeted }
        }
        .alert("Export failed", isPresented: .constant(exports.lastError != nil)) {
            Button("OK") { exports.lastError = nil }
        } message: { Text(exports.lastError ?? "") }
        .alert("Live", isPresented: .constant(live.lastError != nil)) {
            Button("OK") { live.lastError = nil }
        } message: { Text(live.lastError ?? "") }
        // Opening a file or a clip while live switches the editor to it; recording carries on.
        .onChange(of: player.source?.url) { if player.source != nil { ui.showLive = false } }
        // The index follows the open file: a saved one loads at once.
        .onChange(of: player.source?.url, initial: true) { index.open(player.source?.resolve()) }
        .onChange(of: player.previewedClipID) { if player.previewedClipID != nil { ui.showLive = false } }
        .onChange(of: live.phase) { old, new in if old == .idle, new != .idle { ui.showLive = true } }
        .onChange(of: ui.showLive) {
            if ui.showLive { player.player.pause() } else { live.player.pause() }
        }
    }

    private var editor: some View {
        VStack(spacing: Theme.gap) {
            if live.isActive && ui.showLive {
                LiveStage()
                LiveTransportBar()
                LiveTimeline()
            } else {
                Stage(dropTargeted: dropTargeted)
                TransportBar()
                TimelineView()
            }
        }
        .padding(Theme.spacing)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            if ui.showAsk {
                AskBar()
                    .padding(.top, Theme.spacing * 2)
                    .padding(.horizontal, Theme.spacing * 2)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: ui.showAsk)
    }

    private func open(_ url: URL) {
        Task { try? await player.load(url) }
    }
}

/// The video well. Shows the empty state with no file, and lights up while a file is dragged over.
private struct Stage: View {
    @Environment(PlayerController.self) private var player
    @Environment(ClipStore.self) private var store
    let dropTargeted: Bool

    /// The previewed clip's layers, so titles and captions show while it plays.
    private var overlay: LayerOverlay? {
        guard let clip = player.previewedClip(in: store), !clip.layers.isEmpty else { return nil }
        return LayerOverlay(layers: clip.layers, inPoint: clip.inPoint, duration: clip.duration, theme: clip.theme)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radius)
        ZStack {
            Theme.surfaceInset
            PlayerView(player: player.player, overlay: overlay)
                .opacity(player.source == nil ? 0 : 1)
            if player.source == nil || dropTargeted {
                StageEmptyState(dropTargeted: dropTargeted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background {
                        if dropTargeted {
                            // Violet wash from the edges inward, like the Figma drag-over frame.
                            shape.fill(Theme.accent.opacity(player.source == nil ? 0.10 : 0.35))
                            shape.strokeBorder(Theme.accent.opacity(0.35), lineWidth: 24).blur(radius: 24)
                        }
                    }
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .topLeading) { if player.source != nil { LoopBadge().padding(14) } }
        .overlay(alignment: .topTrailing) {
            if player.source != nil {
                Tag(label: "\(Int(player.fps.rounded())) fps").padding(14)
            }
        }
        .clipShape(shape)
        .overlay {
            if dropTargeted {
                shape.strokeBorder(Theme.brandGradient, lineWidth: 2)
                    .shadow(color: Theme.accent.opacity(0.6), radius: 12)
            } else {
                shape.strokeBorder(Theme.stroke)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct StageEmptyState: View {
    let dropTargeted: Bool

    var body: some View {
        VStack(spacing: 10) {
            glyph.padding(.bottom, 6)
            Text(dropTargeted ? "Drop to open" : "Drop a video to start clipping")
                .font(Theme.headline)
                .tracking(-0.15)
                .foregroundStyle(Theme.textPrimary)
            Text(dropTargeted ? "Release to load it and start clipping" : "or press ⌘O")
                .font(Theme.body)
                .foregroundStyle(Theme.textTertiary)
        }
    }

    /// A ring when idle; it squares up into a button-like tile while a file hovers.
    private var glyph: some View {
        let radius: CGFloat = dropTargeted ? 22 : 44
        let shape = RoundedRectangle(cornerRadius: radius)
        return shape
            .fill(Theme.accent.opacity(dropTargeted ? 0.22 : 0.08))
            .strokeBorder(Theme.brandGradient, lineWidth: 1.5)
            .frame(width: 88, height: 88)
            .shadow(color: Theme.accent.opacity(0.45), radius: 20)
            .overlay {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(Theme.brandGradient)
            }
            .scaleEffect(dropTargeted ? 0.9 : 1)
            .animation(.spring(duration: 0.3, bounce: 0.3), value: dropTargeted)
    }
}

/// Top-left of the stage while the selection loops.
private struct LoopBadge: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        if player.isLooping {
            HStack(spacing: 6) {
                Circle().fill(Theme.selection).frame(width: 7, height: 7)
                Text(player.previewedClipID == nil ? "Looping selection" : "Previewing clip · Loop")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textPrimary)
            }
            .padding(.leading, 9)
            .padding(.trailing, 11)
            .frame(height: 24)
            .background(Theme.pillFill, in: .capsule)
            .overlay(Capsule().strokeBorder(Theme.hairlineLight))
            .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .leading)))
        }
    }
}

/// The sidebar's trailing hairline, with a wider invisible grip for resizing (240 to 380 pt).
private struct SidebarDivider: View {
    @Binding var width: Double
    @State private var start: Double?

    var body: some View {
        Theme.stroke
            .frame(width: 1)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(.rect)
                    .pointerStyle(.columnResize)
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let base = start ?? width
                                start = base
                                width = min(max(base + value.translation.width, Theme.sidebarWidth.lowerBound),
                                            Theme.sidebarWidth.upperBound)
                            }
                            .onEnded { _ in start = nil }
                    )
            }
    }
}
