import RewindCore
import SwiftUI

/// The 28 pt strip along the bottom: what the app is doing and how it will cut.
struct StatusBar: View {
    @Environment(PlayerController.self) private var player
    @Environment(ExportQueue.self) private var exports

    var body: some View {
        HStack(spacing: Theme.spacing) {
            HStack(spacing: 6) {
                Circle()
                    .fill(exporting > 0 ? Theme.accentEnd : Theme.success)
                    .frame(width: 6, height: 6)
                    .shadow(color: (exporting > 0 ? Theme.accentEnd : Theme.success).opacity(0.8), radius: 3)
                Text(activity)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .contentTransition(.numericText())
            }
            LiveStatus()
            if let source = player.source {
                Text("\(source.url.lastPathComponent) · \(Int(player.fps.rounded())) fps")
                    .font(Theme.monoSmall)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Text(exports.mode == .fast ? "Lossless cut (no re-encode)" : "Exact cut (HEVC re-encode)")
                .font(Theme.caption)
                .foregroundStyle(Theme.textTertiary)
            Spacer(minLength: 0)
            Text("Autosaved")
                .font(Theme.caption)
                .foregroundStyle(Theme.textTertiary)
                .help("Clips are saved as you make them")
        }
        .padding(.horizontal, Theme.spacing)
        .frame(height: Theme.statusBarHeight)
        .background(Theme.surfaceInset)
        .overlay(alignment: .top) { Theme.stroke.frame(height: 1) }
    }

    private var exporting: Int { exports.progress.count }

    private var activity: String {
        switch exporting {
        case 0: "Ready"
        case 1: "Exporting 1 clip"
        default: "Exporting \(exporting) clips"
        }
    }
}

/// "Recording Built-in Display · 412 MB buffer" while live mode is on.
private struct LiveStatus: View {
    @Environment(LiveController.self) private var live

    var body: some View {
        if live.isActive {
            HStack(spacing: 6) {
                Circle()
                    .fill(live.isRecording ? Theme.live : Theme.textTertiary)
                    .frame(width: 6, height: 6)
                    .shadow(color: live.isRecording ? Theme.liveGlow : .clear, radius: 3)
                Text((live.isRecording ? "Recording " : "Stopped ") + live.sourceName)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textSecondary)
                Text(ByteCountFormatter.string(fromByteCount: live.bytesOnDisk, countStyle: .file) + " buffer")
                    .font(Theme.monoSmall)
                    .foregroundStyle(Theme.textTertiary)
            }
            .lineLimit(1)
            .fixedSize()
        }
    }
}
