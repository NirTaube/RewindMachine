import RewindCore
import RewindIntelligence
import SwiftUI

/// ⌘, — today just AI: the cloud switch and the API keys people plug in themselves.
struct SettingsView: View {
    var body: some View {
        TabView {
            AISettings()
                .tabItem { Label("AI", systemImage: "sparkles") }
        }
        .frame(width: 560)
        .padding(Theme.spacing)
        .background(Theme.background)
    }
}

private struct AISettings: View {
    @Environment(AIKeys.self) private var keys

    var body: some View {
        Form {
            Section {
                Toggle("Allow cloud models", isOn: Binding(get: { keys.cloudAllowed }, set: { keys.setCloudAllowed($0) }))
                Text("Off by default. Everything Rewind Machine does on your Mac works without it. When it's on, only text and a few still frames are sent, never your video files.")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
            AskSettings()
            ForEach(AIProvider.allCases) { provider in
                ProviderKeyRow(provider: provider)
            }
            Section {
                Label("Keys are stored only in your login Keychain on this Mac, readable while it's unlocked, never synced.", systemImage: "lock.fill")
                Label("A key is only ever sent over HTTPS to its provider's own address, and never follows a redirect.", systemImage: "network.badge.shield.half.filled")
                Label("Keys are never shown in full, logged, or given to Shortcuts, the command line or outside agents.", systemImage: "eye.slash")
            }
            .font(Theme.caption)
            .foregroundStyle(Theme.textSecondary)
        }
        .formStyle(.grouped)
    }
}

private struct ProviderKeyRow: View {
    @Environment(AIKeys.self) private var keys
    let provider: AIProvider
    @State private var draft = ""
    @State private var message: String?
    @State private var isError = false
    @State private var testing = false

    var body: some View {
        Section(provider.displayName) {
            HStack {
                Text("Key")
                Spacer()
                if let redacted = keys.saved[provider] {
                    Text(redacted).font(Theme.timecodeFont).foregroundStyle(Theme.textSecondary)
                } else if let source = keys.source(of: provider) {
                    Text("From \(source)").foregroundStyle(Theme.textSecondary)
                } else {
                    Text("Not set").foregroundStyle(Theme.textTertiary)
                }
            }
            HStack {
                SecureField("Paste an API key", text: $draft)
                    .textContentType(.password)
                    .onSubmit(save)
                Button("Save", action: save).disabled(draft.isEmpty)
            }
            HStack {
                Button(testing ? "Testing…" : "Test") { Task { await test() } }
                    .disabled(testing || keys.source(of: provider) == nil)
                if keys.saved[provider] != nil {
                    Button("Remove", role: .destructive) {
                        do { try keys.remove(provider); show("Removed from the Keychain.", error: false) } catch { show(error.localizedDescription, error: true) }
                    }
                }
                Spacer()
                if let message {
                    Text(message).font(Theme.caption).foregroundStyle(isError ? Theme.danger : Theme.success)
                }
            }
            Text(provider.whereToGetAKey).font(Theme.caption).foregroundStyle(Theme.textTertiary)
        }
    }

    private func save() {
        guard !draft.isEmpty else { return }
        do {
            try keys.save(draft, for: provider)
            show("Saved to the Keychain.", error: false)
        } catch {
            show(error.localizedDescription, error: true)
        }
        draft = "" // never keep a pasted key around in view state
    }

    private func test() async {
        testing = true
        defer { testing = false }
        switch await ProviderCheck.test(provider, keys: keys) {
        case .ok: show("The key works.", error: false)
        case .rejected: show("The key was refused.", error: true)
        case .failed(let why): show(why, error: true)
        }
    }

    private func show(_ text: String, error: Bool) {
        message = text
        isError = error
    }
}

/// Which model answers the Ask bar.
private struct AskSettings: View {
    @Environment(Assistant.self) private var assistant
    @Environment(AIKeys.self) private var keys

    var body: some View {
        Section("Ask Rewind (⌘K)") {
            Toggle("Use Claude when cloud models are on", isOn: Binding(get: { assistant.preferCloud },
                                                                     set: { assistant.setPreferCloud($0) }))
                .disabled(!keys.cloudAllowed)
            HStack {
                Text("Answers with")
                Spacer()
                Text(assistant.plannerStatus).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.trailing)
            }
            Text("Exact commands (go to 1:02, clip the last 30 seconds, export all) always run instantly on this Mac, with no model.")
                .font(Theme.caption)
                .foregroundStyle(Theme.textTertiary)
        }
    }
}
