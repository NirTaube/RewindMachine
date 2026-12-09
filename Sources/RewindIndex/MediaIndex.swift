import CoreMedia
import Foundation

/// A `CMTime` that can be saved without drift (value/timescale, like `Clip`).
public struct IndexTime: Codable, Hashable, Sendable, Comparable {
    public var value: Int64
    public var timescale: Int32

    public init(_ time: CMTime) {
        if time.isNumeric, time.timescale > 0 {
            value = time.value
            timescale = time.timescale
        } else {
            value = 0
            timescale = 1
        }
    }

    public var time: CMTime { CMTime(value: value, timescale: timescale) }

    public static func < (a: IndexTime, b: IndexTime) -> Bool { a.time < b.time }
}

/// One transcribed word and when it is said.
public struct Word: Codable, Sendable, Equatable {
    public var text: String
    public var start: IndexTime
    public var end: IndexTime

    public init(_ text: String, start: CMTime, end: CMTime) {
        self.text = text
        self.start = IndexTime(start)
        self.end = IndexTime(end)
    }
}

/// A stretch where a sound class (laughter, applause, cheering…) was heard.
public struct SoundEvent: Codable, Sendable, Equatable {
    /// SoundAnalysis identifier, e.g. "laughter", "applause", "cheering".
    public var label: String
    public var start: IndexTime
    public var end: IndexTime
    /// Highest confidence seen inside the event, 0...1.
    public var confidence: Double

    public init(_ label: String, start: CMTime, end: CMTime, confidence: Double) {
        self.label = label
        self.start = IndexTime(start)
        self.end = IndexTime(end)
        self.confidence = confidence
    }

    /// "dog_bark" → "dog bark".
    public var displayName: String { label.replacingOccurrences(of: "_", with: " ") }
}

/// What Rewind Machine knows about one video: its cuts, what is said and when, the
/// sounds in it and how loud it is. Derived data, cached per file; deleting it loses
/// nothing. A part that hasn't been analyzed yet is nil.
public struct MediaIndex: Codable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var sourcePath: String
    /// `IndexStore.key(for:)` of the file it describes.
    public var key: String
    public var duration: IndexTime
    public var updatedAt: Date

    /// First frame of each new shot.
    public var shots: [IndexTime]?
    public var words: [Word]?
    /// BCP 47 language of the transcript, e.g. "en-US".
    public var language: String?
    public var sounds: [SoundEvent]?
    /// RMS level 0...1, `loudnessPerSecond` values for each second of audio.
    public var loudness: [Float]?
    public var loudnessPerSecond: Int?

    public init(sourcePath: String, key: String, duration: CMTime) {
        version = Self.currentVersion
        self.sourcePath = sourcePath
        self.key = key
        self.duration = IndexTime(duration)
        updatedAt = .now
    }

    public var parts: IndexParts {
        var p: IndexParts = []
        if shots != nil { p.insert(.shots) }
        if words != nil { p.insert(.speech) }
        if sounds != nil { p.insert(.sounds) }
        return p
    }
}

/// Which analyzers to run. Shots read video; speech and sounds share one audio pass.
public struct IndexParts: OptionSet, Sendable, Hashable, CustomStringConvertible {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let shots = IndexParts(rawValue: 1)
    public static let speech = IndexParts(rawValue: 2)
    public static let sounds = IndexParts(rawValue: 4)
    public static let all: IndexParts = [.shots, .speech, .sounds]

    /// Reads "all", or a comma list of "shots", "speech" (or "transcript"), "sounds".
    public init?(text: String) {
        var p: IndexParts = []
        for raw in text.lowercased().split(separator: ",") {
            switch raw.trimmingCharacters(in: .whitespaces) {
            case "all": p.formUnion(.all)
            case "shots", "scenes", "cuts": p.insert(.shots)
            case "speech", "transcript", "words": p.insert(.speech)
            case "sounds", "sound", "audio", "events": p.insert(.sounds)
            default: return nil
            }
        }
        guard !p.isEmpty else { return nil }
        self = p
    }

    public var description: String {
        var names: [String] = []
        if contains(.shots) { names.append("shots") }
        if contains(.speech) { names.append("speech") }
        if contains(.sounds) { names.append("sounds") }
        return names.joined(separator: ", ")
    }
}
