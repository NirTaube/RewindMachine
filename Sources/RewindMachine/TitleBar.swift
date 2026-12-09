import AppKit
import RewindCore
import SwiftUI

/// The custom 52 pt title bar: brand, the open document, and the window's actions.
/// The traffic lights are the real ones; `WindowChrome` makes room for them.
struct TitleBar: View {
    @Environment(PlayerController.self) private var player
    @Environment(ExportQueue.self) private var exports
    @Environment(SelfUpdater.self) private var updater
    @Binding var showSidebar: Bool
    let openVideo: () -> Void
    @State private var showShortcuts = false

    var body: some View {
        HStack(spacing: Theme.gap) {
            brand
            Spacer(minLength: Theme.gap)
            if let source = player.source { DocumentPill(source: source) }
            Spacer(minLength: Theme.gap)

            if updater.isVisible {
                UpdateButton().transition(.scale(scale: 0.8).combined(with: .opacity))
            }
            Button("Keyboard Shortcuts", systemImage: "keyboard") { showShortcuts.toggle() }
                .buttonStyle(IconButtonStyle(isOn: showShortcuts))
                .help("Keyboard shortcuts")
                .popover(isPresented: $showShortcuts, arrowEdge: .bottom) { ShortcutsList() }
            Button("Toggle Sidebar", systemImage: "sidebar.left") {
                withAnimation(.snappy(duration: 0.25)) { showSidebar.toggle() }
            }
            .buttonStyle(IconButtonStyle(isOn: !showSidebar))
            .help(showSidebar ? "Hide clips" : "Show clips")
            BackToLiveButton()
            LiveButton()
            Button(action: openVideo) {
                ButtonLabel(title: "Open Video", systemImage: "film", key: "⌘O")
            }
            .buttonStyle(RMButtonStyle())
            ExportModePicker(mode: Bindable(exports).mode)
        }
        .animation(.snappy(duration: 0.25), value: updater.isVisible)
        // The traffic lights sit in the first ~78 pt.
        .padding(.leading, 86)
        .padding(.trailing, 14)
        .frame(height: Theme.titleBarHeight)
        .background {
            Theme.titleBarFill
                .gesture(WindowDragGesture())
                .allowsWindowActivationEvents(true)
        }
        .overlay(alignment: .bottom) { Theme.stroke.frame(height: 1) }
    }

    private var brand: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 7)
                .fill(Theme.brandGradient)
                .frame(width: 24, height: 24)
                .overlay {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Theme.textPrimary)
                }
                .accentGlow(cornerRadius: 7)
            Text("Rewind Machine")
                .font(Theme.title)
                .foregroundStyle(Theme.textPrimary)
        }
        .fixedSize()
    }
}

/// Filename and basic facts about the open video.
private struct DocumentPill: View {
    @Environment(PlayerController.self) private var player
    let source: SourceRef

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "film")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
            Text(source.url.lastPathComponent)
                .font(Theme.caption)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Text("\(Int(player.fps.rounded())) fps · \(Timecode.duration(player.duration))")
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(Theme.surfaceInset.opacity(0.6), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.stroke))
        .frame(maxWidth: 360)
    }
}

/// The keyboard map from PLAN.md §4, shown from the title bar.
private struct ShortcutsList: View {
    private let rows: [(String, String)] = [
        ("Space", "Play / pause"),
        ("J  K  L", "Reverse, stop, forward (repeat for 2×, 4×, 8×)"),
        ("←  →", "Previous / next frame"),
        ("R", "Rewind 5 s and keep playing"),
        ("I  O", "Mark in / out"),
        ("⇧ click", "Select on the timeline, from the playhead or the nearer mark"),
        ("⇧I  ⇧O", "Go to in / out"),
        ("/", "Play the marked range"),
        ("X", "Clear marks"),
        ("C", "Clip it (marks, or the last 10 s)"),
        ("U", "Update the open clip to the marks"),
        ("⌘E", "Clip and export"),
        ("⌘O", "Open video"),
        ("⌥⌘R", "Go live / stop recording"),
        ("⇧L", "Jump back to live"),
        ("⌫", "Delete selected clips"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Keyboard")
                .font(Theme.sectionLabel)
                .tracking(0.8)
                .textCase(.uppercase)
                .foregroundStyle(Theme.textTertiary)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                ForEach(rows.indices, id: \.self) { i in
                    let (key, action) = rows[i]
                    GridRow {
                        Text(key)
                            .font(Theme.timecodeFont)
                            .foregroundStyle(Theme.textPrimary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.surfaceRaised, in: .rect(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.strokeStrong))
                        Text(action)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
            }
        }
        .padding(Theme.spacing)
    }
}

/// Configures the hosting window so the SwiftUI title bar can replace the system one:
/// full-size content, transparent title bar, and an empty unified toolbar, which makes the
/// title bar 52 pt tall and centers the traffic lights in it.
struct WindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> ChromeView { ChromeView() }
    func updateNSView(_ view: ChromeView, context: Context) {}

    final class ChromeView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.titlebarSeparatorStyle = .none
            if window.toolbar == nil {
                window.toolbar = NSToolbar(identifier: "RewindMachine.chrome")
            }
            window.toolbarStyle = .unified
            window.backgroundColor = NSColor(Theme.background)
        }
    }
}
