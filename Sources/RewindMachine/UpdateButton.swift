import SwiftUI

/// Title bar control for `SelfUpdater`. Absent when the build is current; an accent
/// "Update" button when origin/main is ahead; progress while updating; a warning with the
/// reason when a step fails.
struct UpdateButton: View {
    @Environment(SelfUpdater.self) private var updater
    @State private var showFailure = false

    var body: some View {
        ZStack {
            switch updater.state {
            case .idle:
                EmptyView()  // TitleBar leaves the button out entirely when idle.
            case .available(let commits):
                Button {
                    Task { await updater.update() }
                } label: {
                    ButtonLabel(title: "Update", systemImage: "arrow.down.circle", key: "\(commits)")
                }
                .buttonStyle(RMButtonStyle(kind: .primary))
                .help(helpText(commits))
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            case .updating(let step):
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(step).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                }
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Theme.surfaceInset.opacity(0.6), in: .rect(cornerRadius: Theme.mediumRadius))
                .overlay(RoundedRectangle(cornerRadius: Theme.mediumRadius).strokeBorder(Theme.stroke))
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            case .failed(let message):
                Button { showFailure.toggle() } label: {
                    ButtonLabel(title: "Update Failed", systemImage: "exclamationmark.triangle.fill")
                }
                    .buttonStyle(RMButtonStyle())
                    .help("Update failed. Click for details.")
                    .popover(isPresented: $showFailure, arrowEdge: .bottom) { failure(message) }
                    .onAppear { showFailure = true }
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: updater.state)
    }

    private func helpText(_ commits: Int) -> String {
        let count = commits == 1 ? "1 new commit" : "\(commits) new commits"
        let latest = updater.latestSubject.isEmpty ? "" : "\nLatest: \(updater.latestSubject)"
        return "\(count) on main. Pull, rebuild and relaunch.\(latest)"
    }

    private func failure(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.gap) {
            Label("Update failed", systemImage: "exclamationmark.triangle.fill")
                .font(Theme.title)
                .foregroundStyle(Theme.danger)
            Text(message)
                .font(Theme.body)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if !updater.failureLog.isEmpty {
                ScrollView {
                    Text(Self.tail(updater.failureLog))
                        .font(Theme.monoSmall)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(8)
                }
                .frame(height: 140)
                .background(Theme.surfaceInset, in: .rect(cornerRadius: Theme.smallRadius))
            }
            HStack {
                if !updater.failureLog.isEmpty {
                    Button { updater.copyFailureLog() } label: {
                        ButtonLabel(title: "Copy Log", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(RMButtonStyle())
                }
                Spacer()
                Button {
                    showFailure = false
                    updater.dismissFailure()
                } label: {
                    ButtonLabel(title: "Dismiss", systemImage: "xmark")
                }
                .buttonStyle(RMButtonStyle())
            }
        }
        .padding(Theme.spacing)
        .frame(width: 380)
    }

    /// The end of a build log is where the errors are.
    private static func tail(_ log: String) -> String {
        let lines = log.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.suffix(40).joined(separator: "\n")
    }
}
