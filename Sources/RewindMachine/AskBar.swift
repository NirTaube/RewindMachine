import RewindCore
import RewindIntelligence
import SwiftUI

/// ⌘K: a glass capsule over the editor. Type what you want ("clip the last 30 seconds",
/// "the part where she says we're shipping Friday", "every big laugh"). Exact commands
/// run at once; anything else comes back as a plan to accept (↩) or dismiss (esc).
struct AskBar: View {
    @Environment(Assistant.self) private var assistant
    @Environment(AppUI.self) private var ui
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .foregroundStyle(Theme.accentGradient)
                TextField("Ask Rewind: clip the last 30 seconds, every big laugh, where they mention pricing…", text: $text)
                    .textFieldStyle(.plain)
                    .font(Theme.headline)
                    .focused($focused)
                    .onSubmit(submit)
                if case .thinking = assistant.phase {
                    ProgressView().controlSize(.small)
                }
                Button("Close", systemImage: "xmark") { close() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.textTertiary)
                    .keyboardShortcut(.cancelAction)
            }
            status
        }
        .padding(.horizontal, Theme.spacing)
        .padding(.vertical, 12)
        .frame(maxWidth: 720)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.radius))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.accentGradient.opacity(0.6), lineWidth: 1)
        }
        .shadow(color: Theme.dropShadow, radius: 24, y: 8)
        .onAppear { focused = true }
    }

    @ViewBuilder private var status: some View {
        switch assistant.phase {
        case .idle:
            Text("Answers with: \(assistant.plannerStatus)")
                .font(Theme.caption)
                .foregroundStyle(Theme.textTertiary)
        case .thinking(let who):
            Text(who == "Doing it" ? "Working…" : "Thinking (\(who))…")
                .font(Theme.caption)
                .foregroundStyle(Theme.textSecondary)
        case .proposing:
            if let p = assistant.proposal { ProposalView(proposal: p) }
        case .done(let message):
            Text(message)
                .font(Theme.body)
                .foregroundStyle(Theme.textPrimary)
                .textSelection(.enabled)
        case .failed(let why):
            Label(why, systemImage: "exclamationmark.triangle")
                .font(Theme.caption)
                .foregroundStyle(Theme.danger)
        }
    }

    private func submit() {
        if case .proposing = assistant.phase, text.isEmpty {
            assistant.accept()
            return
        }
        assistant.ask(text)
        text = ""
    }

    private func close() {
        assistant.dismiss()
        ui.showAsk = false
    }
}

/// The plan, step by step, with Accept and Dismiss.
private struct ProposalView: View {
    @Environment(Assistant.self) private var assistant
    let proposal: Proposal

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !proposal.reply.isEmpty {
                Text(proposal.reply)
                    .font(Theme.body)
                    .foregroundStyle(Theme.textPrimary)
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(proposal.calls.enumerated()), id: \.offset) { n, call in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(n + 1)").font(Theme.timecodeFont).foregroundStyle(Theme.textTertiary)
                        Text(assistant.describe(call))
                            .font(Theme.timecodeFont)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(2)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.wellFill, in: .rect(cornerRadius: Theme.smallRadius))
            if !proposal.dropped.isEmpty {
                Text("Skipped: " + proposal.dropped.joined(separator: "; "))
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textTertiary)
            }
            HStack {
                Text("Planned by \(proposal.planner)")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textTertiary)
                Spacer()
                Button("Dismiss") { assistant.dismiss() }
                    .buttonStyle(RMButtonStyle())
                Button("Do it ↩") { assistant.accept() }
                    .buttonStyle(RMButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}
