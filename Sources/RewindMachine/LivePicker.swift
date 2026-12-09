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
    /// The Ask bar (⌘K) over the editor.
    var showAsk = false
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

/// Pick what to record, what to hear, and how far back to keep. The device list is live:
/// a capture card appears the moment it is plugged in and goes when it is unplugged.
struct LiveSourcePicker: View {
    @Environment(LiveController.self) private var live
    @Environment(LiveDeviceMonitor.self) private var devices
    @Environment(AppUI.self) private var ui
    @AppStorage("liveBufferMinutes") private var bufferMinutes = 10
    @AppStorage("liveSystemAudio") private var systemAudio = true
    @AppStorage("liveLastSource") private var lastSourceID = ""
    @State private var selectedID: LiveSource?
    @State private var microphone: String?
    @State private var format: LiveFormat?

    private var selected: LiveSourceOption? { devices.all.first { $0.source == selectedID } }
    private var cards: [LiveSourceOption] { devices.cameras.filter { $0.kind == .captureCard } }
    private var cameras: [LiveSourceOption] { devices.cameras.filter { $0.kind == .camera } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Go live").font(Theme.headline).foregroundStyle(Theme.textPrimary)
                Text("Records into a rolling buffer. Scrub back, mark In and Out and clip any moment while it keeps recording.")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            section("Capture cards", cards, symbol: "rectangle.connected.to.line.below",
                    empty: "Plug in a capture card and it shows up here.")
            section("Cameras", cameras, symbol: "web.camera", empty: "No cameras found.")
            section("Screens", devices.displays, symbol: "display", empty: "No displays found.")

            Theme.stroke.frame(height: 1)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                if let selected, selected.isDevice, !selected.formats.isEmpty {
                    GridRow {
                        label("Format")
                        Picker("Format", selection: $format) {
                            Text("As the device sends it · \(selected.detail)").tag(LiveFormat?.none)
                            Divider()
                            ForEach(selected.formats) { Text($0.label).tag(Optional($0)) }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 260)
                    }
                }
                GridRow {
                    label("Audio")
                    if let selected, selected.isDevice {
                        Picker("Audio", selection: $microphone) {
                            Text("No audio").tag(String?.none)
                            if let own = selected.audioID {
                                Text("\(selected.name) audio").tag(Optional(own))
                                Divider()
                            }
                            ForEach(devices.microphones.filter { $0.uniqueID != selected.audioID }) {
                                Text($0.name).tag(Optional($0.uniqueID))
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 260)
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
        .frame(width: 420)
        .animation(.snappy(duration: 0.2), value: devices.cameras)
        .onAppear {
            devices.refresh()
            let last = devices.all.first { "\($0.source)" == lastSourceID }
            // A card that is plugged in wins: it is why you'd go live with one attached.
            if let option = last ?? cards.first ?? devices.all.first { select(option) }
        }
        .onChange(of: devices.justConnected) {
            // Plugged in while the picker is open: select it.
            if let id = devices.justConnected, let option = devices.cameras.first(where: { $0.source == .device(uniqueID: id) }) {
                select(option)
            }
        }
        .onChange(of: devices.all.map(\.source)) {
            // The selected device was unplugged.
            if selected == nil, let option = cards.first ?? devices.all.first { select(option) }
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ options: [LiveSourceOption], symbol: String, empty: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            label(title)
            if options.isEmpty {
                Text(empty).font(Theme.caption).foregroundStyle(Theme.textTertiary).padding(.vertical, 4)
            }
            ForEach(options) { option in
                let isSelected = selectedID == option.source
                Button { select(option) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: symbol)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(isSelected ? Theme.accentEnd : Theme.textSecondary)
                            .frame(width: 20)
                        Text(option.name).font(Theme.body).foregroundStyle(Theme.textPrimary).lineLimit(1)
                        if option.audioID != nil {
                            Image(systemName: "speaker.wave.2.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(Theme.textTertiary)
                                .help("Carries its own audio")
                        }
                        if devices.justConnected.map({ option.source == .device(uniqueID: $0) }) ?? false {
                            Tag(label: "New", color: Theme.success)
                        }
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
                .transition(.opacity.combined(with: .move(edge: .top)))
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

    private func select(_ option: LiveSourceOption) {
        selectedID = option.source
        format = nil
        if option.isDevice { microphone = LiveSources.defaultAudio(for: option) }
    }

    private func start() {
        guard let selected else { return }
        ui.showLivePicker = false
        lastSourceID = "\(selected.source)"
        let audio = selected.isDevice ? microphone : nil
        let system = !selected.isDevice && systemAudio
        let keep = LiveBufferLength.time(bufferMinutes)
        let format = selected.isDevice ? format : nil
        Task {
            await live.start(selected.source, name: selected.name, audioDeviceID: audio, systemAudio: system,
                             format: format, keep: keep)
        }
    }
}
