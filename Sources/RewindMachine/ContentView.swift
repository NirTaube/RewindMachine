import RewindCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(PlayerController.self) private var player
    @Environment(ClipStore.self) private var store
    @Environment(ExportQueue.self) private var exports
    @State private var importing = false
    @State private var selection: Set<Clip.ID> = []
    @State private var dropTargeted = false

    var body: some View {
        NavigationSplitView {
            ClipSidebar(selection: $selection)
                .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 380)
        } detail: {
            VStack(spacing: Theme.spacing) {
                stage
                if player.source != nil {
                    ScrubberView()
                    TransportBar()
                }
            }
            .padding(Theme.spacing)
            .background(Theme.background)
        }
        .toolbar {
            ToolbarItem {
                Button("Open Video", systemImage: "film.stack") { importing = true }
                    .keyboardShortcut("o", modifiers: .command)
            }
            ToolbarItem {
                Picker("Export", selection: Bindable(exports).mode) {
                    Text("Fast").tag(ExportMode.fast)
                    Text("Exact").tag(ExportMode.exact)
                }
                .pickerStyle(.segmented)
                .help("Fast copies frames with no quality loss. Exact re-encodes so the first frame is exact in every app.")
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.movie, .video]) { result in
            if case .success(let url) = result { open(url) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            open(url)
            return true
        } isTargeted: { dropTargeted = $0 }
        .alert("Export failed", isPresented: .constant(exports.lastError != nil)) {
            Button("OK") { exports.lastError = nil }
        } message: { Text(exports.lastError ?? "") }
    }

    private var stage: some View {
        ZStack {
            PlayerView(player: player.player)
            if player.source == nil { emptyState }
        }
        .clipShape(.rect(cornerRadius: Theme.radius))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.radius)
                .strokeBorder(dropTargeted ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.stroke),
                              lineWidth: dropTargeted ? 3 : 1)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "backward.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(Theme.accentGradient)
            Text("Drop a video to start clipping").font(.title3.weight(.semibold))
            Text("or press ⌘O").foregroundStyle(Theme.textSecondary)
        }
    }

    private func open(_ url: URL) {
        Task { try? await player.load(url) }
    }
}

/// Timecode, transport buttons and the big "Clip it" button.
struct TransportBar: View {
    @Environment(PlayerController.self) private var player
    @Environment(ClipStore.self) private var store

    var body: some View {
        HStack(spacing: Theme.spacing) {
            TimecodeLabel()

            Spacer()

            Button("Rewind", systemImage: "gobackward.5") { player.rewind() }
            Button("Previous frame", systemImage: "backward.frame.fill") { player.step(-1) }
            Button(player.isPlaying ? "Pause" : "Play",
                   systemImage: player.isPlaying ? "pause.fill" : "play.fill") { player.togglePlay() }
                .font(.title2)
            Button("Next frame", systemImage: "forward.frame.fill") { player.step(1) }

            Spacer()

            Button("In", systemImage: "arrow.right.to.line") { player.markIn() }
            Button("Out", systemImage: "arrow.left.to.line") { player.markOut() }
            Button {
                if let source = player.source {
                    let r = player.markedRange
                    store.add(source: source, inPoint: r.start, outPoint: r.end)
                }
            } label: {
                Label("Clip it", systemImage: "scissors").fontWeight(.semibold)
            }
            .buttonStyle(.glassProminent)
            .tint(Theme.accent)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .padding(.horizontal, Theme.spacing)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.radius))
    }
}

/// Reads currentTime, so it's its own view: the transport buttons don't redraw at 60 Hz.
private struct TimecodeLabel: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        Text(Timecode.string(player.currentTime, fps: player.fps))
            .font(Theme.timecodeFont)
            .monospacedDigit()
            .frame(minWidth: 120, alignment: .leading)
    }
}
