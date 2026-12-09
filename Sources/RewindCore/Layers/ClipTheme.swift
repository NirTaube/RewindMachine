import CoreGraphics
import CoreText
import Foundation
import Observation

/// A named style for clips: colors and the typeface for titles, captions and lower
/// thirds. Saved inside each clip it's applied to, so editing or deleting a theme later
/// never changes a clip already styled. People and the AI can make new ones.
public struct ClipTheme: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    /// "#RRGGBB" or "#RRGGBBAA".
    public var text: String
    public var accent: String
    public var accentEnd: String
    public var box: String
    public var highlight: String
    /// A font's PostScript name, e.g. "AvenirNextCondensed-Heavy". Nil is the system font.
    public var font: String?
    /// Titles in capitals (broadcast style).
    public var uppercaseTitles: Bool

    public init(id: String, name: String, text: String, accent: String, accentEnd: String, box: String,
                highlight: String, font: String? = nil, uppercaseTitles: Bool = false) {
        self.id = id
        self.name = name
        self.text = text
        self.accent = accent
        self.accentEnd = accentEnd
        self.box = box
        self.highlight = highlight
        self.font = font
        self.uppercaseTitles = uppercaseTitles
    }

    public var look: ClipLook {
        var look = ClipLook.rewind
        look.text = Self.color(text) ?? look.text
        look.accent = Self.color(accent) ?? look.accent
        look.accentEnd = Self.color(accentEnd) ?? look.accentEnd
        look.box = Self.color(box) ?? look.box
        look.highlight = Self.color(highlight) ?? look.highlight
        look.fontName = font
        look.uppercaseTitles = uppercaseTitles
        return look
    }

    /// "#8B5CFF" or "#0A0B0FB8" as an sRGB color; nil when it doesn't read.
    public static func color(_ hex: String) -> CGColor? {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
        let rgba = s.count == 6 ? (v << 8) | 0xFF : v
        func c(_ shift: UInt64) -> CGFloat { CGFloat((rgba >> shift) & 0xFF) / 255 }
        return CGColor(srgbRed: c(24), green: c(16), blue: c(8), alpha: c(0))
    }

    /// Why a theme can't be used (a color that doesn't read, a font that isn't installed), or nil.
    public var problem: String? {
        for (name, value) in [("text", text), ("accent", accent), ("accentEnd", accentEnd), ("box", box), ("highlight", highlight)]
        where Self.color(value) == nil {
            return "\(name) must be a color like #FFB547, not \(value)"
        }
        if let font, ClipLook.installedFont(font) == nil { return "the font \(font) isn't installed on this Mac" }
        return nil
    }

    // MARK: Built in

    public static let rewind = ClipTheme(id: "rewind", name: "Rewind", text: "#F4F6FB", accent: "#8B5CFF",
                                         accentEnd: "#38D6FF", box: "#0A0B0FB8", highlight: "#FFB547")
    public static let builtIn: [ClipTheme] = [
        rewind,
        ClipTheme(id: "broadcast", name: "Broadcast", text: "#FFFFFF", accent: "#D7263D", accentEnd: "#1B3A8C",
                  box: "#0B1F4BD9", highlight: "#FFD23F", font: "AvenirNextCondensed-Heavy", uppercaseTitles: true),
        ClipTheme(id: "retro-vhs", name: "Retro VHS", text: "#F2F2F2", accent: "#FF3EA5", accentEnd: "#00E5FF",
                  box: "#00000099", highlight: "#FFF200", font: "Menlo-Bold", uppercaseTitles: true),
        ClipTheme(id: "clean", name: "Clean", text: "#FFFFFF", accent: "#FFFFFF", accentEnd: "#D0D0D0",
                  box: "#0000008C", highlight: "#FFFFFF"),
        ClipTheme(id: "neon", name: "Neon", text: "#F6F7FF", accent: "#39FF14", accentEnd: "#FF00E5",
                  box: "#0B0014B3", highlight: "#39FF14", font: "Futura-Bold"),
        ClipTheme(id: "documentary", name: "Documentary", text: "#FAF7F0", accent: "#C8A45D", accentEnd: "#8B6B2E",
                  box: "#11111199", highlight: "#C8A45D", font: "Georgia-Bold"),
    ]
}

/// Built-in themes plus the ones people and the AI made, saved in Application Support.
@MainActor
@Observable
public final class ClipThemes {
    public private(set) var custom: [ClipTheme] = []
    @ObservationIgnored private let fileURL: URL

    public static var defaultURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appending(path: "RewindMachine/Themes.json")
    }

    public init(fileURL: URL = ClipThemes.defaultURL) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode([ClipTheme].self, from: data) {
            custom = saved
        }
    }

    public var all: [ClipTheme] { ClipTheme.builtIn + custom }

    /// By id or by name, case ignored.
    public func theme(_ key: String) -> ClipTheme? {
        let k = key.lowercased()
        return all.first { $0.id == k || $0.name.lowercased() == k }
    }

    /// Adds or replaces a custom theme. Built-in ids can't be replaced.
    public func save(_ theme: ClipTheme) throws {
        guard !ClipTheme.builtIn.contains(where: { $0.id == theme.id }) else {
            throw ActionError.invalidArgument("name", "\(theme.name) is a built-in theme; pick another name")
        }
        custom.removeAll { $0.id == theme.id }
        custom.append(theme)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(custom).write(to: fileURL, options: .atomic)
    }

    public func remove(_ id: String) {
        custom.removeAll { $0.id == id }
        try? JSONEncoder().encode(custom).write(to: fileURL, options: .atomic)
    }

    /// "90s Sports Broadcast" → "90s-sports-broadcast".
    nonisolated public static func slug(_ name: String) -> String {
        let parts = name.lowercased().split { !$0.isLetter && !$0.isNumber }
        return parts.isEmpty ? "theme" : parts.joined(separator: "-")
    }
}
