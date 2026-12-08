import AppKit
import RewindCore
import SwiftUI

/// The sidebar of every clip you've made. Rows are lazy, thumbnails are cached.
struct ClipSidebar: View {
    @Environment(ClipStore.self) private var store
    @Environment(PlayerController.self) private var player
    @Environment(ExportQueue.self) private var exports
    @Binding var selection: Set<Clip.ID>

    var body: some View {
        List(selection: $selection) {
            Section("Clips · \(store.clips.count)") {
                ForEach(store.clips) { clip in
                    ClipRow(clip: clip, progress: exports.progress[clip.id])
                        .tag(clip.id)
                        .contextMenu { menu(for: clip) }
                        .draggable(clip.exportedURL ?? clip.source.resolve())
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if store.clips.isEmpty {
                ContentUnavailableView("No clips yet", systemImage: "scissors",
                                       description: Text("Mark In (I) and Out (O), then press C."))
            }
        }
        .onChange(of: selection) { _, ids in
            guard ids.count == 1, let clip = store.clips.first(where: { $0.id == ids.first }) else { return }
            Task { try? await player.preview(clip) }
        }
        .onDeleteCommand { store.remove(selection) }
    }

    @ViewBuilder
    private func menu(for clip: Clip) -> some View {
        Button("Export") { exports.export(clip, store: store) }
        if let url = clip.exportedURL {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        Divider()
        Button("Delete", role: .destructive) { store.remove([clip.id]) }
    }
}

struct ClipRow: View {
    @Environment(ClipStore.self) private var store
    @Environment(\.displayScale) private var scale
    let clip: Clip
    let progress: Double?
    @State private var thumb: CGImage?

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                if let thumb {
                    Image(decorative: thumb, scale: scale).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Theme.surface
                }
            }
            .frame(width: 80, height: 45)
            .clipShape(.rect(cornerRadius: 6))
            .overlay(alignment: .bottomTrailing) {
                Text(Timecode.duration(clip.duration))
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 4)
                    .background(.black.opacity(0.6), in: .capsule)
                    .padding(3)
            }

            VStack(alignment: .leading, spacing: 3) {
                TextField("Name", text: Binding(
                    get: { clip.name },
                    set: { var c = clip; c.name = $0; store.update(c) }))
                    .textFieldStyle(.plain)
                    .font(.body.weight(.medium))
                if let progress {
                    ProgressView(value: progress).tint(Theme.accent)
                } else if clip.exportedURL != nil {
                    Label("Exported", systemImage: "checkmark.circle.fill")
                        .font(.caption).foregroundStyle(.green)
                } else {
                    Text(clip.source.url.lastPathComponent)
                        .font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
            }
        }
        .padding(.vertical, 4)
        .task(id: clip.inPoint.value) {
            thumb = await AppThumbnails.shared.frame(
                url: clip.source.resolve(), at: clip.inPoint, size: CGSize(width: 80 * scale, height: 45 * scale))
        }
    }
}
