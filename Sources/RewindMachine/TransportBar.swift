import AppKit
import RewindCore
import SwiftUI

/// Timecode, transport, and the trim actions. Anything that reads `currentTime` is a
/// small leaf view, so the bar itself doesn't redraw at 60 Hz during playback.
struct TransportBar: View {
    @Environment(PlayerController.self) private var player
    private var hasSource: Bool { player.source != nil }

    var body: some View {
        HStack(spacing: 6) {
            TimecodeLabel()
            Spacer(minLength: Theme.gap)
            controls.disabled(!hasSource)
            Spacer(minLength: Theme.gap)
            // Narrow windows drop the button titles before anything gets clipped.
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
    }

    private var controls: some View {
        HStack(spacing: 4) {
            Button("Rewind 5 Seconds", systemImage: "arrow.counterclockwise") { player.rewind() }
                .buttonStyle(IconButtonStyle())
                .help("Rewind 5 seconds and keep playing (R)")
            Button("Previous Frame", systemImage: "backward.frame.fill") { player.step(-1) }
                .buttonStyle(IconButtonStyle())
                .help("Previous frame (←)")
            Button(player.isPlaying ? "Pause" : "Play",
                   systemImage: player.isPlaying ? "pause.fill" : "play.fill") { player.togglePlay() }
                .buttonStyle(IconButtonStyle(kind: .accent, size: 42, round: true))
                .contentTransition(.symbolEffect(.replace))
                .help("Play / pause (Space)")
            Button("Next Frame", systemImage: "forward.frame.fill") { player.step(1) }
                .buttonStyle(IconButtonStyle())
                .help("Next frame (→)")
            Button("Loop", systemImage: "repeat") {
                withAnimation(.snappy(duration: 0.2)) { player.toggleLoop() }
            }
            .buttonStyle(IconButtonStyle(isOn: player.isLooping))
            .help(player.isLooping ? "Stop looping the selection" : "Loop the selection")
            Button { player.cycleSpeed() } label: {
                Text(Self.speedLabel(player.speed))
                    .font(Theme.timecodeFont)
                    .foregroundStyle(player.speed == 1 ? Theme.textSecondary : Theme.accentEnd)
                    .frame(minWidth: 16)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius).strokeBorder(Theme.strokeStrong))
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Playback speed")
        }
    }

    private func trim(compact: Bool) -> some View {
        HStack(spacing: 6) {
            Group {
                Button { player.markIn() } label: {
                    ButtonLabel(title: "In", systemImage: "arrow.right.to.line", key: "I", compact: compact)
                }
                .help("Mark in (I)")
                Button { player.markOut() } label: {
                    ButtonLabel(title: "Out", systemImage: "arrow.left.to.line", key: "O", compact: compact)
                }
                .help("Mark out (O)")
            }
            .buttonStyle(RMButtonStyle())
            .disabled(!hasSource)

            ClipItButton(compact: compact)

            Theme.strokeStrong.frame(width: 1, height: 20).padding(.horizontal, 1)

            Button(player.isMuted ? "Unmute" : "Mute",
                   systemImage: player.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill") { player.toggleMute() }
                .buttonStyle(IconButtonStyle(isOn: player.isMuted))
                .contentTransition(.symbolEffect(.replace))
                .help(player.isMuted ? "Unmute" : "Mute")
                .disabled(!hasSource)
            Button("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") {
                NSApp.keyWindow?.toggleFullScreen(nil)
            }
            .buttonStyle(IconButtonStyle())
            .help("Full screen")
        }
    }

    private static func speedLabel(_ speed: Float) -> String {
        speed == speed.rounded() ? "\(Int(speed))×" : String(format: "%.1f×", speed)
    }
}

/// The one prominent action. Reads `clipRange` (which follows the playhead when no Out
/// is set), so it is its own view.
private struct ClipItButton: View {
    @Environment(PlayerController.self) private var player
    @Environment(ClipStore.self) private var store
    var compact = false

    var body: some View {
        Button { player.makeClip(in: store) } label: {
            ButtonLabel(title: "Clip it", systemImage: "scissors", key: "C", compact: compact)
        }
        .buttonStyle(RMButtonStyle(kind: .primary))
        .disabled(player.clipRange == nil)
        .help("Make a clip from the marks, or the last 10 seconds (C)")
    }
}

/// Reads currentTime, so it's its own view: the transport buttons don't redraw at 60 Hz.
private struct TimecodeLabel: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(player.source == nil ? "00:00:00" : Timecode.string(player.currentTime, fps: player.fps))
                .font(Theme.timecodeDisplay)
                .foregroundStyle(Theme.textPrimary)
            Text("/ " + (player.source == nil ? "--:--:--" : Timecode.string(player.duration, fps: player.fps)))
                .font(Theme.timecodeFont)
                .foregroundStyle(Theme.textTertiary)
        }
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
    }
}
