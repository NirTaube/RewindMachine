import RewindCore
import SwiftUI

// The Figma "Components" section, as SwiftUI: IconButton, Button, Tag, plus the
// export-mode segmented control from the title bar.

/// Figma `IconButton`: a 32 pt square (or a 42 pt circle for play/pause).
struct IconButtonStyle: ButtonStyle {
    enum Kind { case ghost, glass, accent }
    var kind: Kind = .ghost
    var size: CGFloat = 32
    var round = false
    /// Ghost buttons that toggle something (loop, mute) show their "on" state in the accent.
    var isOn = false

    func makeBody(configuration: Configuration) -> some View {
        IconButtonBody(configuration: configuration, style: self)
    }

    private struct IconButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let style: IconButtonStyle
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        private var radius: CGFloat { style.round ? style.size / 2 : Theme.mediumRadius }

        var body: some View {
            configuration.label
                .labelStyle(.iconOnly)
                .font(.system(size: style.round ? 16 : 14, weight: .semibold))
                .foregroundStyle(foreground)
                .frame(width: style.size, height: style.size)
                .background { background }
                .contentShape(.rect(cornerRadius: radius))
                .scaleEffect(configuration.isPressed ? 0.94 : 1)
                .opacity(isEnabled ? 1 : 0.35)
                .onHover { hovering = $0 }
                .animation(.snappy(duration: 0.15), value: configuration.isPressed)
        }

        private var foreground: Color {
            switch style.kind {
            case .accent: Theme.textPrimary
            case .glass, .ghost: style.isOn ? Theme.accentEnd : (hovering ? Theme.textPrimary : Theme.textSecondary)
            }
        }

        @ViewBuilder
        private var background: some View {
            let shape = RoundedRectangle(cornerRadius: radius)
            switch style.kind {
            case .accent:
                shape.fill(Theme.accentGradient).accentGlow(cornerRadius: radius, active: isEnabled)
            case .glass:
                shape.fill(Theme.surfaceRaised)
                    .overlay(shape.strokeBorder(style.isOn ? Theme.accent.opacity(0.7) : Theme.stroke))
                    .glassHighlight(cornerRadius: radius)
            case .ghost:
                shape.fill(hovering || configuration.isPressed ? Theme.hoverFill : .clear)
                    .overlay {
                        if style.isOn { shape.fill(Theme.accent.opacity(0.14)) }
                    }
            }
        }
    }
}

/// Figma `Button`: 10 pt radius, icon + title, with an optional key hint ("Clip it  C").
struct RMButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary }
    var kind: Kind = .secondary

    func makeBody(configuration: Configuration) -> some View {
        RMButtonBody(configuration: configuration, kind: kind)
    }

    private struct RMButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let kind: Kind
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Theme.mediumRadius)
            configuration.label
                .font(Theme.title)
                .foregroundStyle(Theme.textPrimary)
                .padding(.leading, 12)
                .padding(.trailing, 14)
                .frame(height: 32)
                .background {
                    switch kind {
                    case .primary:
                        shape.fill(Theme.primaryButtonFill)
                            .brightness(hovering && isEnabled ? 0.06 : 0)
                            .accentGlow(cornerRadius: Theme.mediumRadius, active: isEnabled)
                    case .secondary:
                        shape.fill(Theme.surfaceRaised)
                            .overlay(shape.strokeBorder(hovering && isEnabled ? Theme.textTertiary : Theme.strokeStrong))
                            .glassHighlight(cornerRadius: Theme.mediumRadius)
                    }
                }
                .contentShape(shape)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .opacity(isEnabled ? 1 : 0.35)
                .onHover { hovering = $0 }
                .animation(.snappy(duration: 0.15), value: configuration.isPressed)
        }
    }
}

/// Label for `RMButtonStyle`: icon, title, then the shortcut key in a quieter weight.
struct ButtonLabel: View {
    let title: String
    let systemImage: String
    var key: String?
    /// Icon only (titles drop first when the window is narrow); the title stays for accessibility.
    var compact = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage).font(.system(size: 13, weight: .semibold))
            if compact { EmptyView() } else { Text(title) }
            if let key, !compact {
                Text(key).foregroundStyle(Theme.textPrimary.opacity(0.7)).padding(.leading, 2)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }
}

/// Figma `Tag`: a tinted capsule with a caption.
struct Tag: View {
    let label: String
    var color: Color = Theme.accentEnd

    var body: some View {
        Text(label)
            .font(Theme.caption)
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.16), in: .capsule)
    }
}

/// The accent count pill next to "Clips".
struct CountPill: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(Theme.caption)
            .monospacedDigit()
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 7)
            .padding(.vertical, 1)
            .background(Theme.accentGradient, in: .capsule)
            .contentTransition(.numericText())
    }
}

/// Fast | Exact. Custom rather than `.segmented` because the selected segment is the
/// accent gradient with a glow, and Fast carries a "lossless" hint.
struct ExportModePicker: View {
    @Binding var mode: ExportMode
    @Namespace private var selection

    var body: some View {
        HStack(spacing: 2) {
            segment(.fast, title: "Fast", hint: "lossless")
            segment(.exact, title: "Exact", hint: nil)
        }
        .padding(3)
        .background(Theme.surfaceInset.opacity(0.7), in: .rect(cornerRadius: Theme.mediumRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.mediumRadius).strokeBorder(Theme.stroke))
        .help("Fast copies frames with no quality loss. Exact re-encodes so the first frame is exact in every app.")
    }

    private func segment(_ value: ExportMode, title: String, hint: String?) -> some View {
        let selected = mode == value
        return Button {
            withAnimation(.snappy(duration: 0.2)) { mode = value }
        } label: {
            HStack(spacing: 6) {
                Text(title).font(Theme.title)
                if let hint { Text(hint).font(Theme.monoSmall) }
            }
            .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
            .padding(.horizontal, 12)
            .frame(height: 26)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Theme.accentGradient)
                        .accentGlow(cornerRadius: 7)
                        .matchedGeometryEffect(id: "selected", in: selection)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
