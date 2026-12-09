@preconcurrency import AVFoundation
import CoreGraphics
import Observation

/// Something to record live: a display (ScreenCaptureKit) or a camera or capture card
/// (AVFoundation).
public enum LiveSource: Hashable, Sendable {
    case display(CGDirectDisplayID)
    case device(uniqueID: String)
}

/// A size and frame rate a camera or capture card can deliver, e.g. 1920×1080 at 59.94.
public struct LiveFormat: Hashable, Sendable, Identifiable {
    public let width: Int
    public let height: Int
    public let fps: Double

    public init(width: Int, height: Int, fps: Double) {
        self.width = width
        self.height = height
        self.fps = fps
    }

    public var id: String { "\(width)x\(height)@\(fps)" }

    /// "1920×1080 · 60 fps", or "· 59.94 fps" for broadcast rates.
    public var label: String {
        let rate = abs(fps - fps.rounded()) < 0.01 ? "\(Int(fps.rounded()))" : String(format: "%.2f", fps)
        return "\(width)×\(height) · \(rate) fps"
    }

    /// Every size and top frame rate a device offers, biggest and fastest first.
    static func all(of device: AVCaptureDevice) -> [LiveFormat] {
        var seen = Set<LiveFormat>()
        for format in device.formats {
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            for range in format.videoSupportedFrameRateRanges where range.maxFrameRate > 0 {
                let fps = (range.maxFrameRate * 100).rounded() / 100
                seen.insert(LiveFormat(width: Int(size.width), height: Int(size.height), fps: fps))
            }
        }
        return seen.sorted { ($0.width * $0.height, $0.fps) > ($1.width * $1.height, $1.fps) }
    }

    /// The device format and frame duration that deliver this, preferring the encoder's own
    /// pixel format (4:2:0 bi-planar) so nothing is converted on the way in.
    func match(in device: AVCaptureDevice) -> (AVCaptureDevice.Format, CMTime)? {
        let preferred: [FourCharCode] = [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                         kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        let candidates = device.formats.compactMap { format -> (AVCaptureDevice.Format, CMTime, Bool)? in
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            guard Int(size.width) == width, Int(size.height) == height,
                  let range = format.videoSupportedFrameRateRanges.first(where: { abs($0.maxFrameRate - fps) < 0.02 })
            else { return nil }
            let subtype = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            return (format, range.minFrameDuration, preferred.contains(subtype))
        }
        guard let best = candidates.first(where: \.2) ?? candidates.first else { return nil }
        return (best.0, best.1)
    }
}

public struct LiveSourceOption: Identifiable, Hashable, Sendable {
    public enum Kind: Sendable { case display, camera, captureCard }
    public let source: LiveSource
    public let name: String
    /// Pixel size now, e.g. "3024×1964".
    public let detail: String
    public let kind: Kind
    /// Sizes and frame rates to pick from. Empty for displays.
    public let formats: [LiveFormat]
    /// The device's own audio: the card's audio device, or the same device when it carries
    /// sound itself (muxed). Nil when it has none.
    public let audioID: String?
    public var id: LiveSource { source }
    public var isDevice: Bool { kind != .display }
}

public struct AudioInputOption: Identifiable, Hashable, Sendable {
    public let uniqueID: String
    public let name: String
    public var id: String { uniqueID }
}

/// What can be recorded right now. All of it is cheap and synchronous.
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
            return LiveSourceOption(source: .display(id), name: name, detail: "\(w)×\(h)", kind: .display,
                                    formats: [], audioID: nil)
        }
    }

    /// Built-in, Continuity and USB cameras, and capture cards. Cards show up as external
    /// video devices, or as muxed devices that carry picture and sound together.
    public static func cameras() -> [LiveSourceOption] {
        let audio = audioDevices()
        return videoDevices().map { device in
            let size = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
            let card = isCaptureCard(device)
            let kind: LiveSourceOption.Kind = card ? .captureCard : .camera
            var detail = "\(size.width)×\(size.height)"
            if device.deviceType == .continuityCamera { detail = "iPhone · " + detail }
            return LiveSourceOption(source: .device(uniqueID: device.uniqueID), name: device.localizedName,
                                    detail: detail, kind: kind, formats: LiveFormat.all(of: device),
                                    audioID: ownAudio(of: device, in: audio))
        }
    }

    public static func microphones() -> [AudioInputOption] {
        audioDevices().map { AudioInputOption(uniqueID: $0.uniqueID, name: $0.localizedName) }
    }

    /// The audio to record with a camera or card: its own sound when it has some, otherwise
    /// the system's default microphone for a camera, and none for a card (its picture is
    /// usually a game or a feed, and a room mic over it is rarely wanted).
    public static func defaultAudio(for option: LiveSourceOption) -> String? {
        if let own = option.audioID { return own }
        return option.kind == .camera ? AVCaptureDevice.default(for: .audio)?.uniqueID : nil
    }

    // MARK: Discovery

    static func videoDevices() -> [AVCaptureDevice] {
        let video = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .continuityCamera, .external],
            mediaType: .video, position: .unspecified).devices
        let muxed = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external], mediaType: .muxed, position: .unspecified).devices
        var seen = Set<String>()
        return (video + muxed).filter { seen.insert($0.uniqueID).inserted && !$0.isSuspended }
    }

    static func audioDevices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio,
                                         position: .unspecified).devices
    }

    /// Capture cards and HDMI/SDI grabbers, as opposed to webcams. They don't say so, so
    /// this goes by what they're called and by carrying muxed media.
    static func isCaptureCard(_ device: AVCaptureDevice) -> Bool {
        if device.hasMediaType(.muxed) { return true }
        guard device.deviceType == .external else { return false }
        let text = (device.localizedName + " " + device.manufacturer + " " + device.modelID).lowercased()
        let words = ["capture", "elgato", "cam link", "hd60", "4k60", "game capture", "avermedia", "live gamer",
                     "blackmagic", "ultrastudio", "decklink", "magewell", "usb capture", "hdmi", "sdi",
                     "atomos", "aja", "razer ripsaw", "corsair", "video grabber", "usb video"]
        return words.contains { text.contains($0) }
    }

    /// A card's audio is a separate device with the same name, or the same model, or a name
    /// that contains the other ("Cam Link 4K" and "Cam Link 4K Audio").
    static func ownAudio(of device: AVCaptureDevice, in audio: [AVCaptureDevice]) -> String? {
        if device.hasMediaType(.muxed) || device.hasMediaType(.audio) { return device.uniqueID }
        guard device.deviceType == .external else { return nil }
        let name = device.localizedName.lowercased()
        let match = audio.first { $0.localizedName.lowercased() == name }
            ?? audio.first { !device.modelID.isEmpty && $0.modelID == device.modelID && $0.manufacturer == device.manufacturer }
            ?? audio.first {
                let other = $0.localizedName.lowercased()
                return other.contains(name) || (name.count > 4 && name.contains(other) && other.count > 4)
            }
        return match?.uniqueID
    }
}

/// Keeps the list of cameras, capture cards and microphones current as they are plugged in
/// and unplugged. The Go Live picker reads it, so a card shows up the moment it's connected.
@MainActor
@Observable
public final class LiveDeviceMonitor {
    public private(set) var displays: [LiveSourceOption] = []
    public private(set) var cameras: [LiveSourceOption] = []
    public private(set) var microphones: [AudioInputOption] = []
    /// The newest device that was plugged in, so the picker can point it out.
    public private(set) var justConnected: String?

    @ObservationIgnored private var observers: [any NSObjectProtocol] = []

    public init() {
        refresh()
        let center = NotificationCenter.default
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            let connected = name == AVCaptureDevice.wasConnectedNotification
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let id = (note.object as? AVCaptureDevice)?.uniqueID
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.refresh()
                    if connected { self.justConnected = id }
                }
            })
        }
    }

    /// Displays have no plug notification outside AppKit; the picker refreshes on open.
    public func refresh() {
        let displays = LiveSources.displays()
        let cameras = LiveSources.cameras()
        let microphones = LiveSources.microphones()
        if displays != self.displays { self.displays = displays }
        if cameras != self.cameras { self.cameras = cameras }
        if microphones != self.microphones { self.microphones = microphones }
    }

    public var all: [LiveSourceOption] { displays + cameras }
}
