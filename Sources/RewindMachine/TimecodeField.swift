import AppKit
import CoreMedia
import RewindCore
import SwiftUI

/// A timecode you can click and type over: the selection's In and Out, and a selected
/// clip's in and out in the sidebar. Return or clicking away commits, Escape reverts.
/// Text that doesn't parse beeps, flashes red and puts the old value back. The caller
/// clamps, so the field shows where the time actually landed.
///
/// Single-key shortcuts (I, O, C, Space…) reach the field while it is being edited
/// because `TypingGuard` sends plain keys to the focused text field before the menus.
struct TimecodeField: View {
    /// What the field shows when not being edited. Nil shows the placeholder.
    let time: CMTime?
    var placeholder = "--:--"
    var tint: Color = Theme.textPrimary
    let format: (CMTime) -> String
    let parse: (String) -> CMTime?
    let commit: (CMTime) -> CMTime?

    @State private var text = ""
    @State private var invalid = false
    @State private var hovering = false
    @State private var cancelled = false
    /// What the last commit put in the field, so Return then the blur that follows commit once.
    @State private var committed: String?
    @FocusState private var focused: Bool

    private var shown: String { time.map(format) ?? "" }

    var body: some View {
        // A hidden copy of the longest text sizes the field, so it doesn't jump while typing.
        Text(sizingText)
            .hidden()
            .overlay {
                TextField(placeholder, text: $text)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit(submit)
                    .onExitCommand {
                        cancelled = true
                        text = shown
                        focused = false
                    }
            }
            .font(Theme.timecodeFont)
            .monospacedDigit()
            .foregroundStyle(invalid ? Theme.danger : tint)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .frame(height: 20)
            .background(focused ? Theme.surfaceInset : (hovering ? Theme.hoverFill : .clear),
                        in: .rect(cornerRadius: Theme.smallRadius))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.smallRadius)
                    .strokeBorder(invalid ? Theme.danger : (focused ? Theme.selection : .clear))
            }
            .fixedSize()
            .contentShape(.rect)
            .pointerStyle(.horizontalText)
            .onHover { hovering = $0 }
            .help("Type a time: 1:23, 01:02:03.500 or HH:MM:SS:FF")
            .onAppear { text = shown }
            .onChange(of: shown) { _, new in
                if !focused { text = new }
                committed = nil
            }
            .onChange(of: focused) { _, now in
                if now { cancelled = false } else if !cancelled { submit() }
            }
            .animation(.snappy(duration: 0.15), value: invalid)
    }

    private var sizingText: String {
        let longest = [text, shown, placeholder, format(.zero)].max { $0.count < $1.count } ?? ""
        return longest + " "
    }

    private func submit() {
        let typed = text.trimmingCharacters(in: .whitespaces)
        guard typed != shown, typed != committed else { return }
        if let t = parse(typed) {
            let landed = commit(t).map(format) ?? shown
            text = landed
            committed = landed
            return
        }
        if !typed.isEmpty {
            NSSound.beep()
            invalid = true
            Task {
                try? await Task.sleep(for: .milliseconds(700))
                invalid = false
            }
        }
        text = shown
    }
}
