import CoreGraphics
import CoreText

/// How layers look when burned into a clip: the built-in "Rewind" clip theme. This
/// styles exported video, not the app, so it is separate from the app's `Theme.swift`.
/// Clip themes people pick or the AI makes (A6) replace these values.
public struct ClipLook: @unchecked Sendable { // CGColors are immutable
    public var text: CGColor
    public var accent: CGColor
    public var accentEnd: CGColor
    /// Behind captions, callouts and lower thirds.
    public var box: CGColor
    public var shadow: CGColor
    /// Karaoke's spoken-word color and bold captions' fill.
    public var highlight: CGColor
    /// A PostScript font name; nil is the system font.
    public var fontName: String? = nil
    public var uppercaseTitles = false

    public static let rewind = ClipLook(
        text: CGColor(srgbRed: 0.957, green: 0.965, blue: 0.984, alpha: 1),
        accent: CGColor(srgbRed: 0.545, green: 0.361, blue: 1, alpha: 1),
        accentEnd: CGColor(srgbRed: 0.220, green: 0.839, blue: 1, alpha: 1),
        box: CGColor(srgbRed: 0.039, green: 0.043, blue: 0.059, alpha: 0.72),
        shadow: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.6),
        highlight: CGColor(srgbRed: 1, green: 0.710, blue: 0.278, alpha: 1)
    )

    /// The theme's font at `size`, or the system font, heavy or regular.
    func font(_ size: CGFloat, heavy: Bool) -> CTFont {
        if let fontName, let font = Self.installedFont(fontName, size: size) { return font }
        return Self.font(size, heavy: heavy)
    }

    /// The font named `name` if it is installed (Core Text substitutes silently otherwise).
    static func installedFont(_ name: String, size: CGFloat = 12) -> CTFont? {
        let font = CTFontCreateWithName(name as CFString, size, nil)
        let actual = CTFontCopyPostScriptName(font) as String
        return actual.caseInsensitiveCompare(name) == .orderedSame ? font : nil
    }

    /// The system font at `size`, heavy or regular.
    static func font(_ size: CGFloat, heavy: Bool) -> CTFont {
        let base = CTFontCreateUIFontForLanguage(heavy ? .emphasizedSystem : .system, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        guard heavy else { return base }
        let traits: [String: Any] = [kCTFontWeightTrait as String: 0.62] // heavy
        let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontTraitsAttribute as String: traits] as CFDictionary)
        return CTFontCreateCopyWithAttributes(base, size, nil, descriptor)
    }
}
