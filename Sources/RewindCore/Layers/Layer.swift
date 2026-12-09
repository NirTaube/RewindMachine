import CoreMedia
import Foundation

/// A `CMTime` that saves without drift (value/timescale), for layer and caption times.
public struct StoredTime: Codable, Hashable, Sendable {
    public var value: Int64
    public var timescale: Int32

    public init(_ time: CMTime) {
        if time.isNumeric, time.timescale > 0 {
            value = time.value
            timescale = time.timescale
        } else {
            value = 0
            timescale = 600
        }
    }

    public var time: CMTime { CMTime(value: value, timescale: timescale) }
}

/// Where on the frame a layer sits.
public enum Placement: String, Codable, Sendable, CaseIterable {
    case top, center, bottom, topLeft, topRight, bottomLeft, bottomRight
}

/// Words or a picture baked into a clip. Times are relative to the clip's In, so
/// trimming the clip's start keeps a title on the same moment of the clip. Layers only
/// change pixels on export (Exact); the source file is never touched.
public struct Layer: Codable, Sendable, Equatable, Identifiable {
    public enum TextStyle: String, Codable, Sendable, CaseIterable {
        /// Big centered words: a title card or an end card.
        case title
        /// Name and role in a bar at the bottom left.
        case lowerThird
        /// A short label in a pill ("Watch the keeper").
        case callout
    }

    public enum CaptionStyle: String, Codable, Sendable, CaseIterable {
        /// White on a dark box, like subtitles.
        case classic
        /// Large, heavy, outlined words for social video.
        case bold
        /// Each word lights up as it's said.
        case karaoke
    }

    public enum Content: Codable, Sendable, Equatable {
        case text(String, style: TextStyle, placement: Placement)
        case captions([CaptionCue], style: CaptionStyle)
        /// `width` is a share of the frame's width (0.05...1).
        case image(path: String, placement: Placement, width: Double, opacity: Double)
    }

    public var id: UUID
    public var content: Content
    /// From the clip's In. Nil end means until the clip ends.
    public var start: StoredTime
    public var end: StoredTime?

    public init(id: UUID = UUID(), _ content: Content, start: CMTime = .zero, end: CMTime? = nil) {
        self.id = id
        self.content = content
        self.start = StoredTime(max(.zero, start))
        self.end = end.map(StoredTime.init)
    }

    public var kind: String {
        switch content {
        case .text: "text"
        case .captions: "captions"
        case .image: "image"
        }
    }

    /// When it shows inside a clip of `duration`.
    public func range(in duration: CMTime) -> CMTimeRange {
        let s = min(start.time, duration)
        let e = end.map { min(max($0.time, s), duration) } ?? duration
        return CMTimeRange(start: s, end: e)
    }
}

/// One caption on screen: a line or two of what is said, with each word's timing for
/// karaoke. Times are relative to the clip's In.
public struct CaptionCue: Codable, Sendable, Equatable {
    public struct Word: Codable, Sendable, Equatable {
        public var text: String
        public var start: StoredTime
        public var end: StoredTime
        public init(_ text: String, start: CMTime, end: CMTime) {
            self.text = text
            self.start = StoredTime(start)
            self.end = StoredTime(end)
        }
    }

    public var words: [Word]
    public var start: StoredTime
    public var end: StoredTime

    public init(words: [Word], start: CMTime, end: CMTime) {
        self.words = words
        self.start = StoredTime(start)
        self.end = StoredTime(max(start, end))
    }

    public var text: String { words.map(\.text).joined(separator: " ") }
}
