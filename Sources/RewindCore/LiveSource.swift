@preconcurrency import AVFoundation
import CoreGraphics

/// Something to record live: a display (ScreenCaptureKit) or a camera or capture card
/// (AVFoundation).
public enum LiveSource: Hashable, Sendable {
    case display(CGDirectDisplayID)
    case device(uniqueID: String)
}

public struct LiveSourceOption: Identifiable, Hashable, Sendable {
    public enum Kind: Sendable { case display, camera }
    public let source: LiveSource
    public let name: String
    /// Pixel size, e.g. "3024×1964".
    public let detail: String
    public let kind: Kind
    public var id: LiveSource { source }
}

public struct AudioInputOption: Identifiable, Hashable, Sendable {
    public let uniqueID: String
    public let name: String
    public var id: String { uniqueID }
}

/// What can be recorded right now. All of it is cheap and synchronous, so the picker
/// can list it on open.
public enum LiveSources {
    /// From CoreGraphics, so listing displays doesn't ask for screen recording permission.
    /// That prompt only comes when recording starts.
    public static func displays() -> [LiveSourceOption] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        var external = 0
        return ids.prefix(Int(count)).compactMap { id in
            // A display mirroring another one shows the same pixels: list it once.
            if CGDisplayIsInMirrorSet(id) != 0, CGDisplayMirrorsDisplay(id) != kCGNullDirectDisplay { return nil }
            let mode = CGDisplayCopyDisplayMode(id)
            let w = mode?.pixelWidth ?? CGDisplayPixelsWide(id)
            let h = mode?.pixelHeight ?? CGDisplayPixelsHigh(id)
            let builtIn = CGDisplayIsBuiltin(id) != 0
            if !builtIn { external += 1 }
            let name = builtIn ? "Built-in Display" : (external == 1 ? "External Display" : "External Display \(external)")
            return LiveSourceOption(source: .display(id), name: name, detail: "\(w)×\(h)", kind: .display)
        }
    }

    /// Built-in, Continuity and USB cameras, and capture cards (they show up as external video devices).
    public static func cameras() -> [LiveSourceOption] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .continuityCamera, .external],
            mediaType: .video, position: .unspecified)
        return discovery.devices.map { device in
            let size = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
            return LiveSourceOption(source: .device(uniqueID: device.uniqueID), name: device.localizedName,
                                    detail: "\(size.width)×\(size.height)", kind: .camera)
        }
    }

    public static func microphones() -> [AudioInputOption] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
        return discovery.devices.map { AudioInputOption(uniqueID: $0.uniqueID, name: $0.localizedName) }
    }

    /// The audio to record with a camera or capture card: the card's own audio device
    /// when it has one (they share a name), otherwise the system's default microphone.
    public static func defaultAudio(for camera: LiveSourceOption, in microphones: [AudioInputOption]) -> String? {
        let name = camera.name.lowercased()
        if let match = microphones.first(where: { $0.name.lowercased() == name || $0.name.lowercased().contains(name) }) {
            return match.uniqueID
        }
        return AVCaptureDevice.default(for: .audio)?.uniqueID
    }
}
