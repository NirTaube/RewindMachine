import RewindCore
import SwiftUI

/// The transport in live mode: same capsule as `TransportBar`, with Go Live in the
/// middle and Stop (then Close) on the right.
struct LiveTransportBar: View {
    @Environment(LiveController.self) private var live
    @State private var confirmClose = false

    var body: some View {
        HStack(spacing: 6) {
            LiveTimecode()
            Spacer(minLength: Theme.gap)
            controls.disabled(live.phase == .starting || (live.ring.isEmpty && !live.isRecording))
            Spacer(minLength: Theme.gap)
            ViewThatFits(in: .horizontal) {
                trim(compact: false)
                trim(compact: true)
            }
        }
        .padding(.leading, Theme.spacing)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .frame(height: 60)
        .background(Theme.transportFill, in: .rect(cornerRadius: Theme.radius))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.stroke))
        .glassHighlight(cornerRadius: Theme.radius)
        .confirmationDialog("Close the live buffer?", isPresented: $confirmClose) {
            Button("Discard Buffer", role: .destructive) { live.discard() }
        } message: {
            Text("Anything you didn't clip is deleted. Clips you saved stay in the sidebar.")
        }
    }

    private var controls: some View {
        HStack(spacing: 4) {
            Button("Rewind 5 Seconds", systemImage: "arrow.counterclockwise") { live.rewind() }
                .buttonStyle(IconButtonStyle())
                .help("Back 5 seconds and keep playing (R)")
            Button("Previous Frame", systemImage: "backward.frame.fill") { live.step(-1) }
                .buttonStyle(IconButtonStyle())
                .help("Previous frame (←)")
            Button(live.isPlaying ? "Pause" : "Play",
                   systemImage: live.isPlaying ? "pause.fill" : "play.fill") { live.togglePlay() }
                .buttonStyle(IconButtonStyle(kind: .accent, size: 42, round: true))
                .contentTransition(.symbolEffect(.replace))
                .help(live.isAtLive ? "Pause on this moment; recording continues (Space)" : "Play / pause (Space)")
            Button("Next Frame", systemImage: "forward.frame.fill") { live.step(1) }
                .buttonStyle(IconButtonStyle())
                .disabled(live.isAtLive)
                .help("Next frame (→)")
            GoLiveButton()
        }
    }

    private func trim(compact: Bool) -> some View {
        HStack(spacing: 6) {
            Group {
                Button { live.markIn() } label: {
                    ButtonLabel(title: "In", systemImage: "arrow.right.to.line", key: "I", compact: compact)
                }
                .help("Mark in (I)")
                Button { live.markOut() } label: {
                    ButtonLabel(title: "Out", systemImage: "arrow.left.to.line", key: "O", compact: compact)
                }
                .help("Mark out (O)")
            }
            .buttonStyle(RMButtonStyle())
            .disabled(!live.isRecording && live.ring.isEmpty)

            LiveClipItButton(compact: compact)

            Theme.strokeStrong.frame(width: 1, height: 20).padding(.horizontal, 1)

            if live.isRecording || live.phase == .starting {
                Button { Task { await live.stop() } } label: {
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2).fill(Theme.live).frame(width: 10, height: 10)
                        if !compact { Text("Stop") }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Stop Recording")
                }
                .buttonStyle(RMButtonStyle())
                .help("Stop recording. The buffer stays, so you can still clip from it (⌥⌘R)")
            } else {
                Button { confirmClose = true } label: {
                    ButtonLabel(title: "Close", systemImage: "xmark", compact: compact)
                }
                .buttonStyle(RMButtonStyle())
                .help("Discard the buffer and go back to clipping files")
            }
        }
    }
}

/// Lit red at live; a quiet button that brings you back when behind.
private struct GoLiveButton: View {
    @Environment(LiveController.self) private var live

    var body: some View {
        let atLive = live.isAtLive && live.isRecording
        Button { live.goLive() } label: {
            HStack(spacing: 5) {
                Circle().fill(atLive ? Theme.textPrimary : Theme.live).frame(width: 6, height: 6)
                Text("LIVE").font(Theme.caption).fontWeight(.bold).tracking(0.6)
            }
            .foregroundStyle(atLive ? Theme.textPrimary : Theme.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background {
                if atLive {
                    Capsule().fill(Theme.live).shadow(color: Theme.liveGlow, radius: 8)
                } else {
                    Capsule().strokeBorder(Theme.strokeStrong)
                }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .padding(.leading, 6)
        .disabled(!live.isRecording)
        .opacity(live.isRecording ? 1 : 0.35)
        .help(atLive ? "Watching live" : "Jump to live (⇧L)")
        .animation(.snappy(duration: 0.2), value: atLive)
    }
}

private struct LiveClipItButton: View {
    @Environment(LiveController.self) private var live
    @Environment(ClipStore.self) private var store
    @Environment(ExportQueue.self) private var exports
    var compact = false

    var body: some View {
        Button { live.makeClip(in: store, folder: ExportQueue.folder, mode: exports.mode) } label: {
            ButtonLabel(title: "Clip it", systemImage: "scissors", key: "C", compact: compact)
        }
        .buttonStyle(RMButtonStyle(kind: .primary))
        .disabled(live.clipRange == nil)
        .help("Save the marks, or the 10 seconds before the playhead, as a clip. Recording keeps going (C)")
    }
}

/// Where the playhead is in the recording, and how far behind live. A 30 Hz leaf.
private struct LiveTimecode: View {
    @Environment(LiveController.self) private var live

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(live.isActive ? Timecode.string(live.playhead, fps: live.fps) : "00:00:00")
                .font(Theme.timecodeDisplay)
                .foregroundStyle(Theme.textPrimary)
            if live.isAtLive && live.isRecording {
                Text("LIVE").font(Theme.timecodeFont).fontWeight(.bold).foregroundStyle(Theme.live)
            } else if live.isRecording {
                LagLabel()
            } else {
                Text("/ " + Timecode.string(live.playableEnd, fps: live.fps))
                    .font(Theme.timecodeFont)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
    }
}
