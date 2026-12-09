import Observation
import RewindCore
import SwiftUI

/// Window-level UI state that a menu command needs to reach.
@MainActor
@Observable
final class AppUI {
    var showLivePicker = false
    /// The editor shows the live buffer (true) or the open file. Recording carries on either way.
    var showLive = true
}

/// Title bar, while recording but looking at a file or clip: the way back to live.
struct BackToLiveButton: View {
    @Environment(LiveController.self) private var live
    @Environment(AppUI.self) private var ui

    var body: some View {
        if live.isActive && !ui.showLive {
            Button {
                ui.showLive = true
                live.goLive()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(Theme.live)
                    Text(live.isRecording ? "Back to Live" : "Back to Buffer")
                    if live.isRecording { Text("⇧L").foregroundStyle(Theme.textPrimary.opacity(0.7)) }
                }
            }
            .buttonStyle(RMButtonStyle())
            .help("Show the live buffer again")
            .transition(.scale(scale: 0.8).combined(with: .opacity))
        }
    }
}

/// Title bar: "Go Live" opens the source picker; while recording it is the Stop button.
struct LiveButton: View {
    @Environment(LiveController.self) private var live
    @Environment(AppUI.self) private var ui

    var body: some View {
        @Bindable var ui = ui
        if live.isRecording {
            Button { Task { await live.stop() } } label: {
                HStack(spacing: 7) {
                    RecordingDot()
                    Text("Recording")
                    Text("⌥⌘R").foregroundStyle(Theme.textPrimary.opacity(0.7))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Stop Recording")
            }
            .buttonStyle(RMButtonStyle())
            .help("Stop recording. The buffer stays so you can still clip from it")
        } else {
            Button { ui.showLivePicker.toggle() } label: {
                HStack(spacing: 7) {
                    Circle().fill(Theme.live).frame(width: 8, height: 8).shadow(color: Theme.liveGlow, radius: 4)
                    Text("Go Live")
                    Text("⌥⌘R").foregroundStyle(Theme.textPrimary.opacity(0.7))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Go Live")
            }
            .buttonStyle(RMButtonStyle())
            .help("Record a screen, camera or capture card, and rewind while it records")
            .popover(isPresented: $ui.showLivePicker, arrowEdge: .bottom) { LiveSourcePicker() }
        }
    }
}

private struct RecordingDot: View {
    @State private var pulse = false

    var body: some View {
        Circle()
            .fill(Theme.live)
            .frame(width: 8, height: 8)
            .shadow(color: Theme.liveGlow, radius: pulse ? 6 : 2)
            .opacity(pulse ? 0.55 : 1)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true }
            }
    }
}

/// Pick what to record, what to hear, and how far back to keep.
struct LiveSourcePicker: View {
    @Environment(LiveController.self) private var live
    @Environment(AppUI.self) private var ui
    @AppStorage("liveBufferMinutes") private var bufferMinutes = 10
    @AppStorage("liveSystemAudio") private var systemAudio = true
    @State private var displays: [LiveSourceOption] = []
    @State private var cameras: [LiveSourceOption] = []
    @State private var microphones: [AudioInputOption] = []
    @State private var selected: LiveSourceOption?
    @State private var microphone: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Go live").font(Theme.headline).foregroundStyle(Theme.textPrimary)
                Text("Records into a rolling buffer. Scrub back, mark In and Out and clip any moment while it keeps recording.")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            section("Screens", displays, symbol: "display")
            section("Cameras and capture devices", cameras, symbol: "web.camera")

            Theme.stroke.frame(height: 1)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    label("Audio")
                    if selected?.kind == .camera {
                        Picker("Audio", selection: $microphone) {
                            Text("No audio").tag(String?.none)
                            ForEach(microphones) { Text($0.name).tag(Optional($0.uniqueID)) }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 220)
                    } else {
                        Toggle("Record what the Mac plays", isOn: $systemAudio)
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .tint(Theme.accent)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                GridRow {
                    label("Keep")
                    Picker("Keep", selection: $bufferMinutes) {
                        ForEach(LiveBufferLength.choices, id: \.self) { Text("Last " + LiveBufferLength.label($0)).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 300)
                }
            }

            HStack {
                if live.phase == .stopped {
                    Text("Starting replaces the buffer you stopped.")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
                Spacer()
                Button { start() } label: {
                    HStack(spacing: 6) {
                        Circle().fill(Theme.textPrimary).frame(width: 8, height: 8)
                        Text("Start recording")
                    }
                }
                .buttonStyle(RMButtonStyle(kind: .primary))
                .keyboardShortcut(.defaultAction)
                .disabled(selected == nil)
            }
        }
        .padding(Theme.spacing)
        .frame(width: 400)
        .onAppear(perform: reload)
    }

    @ViewBuilder
    private func section(_ title: String, _ options: [LiveSourceOption], symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            label(title)
            if options.isEmpty {
                Text("None found").font(Theme.caption).foregroundStyle(Theme.textTertiary).padding(.vertical, 4)
            }
            ForEach(options) { option in
                let isSelected = selected == option
                Button { select(option) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: symbol)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(isSelected ? Theme.accentEnd : Theme.textSecondary)
                            .frame(width: 20)
                        Text(option.name).font(Theme.body).foregroundStyle(Theme.textPrimary).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(option.detail).font(Theme.monoSmall).foregroundStyle(Theme.textTertiary)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background {
                        let shape = RoundedRectangle(cornerRadius: Theme.smallRadius)
                        if isSelected {
                            shape.fill(Theme.rowSelectedFill).overlay(shape.strokeBorder(Theme.rowSelectedStroke))
                        } else {
                            shape.fill(Theme.wellFill)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(Theme.sectionLabel)
            .tracking(0.8)
            .textCase(.uppercase)
            .foregroundStyle(Theme.textTertiary)
    }

    private func reload() {
        displays = LiveSources.displays()
        cameras = LiveSources.cameras()
        microphones = LiveSources.microphones()
        if selected == nil, let first = displays.first ?? cameras.first { select(first) }
    }

    private func select(_ option: LiveSourceOption) {
        selected = option
        if option.kind == .camera { microphone = LiveSources.defaultAudio(for: option, in: microphones) }
    }

    private func start() {
        guard let selected else { return }
        ui.showLivePicker = false
        let camera = selected.kind == .camera
        let audio = camera ? microphone : nil
        let system = !camera && systemAudio
        let keep = LiveBufferLength.time(bufferMinutes)
        Task { await live.start(selected.source, name: selected.name, audioDeviceID: audio, systemAudio: system, keep: keep) }
    }
}
