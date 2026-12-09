import AVFoundation
import AppKit
import RewindCore
import SwiftUI

/// The stage in live mode: the capture preview at live, the buffer's player behind it.
struct LiveStage: View {
    @Environment(LiveController.self) private var live

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radius)
        ZStack {
            Theme.surfaceInset
            SampleBufferView(layer: live.previewLayer)
                .opacity(live.isAtLive && live.isRecording ? 1 : 0)
            PlayerView(player: live.player)
                .opacity(live.isAtLive && live.isRecording ? 0 : 1)
            if live.phase == .starting {
                ProgressView().controlSize(.small).tint(Theme.textSecondary)
            }
        }
        .overlay(alignment: .topLeading) { LiveBadge().padding(14) }
        .overlay(alignment: .topTrailing) {
            if live.videoSize != .zero {
                Tag(label: "\(Int(live.videoSize.height))p · \(Int(live.fps.rounded())) fps").padding(14)
            }
        }
        .overlay(alignment: .bottom) { SavingToast().padding(14) }
        .clipShape(shape)
        .overlay {
            // The well's hairline turns red while watching live, like a tally light.
            if live.isAtLive && live.isRecording {
                shape.strokeBorder(Theme.live.opacity(0.7), lineWidth: 1.5)
                    .shadow(color: Theme.liveGlow, radius: 8)
            } else {
                shape.strokeBorder(Theme.stroke)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Top left of the stage: LIVE, or how far behind live the picture is, with a way back.
private struct LiveBadge: View {
    @Environment(LiveController.self) private var live
    @State private var pulse = false

    var body: some View {
        Group {
            switch live.phase {
            case .recording where live.isAtLive:
                HStack(spacing: 6) {
                    Circle().fill(Theme.textPrimary).frame(width: 7, height: 7).opacity(pulse ? 0.35 : 1)
                    Text("LIVE").font(Theme.caption).fontWeight(.bold).tracking(0.8)
                }
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(Theme.live, in: .capsule)
                .shadow(color: Theme.liveGlow, radius: 8)
                .onAppear {
                    withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true }
                }
                .onDisappear { pulse = false }
            case .recording:
                Button { live.goLive() } label: {
                    HStack(spacing: 7) {
                        LagLabel()
                        Text("Go Live").fontWeight(.semibold).foregroundStyle(Theme.textPrimary)
                        Image(systemName: "forward.end.fill").font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Theme.live)
                    }
                    .font(Theme.caption)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(Theme.pillFill, in: .capsule)
                    .overlay(Capsule().strokeBorder(Theme.live.opacity(0.6)))
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .help("Jump back to live (⇧L)")
            case .stopped:
                HStack(spacing: 6) {
                    Circle().fill(Theme.textTertiary).frame(width: 7, height: 7)
                    Text("Recording stopped · buffer kept").font(Theme.caption)
                }
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(Theme.pillFill, in: .capsule)
                .overlay(Capsule().strokeBorder(Theme.hairlineLight))
            case .starting, .idle:
                EmptyView()
            }
        }
        .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .leading)))
        .animation(.snappy(duration: 0.2), value: live.isAtLive)
    }
}

/// "−0:12.4" behind live. Reads the 30 Hz live edge, so it is a leaf.
struct LagLabel: View {
    @Environment(LiveController.self) private var live

    var body: some View {
        Text("−" + Timecode.clock(live.lag))
            .font(Theme.timecodeFont)
            .monospacedDigit()
            .foregroundStyle(Theme.selection)
    }
}

/// Bottom of the stage while a clip is being written out of the buffer.
private struct SavingToast: View {
    @Environment(LiveController.self) private var live

    var body: some View {
        if live.savingCount > 0 {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini).tint(Theme.accentEnd)
                Text(live.savingCount == 1 ? "Saving clip…" : "Saving \(live.savingCount) clips…")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textPrimary)
                Text("still recording").font(Theme.caption).foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Theme.pillFill, in: .capsule)
            .overlay(Capsule().strokeBorder(Theme.hairlineLight))
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }
}

/// Hosts the capture preview layer. Frames are enqueued straight from the capture
/// queue, so this view never redraws for them.
struct SampleBufferView: NSViewRepresentable {
    let layer: AVSampleBufferDisplayLayer

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = NSColor.clear.cgColor
        view.layer = layer
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if view.layer !== layer { view.layer = layer }
    }
}
