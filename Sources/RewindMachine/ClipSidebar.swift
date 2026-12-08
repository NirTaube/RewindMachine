import AppKit
import CoreMedia
import RewindCore
import SwiftUI

/// The sidebar of every clip you've made. Rows are lazy, thumbnails are cached.
/// A custom list (not `List`) so selection draws as the design's accent card rather than
/// the system highlight. Click selects, ⌘-click toggles, ⇧-click extends, ↑/↓ move, ⌫ deletes.
struct ClipSidebar: View {
    @Environment(ClipStore.self) private var store
    @Environment(PlayerController.self) private var player
    @Environment(ExportQueue.self) private var exports
    @Binding var selection: Set<Clip.ID>
    @AppStorage("sidebarGrid") private var grid = false
    @State private var anchor: Clip.ID?
    @State private var renaming: Clip.ID?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gap) {
            header
            if store.clips.isEmpty { emptyState } else { clips }
            footer
        }
        .padding(Theme.spacing)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.sidebarFill)
        .onChange(of: selection) { _, ids in
            guard ids.count == 1, let clip = store.clips.first(where: { $0.id == ids.first }) else { return }
            Task { try? await player.preview(clip) }
        }
    }

    // MARK: Header and footer

    private var header: some View {
        HStack(spacing: 8) {
            Text("Clips").font(Theme.headline).tracking(-0.15).foregroundStyle(Theme.textPrimary)
            CountPill(count: store.clips.count)
            Spacer()
            Button("List", systemImage: "list.bullet") { withAnimation(.snappy) { grid = false } }
                .buttonStyle(IconButtonStyle(isOn: !grid))
                .help("List")
            Button("Grid", systemImage: "square.grid.2x2") { withAnimation(.snappy) { grid = true } }
                .buttonStyle(IconButtonStyle(isOn: grid))
                .help("Grid")
        }
        .frame(height: 32)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !store.clips.isEmpty {
                HStack {
                    Text(store.clips.count == 1 ? "1 clip" : "\(store.clips.count) clips")
                        .font(Theme.caption)
                    Spacer()
                    Text("\(Timecode.duration(totalDuration)) total").font(Theme.timecodeFont)
                }
                .foregroundStyle(Theme.textSecondary)
            }
            Text("Drag a clip to Finder, Slack or Final Cut · ⌘E exports")
                .font(Theme.caption)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.top, Theme.gap)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Theme.stroke.frame(height: 1) }
    }

    private var totalDuration: CMTime {
        store.clips.reduce(CMTime.zero) { $0 + $1.duration }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 16)
                .fill(Theme.wellFill)
                .strokeBorder(Theme.stroke)
                .frame(width: 56, height: 56)
                .overlay {
                    Image(systemName: "scissors")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(Theme.brandGradient)
                }
            Text("No clips yet").font(Theme.title).foregroundStyle(Theme.textPrimary)
            Text("Mark In (I) and Out (O), then press C.")
                .font(Theme.caption)
                .foregroundStyle(Theme.textTertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Clips

    private var clips: some View {
        ScrollView {
            Group {
                if grid {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                              spacing: 8) { cells(ClipTile.self) }
                } else {
                    LazyVStack(spacing: 6) { cells(ClipRow.self) }
                }
            }
            .animation(.snappy(duration: 0.3), value: store.clips.map(\.id))
        }
        .scrollIndicators(.never)
        .frame(maxHeight: .infinity)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onMoveCommand(perform: move)
        .onDeleteCommand { store.remove(selection); selection = [] }
    }

    private func cells<Cell: ClipCell>(_: Cell.Type) -> some View {
        ForEach(store.clips) { clip in
            Cell(clip: clip,
                 selected: selection.contains(clip.id),
                 progress: exports.progress[clip.id],
                 renaming: Binding(get: { renaming == clip.id }, set: { renaming = $0 ? clip.id : nil }),
                 menu: { AnyView(menu(for: clip)) })
                .contentShape(.rect(cornerRadius: Theme.radius))
                .simultaneousGesture(TapGesture().onEnded { select(clip.id) })
                .contextMenu { menu(for: clip) }
                .draggable(ClipFile(clip: clip) { [exports, store] in try await exports.file(for: $0, store: store) })
                .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity),
                                        removal: .opacity))
        }
    }

    @ViewBuilder
    private func menu(for clip: Clip) -> some View {
        Button("Export") { exports.export(clip, store: store) }
        Button("Rename") { renaming = clip.id }
        if let url = clip.exportedURL {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        Divider()
        Button("Delete", role: .destructive) {
            store.remove([clip.id])
            selection.remove(clip.id)
        }
    }

    // MARK: Selection

    private func select(_ id: Clip.ID) {
        // A click into a row's time field keeps the keyboard there, not on the list.
        if !(NSApp.keyWindow?.firstResponder is NSText) { focused = true }
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
            anchor = id
        } else if flags.contains(.shift), let anchor,
                  let a = store.clips.firstIndex(where: { $0.id == anchor }),
                  let b = store.clips.firstIndex(where: { $0.id == id }) {
            selection = Set(store.clips[min(a, b)...max(a, b)].map(\.id))
        } else {
            selection = [id]
            anchor = id
        }
    }

    private func move(_ direction: MoveCommandDirection) {
        let ids = store.clips.map(\.id)
        guard !ids.isEmpty else { return }
        let step: Int
        switch direction {
        case .up: step = grid ? -2 : -1
        case .down: step = grid ? 2 : 1
        case .left where grid: step = -1
        case .right where grid: step = 1
        default: return
        }
        let current = anchor.flatMap { ids.firstIndex(of: $0) } ?? (step > 0 ? -1 : ids.count)
        let next = min(max(0, current + step), ids.count - 1)
        selection = [ids[next]]
        anchor = ids[next]
    }
}

// MARK: Cells

/// What the list and the grid share, so the sidebar builds either from one `ForEach`.
protocol ClipCell: View {
    init(clip: Clip, selected: Bool, progress: Double?, renaming: Binding<Bool>, menu: @escaping () -> AnyView)
}

/// Figma `ClipRow`: thumbnail with duration, name, in → out, then source, progress or Exported ✓.
struct ClipRow: ClipCell {
    let clip: Clip
    let selected: Bool
    let progress: Double?
    @Binding var renaming: Bool
    let menu: () -> AnyView
    @State private var hovering = false

    init(clip: Clip, selected: Bool, progress: Double?, renaming: Binding<Bool>, menu: @escaping () -> AnyView) {
        self.clip = clip
        self.selected = selected
        self.progress = progress
        self._renaming = renaming
        self.menu = menu
    }

    var body: some View {
        HStack(spacing: Theme.gap) {
            ClipThumbnail(clip: clip, size: CGSize(width: 80, height: 45))

            VStack(alignment: .leading, spacing: 3) {
                ClipName(clip: clip, renaming: $renaming)
                if selected {
                    ClipTimes(clip: clip)
                } else {
                    Text("\(Timecode.clock(clip.inPoint)) → \(Timecode.clock(clip.outPoint))")
                        .font(Theme.timecodeFont)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
                ClipStatus(clip: clip, progress: progress)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            MoreMenu(menu: menu).opacity(hovering || selected ? 1 : 0.6)
        }
        .padding(10)
        .background { ClipCardBackground(selected: selected, hovering: hovering) }
        .onHover { hovering = $0 }
    }
}

/// The grid flavour of a clip: a bigger thumbnail with the name under it.
struct ClipTile: ClipCell {
    let clip: Clip
    let selected: Bool
    let progress: Double?
    @Binding var renaming: Bool
    let menu: () -> AnyView
    @State private var hovering = false

    init(clip: Clip, selected: Bool, progress: Double?, renaming: Binding<Bool>, menu: @escaping () -> AnyView) {
        self.clip = clip
        self.selected = selected
        self.progress = progress
        self._renaming = renaming
        self.menu = menu
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ClipThumbnail(clip: clip, size: CGSize(width: 128, height: 72))
                .frame(maxWidth: .infinity)
            HStack(spacing: 4) {
                ClipName(clip: clip, renaming: $renaming)
                MoreMenu(menu: menu).opacity(hovering || selected ? 1 : 0)
            }
            ClipStatus(clip: clip, progress: progress)
        }
        .padding(8)
        .background { ClipCardBackground(selected: selected, hovering: hovering) }
        .onHover { hovering = $0 }
    }
}

private struct ClipCardBackground: View {
    let selected: Bool
    let hovering: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radius)
        if selected {
            shape.fill(Theme.rowSelectedFill)
                .overlay(shape.strokeBorder(Theme.rowSelectedStroke))
                .overlay {
                    shape.strokeBorder(Theme.topHighlight(0.12, depth: 0.2))
                }
                .shadow(color: Theme.accent.opacity(0.25), radius: 12, y: 8)
        } else {
            shape.fill(Theme.surfaceRaised)
                .overlay(shape.strokeBorder(hovering ? Theme.strokeStrong : Theme.stroke))
        }
    }
}

/// Exact in-point frame with the duration pill.
private struct ClipThumbnail: View {
    @Environment(\.displayScale) private var scale
    let clip: Clip
    let size: CGSize
    @State private var thumb: CGImage?

    var body: some View {
        ZStack {
            if let thumb {
                Image(decorative: thumb, scale: scale).resizable().aspectRatio(contentMode: .fill)
            } else {
                LinearGradient(colors: [Theme.surfaceInset, Theme.strokeStrong],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(.rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairlineLight))
        .overlay(alignment: .bottomTrailing) {
            Text(Timecode.duration(clip.duration))
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(Theme.pillFill, in: .rect(cornerRadius: 4))
                .padding(4)
        }
        .task(id: clip.inPoint.value) {
            thumb = await AppThumbnails.shared.frame(
                url: clip.source.resolve(), at: clip.inPoint,
                size: CGSize(width: size.width * scale, height: size.height * scale))
        }
    }
}

/// The clip's name. Double-click (or Rename in the menu) edits it in place.
private struct ClipName: View {
    @Environment(ClipStore.self) private var store
    let clip: Clip
    @Binding var renaming: Bool
    @State private var name = ""
    @FocusState private var editing: Bool

    var body: some View {
        Group {
            if renaming {
                // Edits a local draft; the store (and clips.json) is written once per rename, not per keystroke.
                TextField("Name", text: $name)
                    .textFieldStyle(.plain)
                    .focused($editing)
                    .onSubmit(commit)
                    .onChange(of: editing) { _, now in if !now { commit() } }
                    .onAppear { name = clip.name; editing = true }
                    .onDisappear(perform: commit)
            } else {
                Text(clip.name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .onTapGesture(count: 2) { renaming = true }
            }
        }
        .font(Theme.title)
        .foregroundStyle(Theme.textPrimary)
    }

    private func commit() {
        renaming = false
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != clip.name else { return }
        var renamed = clip
        renamed.name = trimmed
        store.update(renamed)
    }
}

/// The selected row's in → out, typed over to retrim the clip without opening it.
/// Uses the open file's frame rate and length when the clip is from it; otherwise
/// frames count at 30 fps and only the start of the file bounds the times.
private struct ClipTimes: View {
    @Environment(ClipStore.self) private var store
    @Environment(PlayerController.self) private var player
    let clip: Clip

    var body: some View {
        let isOpen = player.source?.url == clip.source.url
        let fps = isOpen ? player.fps : 30
        let duration = isOpen ? player.duration : .zero
        HStack(spacing: 2) {
            field(clip.inPoint, fps: fps) { store.retime(clip.id, inPoint: $0, duration: duration, frame: Timecode.frame(fps: fps))?.inPoint }
            Text("→").font(Theme.timecodeFont).foregroundStyle(Theme.textTertiary)
            field(clip.outPoint, fps: fps) { store.retime(clip.id, outPoint: $0, duration: duration, frame: Timecode.frame(fps: fps))?.outPoint }
        }
        .padding(.leading, -5) // line the text up with the name above; the fields carry 5 pt padding
    }

    private func field(_ time: CMTime, fps: Double, retime: @escaping (CMTime) -> CMTime?) -> some View {
        TimecodeField(time: time, tint: Theme.textSecondary,
                      format: Timecode.clock,
                      parse: { Timecode.parse($0, fps: fps) },
                      commit: { t in
                          let landed = retime(t)
                          // Replay the open clip with its new trim.
                          if player.previewedClipID == clip.id,
                             let updated = store.clips.first(where: { $0.id == clip.id }) {
                              Task { try? await player.preview(updated) }
                          }
                          return landed
                      })
    }
}

/// Source filename, export progress, or Exported ✓.
private struct ClipStatus: View {
    let clip: Clip
    let progress: Double?

    var body: some View {
        if let progress {
            HStack(spacing: 8) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.track)
                        Capsule().fill(Theme.accentGradient).frame(width: geo.size.width * progress)
                    }
                }
                .frame(width: 84, height: 4)
                Text("\(Int(progress * 100))%")
                    .font(Theme.monoSmall)
                    .foregroundStyle(Theme.textTertiary)
                    .monospacedDigit()
            }
            .frame(height: 14)
            .animation(.linear(duration: 0.1), value: progress)
        } else if clip.exportedURL != nil {
            Text("Exported ✓").font(Theme.caption).foregroundStyle(Theme.success)
        } else {
            Text(clip.source.url.lastPathComponent)
                .font(Theme.caption)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

private struct MoreMenu: View {
    let menu: () -> AnyView

    var body: some View {
        Menu { menu() } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
                .frame(width: 16, height: 16)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
    }
}
