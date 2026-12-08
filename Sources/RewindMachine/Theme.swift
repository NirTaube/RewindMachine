import SwiftUI

/// Design tokens. Placeholder values until the Figma design lands; keep every color,
/// radius and spacing the UI uses here so swapping in the Figma tokens is one file.
enum Theme {
    static let background = Color(red: 0.05, green: 0.05, blue: 0.07)
    static let surface = Color.white.opacity(0.06)
    static let stroke = Color.white.opacity(0.12)
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.6)

    /// The "rewind" accent: a hot magenta to amber sweep.
    static let accent = Color(red: 1.0, green: 0.27, blue: 0.55)
    static let accentGradient = LinearGradient(
        colors: [Color(red: 1.0, green: 0.27, blue: 0.55), Color(red: 1.0, green: 0.62, blue: 0.2)],
        startPoint: .leading, endPoint: .trailing)
    static let selection = Color(red: 1.0, green: 0.27, blue: 0.55).opacity(0.28)

    static let radius: CGFloat = 14
    static let smallRadius: CGFloat = 8
    static let spacing: CGFloat = 12

    static let timecodeFont = Font.system(.title3, design: .monospaced).weight(.semibold)
}
