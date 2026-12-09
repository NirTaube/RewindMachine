import SwiftUI

/// Design tokens, 1:1 with the Figma variables in the "Rewind Machine" file
/// (https://www.figma.com/design/Ro7SUBoO9Tm9gh2nbxMXeU). Every color, gradient, radius,
/// spacing, font and shadow the UI uses comes from here.
enum Theme {
    // MARK: Surfaces

    static let background = Color(hex: 0x0A0B0F)
    /// Panels that sit on the background (sidebar rows, secondary buttons).
    static let surfaceRaised = Color(hex: 0x1A1D25)
    /// Wells: the stage, the waveform lane, the status bar.
    static let surfaceInset = Color(hex: 0x07080B)
    static let stroke = Color(hex: 0x262A34)
    static let strokeStrong = Color(hex: 0x3A3F4C)

    /// Vertical sheen for the big panels (title bar, sidebar, transport, timeline).
    static let titleBarFill = LinearGradient(colors: [Color(hex: 0x171A22), Color(hex: 0x101218)],
                                             startPoint: .top, endPoint: .bottom)
    static let sidebarFill = LinearGradient(colors: [Color(hex: 0x14161D), Color(hex: 0x0F1116)],
                                            startPoint: .top, endPoint: .bottom)
    static let transportFill = LinearGradient(colors: [Color(hex: 0x1A1D26), Color(hex: 0x12141B)],
                                              startPoint: .top, endPoint: .bottom)
    static let timelineFill = LinearGradient(colors: [Color(hex: 0x13151C), Color(hex: 0x0E1015)],
                                             startPoint: .top, endPoint: .bottom)

    // MARK: Text

    static let textPrimary = Color(hex: 0xF4F6FB)
    static let textSecondary = Color(hex: 0xA3A9B8)
    static let textTertiary = Color(hex: 0x646B7C)

    // MARK: Accent

    /// The "rewind" accent: violet into cyan.
    static let accent = Color(hex: 0x8B5CFF)
    static let accentEnd = Color(hex: 0x38D6FF)
    static let accentGradient = LinearGradient(colors: [accent, accentEnd],
                                               startPoint: .leading, endPoint: .trailing)
    /// Primary buttons pass through a blue midpoint so the sweep doesn't go grey.
    static let primaryButtonFill = LinearGradient(
        stops: [.init(color: accent, location: 0), .init(color: Color(hex: 0x5A8BFF), location: 0.55),
                .init(color: accentEnd, location: 1)],
        startPoint: .leading, endPoint: .trailing)
    /// Brand mark and drop target: magenta, violet, cyan.
    static let brandGradient = LinearGradient(colors: [clipMagenta, accent, accentEnd],
                                              startPoint: .topLeading, endPoint: .bottomTrailing)
    /// Selected sidebar row.
    static let rowSelectedFill = LinearGradient(colors: [accent.opacity(0.28), accentEnd.opacity(0.08)],
                                                startPoint: .leading, endPoint: .trailing)
    static let rowSelectedStroke = Color(red: 167 / 255, green: 139 / 255, blue: 1).opacity(0.9)

    /// In/out selection on the timeline (amber, so it never fights the accent).
    static let selection = Color(hex: 0xFFB547)
    static let handleFill = LinearGradient(
        colors: [Color(hex: 0xFFD08A), selection, Color(hex: 0xF59A1B)], startPoint: .top, endPoint: .bottom)
    static let handleGrip = Color(red: 90 / 255, green: 54 / 255, blue: 0).opacity(0.7)

    static let success = Color(hex: 0x3DDC97)
    /// A typed timecode that didn't parse.
    static let danger = Color(hex: 0xFF5C72)
    static let clipMagenta = Color(hex: 0xFF4FD8)
    /// Clip markers on the timeline cycle through these.
    static let clipColors: [Color] = [clipMagenta, selection, accent, accentEnd]
    static let playheadGlow = accentEnd.opacity(0.35)
    static let playhead = Color.white

    // MARK: Live (not in the Figma file yet)

    /// Recording red: the LIVE badge, the live edge on the timeline, the Stop button.
    static let live = Color(hex: 0xFF3B5C)
    static let liveGlow = live.opacity(0.55)
    /// The newest second or two of the buffer, still being written and not scrubbable yet.
    static let liveTail = live.opacity(0.16)

    // MARK: Overlays (translucent black and white from the Figma fills)

    /// Outside the in/out range on the timeline.
    static let dim = Color.black.opacity(0.55)
    /// Duration pills on thumbnails and the stage badge.
    static let pillFill = Color.black.opacity(0.65)
    static let hairlineLight = Color.white.opacity(0.08)
    static let hoverFill = Color.white.opacity(0.06)
    static let wellFill = Color.white.opacity(0.04)
    static let track = Color.white.opacity(0.1)
    static let sceneCut = Color.white.opacity(0.55)
    /// Highlight heat strip along the filmstrip (opacity carries the score).
    static let heat = clipMagenta
    static let viewportFill = Color.white.opacity(0.12)
    static let viewportStroke = Color.white.opacity(0.6)
    static let dropShadow = Color.black.opacity(0.4)

    /// The 1 pt inner highlight along the top edge of raised surfaces.
    static func topHighlight(_ opacity: Double, depth: Double = 0.25) -> LinearGradient {
        LinearGradient(colors: [.white.opacity(opacity), .clear], startPoint: .top, endPoint: .init(x: 0.5, y: depth))
    }

    // MARK: Shape and space

    static let radius: CGFloat = 14
    static let mediumRadius: CGFloat = 10
    static let smallRadius: CGFloat = 6
    static let spacing: CGFloat = 16
    static let gap: CGFloat = 12
    static let titleBarHeight: CGFloat = 52
    static let statusBarHeight: CGFloat = 28
    static let sidebarWidth: ClosedRange<CGFloat> = 240...380

    // MARK: Type (Figma text styles; JetBrains Mono in Figma maps to SF Mono)

    static let headline = Font.system(size: 15, weight: .semibold)
    static let title = Font.system(size: 13, weight: .semibold)
    static let body = Font.system(size: 13)
    static let caption = Font.system(size: 11, weight: .medium)
    static let sectionLabel = Font.system(size: 10, weight: .semibold)
    static let timecodeFont = Font.system(size: 11, weight: .medium, design: .monospaced)
    static let timecodeDisplay = Font.system(size: 20, weight: .medium, design: .monospaced)
    static let monoSmall = Font.system(size: 9, design: .monospaced)
}

extension Color {
    /// `Color(hex: 0x8B5CFF)`, sRGB.
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

// MARK: Effects (Figma effect styles)

extension View {
    /// Figma "Glass/Highlight": a 1 pt top highlight and a soft drop shadow.
    func glassHighlight(cornerRadius: CGFloat, highlight: Double = 0.08) -> some View {
        overlay {
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(Theme.topHighlight(highlight), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
    }

    /// Figma "Glow/Accent": violet glow under accent controls, plus a brighter top highlight.
    func accentGlow(cornerRadius: CGFloat, active: Bool = true) -> some View {
        overlay {
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(Theme.topHighlight(0.35, depth: 0.3), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .shadow(color: Theme.accent.opacity(active ? 0.45 : 0), radius: 9, y: 6)
    }
}
