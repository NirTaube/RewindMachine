import CoreMedia
import Foundation

/// A clip is virtual: a source file plus an in/out range. Making one costs nothing.
/// Times stay `CMTime` (never `Double`) so in/out points never drift by a frame.
public struct Clip: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var source: SourceRef
    public var inPoint: CMTime
    public var outPoint: CMTime
    public var createdAt: Date
    /// Set once the clip has been exported to disk.
    public var exportedURL: URL?
    /// Titles, captions and pictures burned in on export.
    public var layers: [Layer]
    /// How those layers look. Nil is the built-in Rewind theme.
    public var theme: ClipTheme?
    /// A crop to another shape (9:16, 1:1…) that follows the subject. Nil keeps the source's.
    public var reframe: Reframe?

    public init(
        id: UUID = UUID(),
        name: String,
        source: SourceRef,
        inPoint: CMTime,
        outPoint: CMTime,
        createdAt: Date = .now,
        exportedURL: URL? = nil,
        layers: [Layer] = [],
        theme: ClipTheme? = nil,
        reframe: Reframe? = nil
    ) {
        self.id = id
        self.name = name
        self.source = source
        self.inPoint = min(inPoint, outPoint)
        self.outPoint = max(inPoint, outPoint)
        self.createdAt = createdAt
        self.exportedURL = exportedURL
        self.layers = layers
        self.theme = theme
        self.reframe = reframe
    }

    public var timeRange: CMTimeRange { CMTimeRange(start: inPoint, end: outPoint) }
    /// Export has to draw new pixels: layers or a reframe.
    public var needsRender: Bool { !layers.isEmpty || reframe != nil }
    /// The colors and font its layers are drawn with.
    public var look: ClipLook { theme?.look ?? .rewind }
    public var duration: CMTime { outPoint - inPoint }
}

/// A source video. Keeps a bookmark so clips survive the file being moved or renamed.
public struct SourceRef: Codable, Equatable, Sendable {
    public var url: URL
    public var bookmark: Data?

    public init(url: URL) {
        self.url = url
        self.bookmark = try? url.bookmarkData()
    }

    /// The current location of the file, following the bookmark if it moved.
    /// Called from view bodies (sidebar rows, drag), so the common case is a stat, not a bookmark lookup.
    public func resolve() -> URL {
        // shortcut: trusts a file still at the original path, even if a different file replaced it; fine for a clipper.
        guard let bookmark, !FileManager.default.fileExists(atPath: url.path) else { return url }
        var stale = false
        return (try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)) ?? url
    }
}

// CMTime is not Codable in the SDK. Store it losslessly as value/timescale/flags/epoch.
extension Clip {
    private enum CodingKeys: String, CodingKey {
        case id, name, source, inPoint, outPoint, createdAt, exportedURL, layers, theme, reframe
    }

    private struct ClipTime: Codable {
        var value: Int64
        var timescale: Int32
        var flags: UInt32
        var epoch: Int64

        init(_ t: CMTime) {
            value = t.value; timescale = t.timescale; flags = t.flags.rawValue; epoch = t.epoch
        }
        var time: CMTime {
            CMTime(value: value, timescale: timescale, flags: CMTimeFlags(rawValue: flags), epoch: epoch)
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(UUID.self, forKey: .id),
            name: try c.decode(String.self, forKey: .name),
            source: try c.decode(SourceRef.self, forKey: .source),
            inPoint: try c.decode(ClipTime.self, forKey: .inPoint).time,
            outPoint: try c.decode(ClipTime.self, forKey: .outPoint).time,
            createdAt: try c.decode(Date.self, forKey: .createdAt),
            exportedURL: try c.decodeIfPresent(URL.self, forKey: .exportedURL),
            layers: try c.decodeIfPresent([Layer].self, forKey: .layers) ?? [],
            theme: try c.decodeIfPresent(ClipTheme.self, forKey: .theme),
            reframe: try c.decodeIfPresent(Reframe.self, forKey: .reframe)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(source, forKey: .source)
        try c.encode(ClipTime(inPoint), forKey: .inPoint)
        try c.encode(ClipTime(outPoint), forKey: .outPoint)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(exportedURL, forKey: .exportedURL)
        if !layers.isEmpty { try c.encode(layers, forKey: .layers) }
        try c.encodeIfPresent(theme, forKey: .theme)
        try c.encodeIfPresent(reframe, forKey: .reframe)
    }
}
