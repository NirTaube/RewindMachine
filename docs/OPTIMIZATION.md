# Rewind Machine: performance guide

Goal: open a video instantly, scrub without lag, mark in/out on the exact frame, and export a clip in about a second. Everything below uses AVFoundation only. No third-party video libraries, no FFmpeg.

Target: macOS 15+, SwiftUI, Swift 6. (macOS 15 gives the async `AVAssetExportSession.export(to:as:)`.)

## The five rules

1. **Never re-encode when you don't have to.** Default export is passthrough (copies compressed samples, no decode/encode). It is 10x to 100x faster than a re-encode and loses zero quality.
2. **Scrub loose, land exact.** While the playhead is being dragged, seek with tolerance so the decoder snaps to nearby frames. When the drag ends, do one exact seek.
3. **Never block the main thread on media.** Load asset properties with the async `load(...)` API. Generate thumbnails off the main actor.
4. **Thumbnails are small and cached.** Ask for the pixel size you draw, never full frames.
5. **One player, reused.** Swap `AVPlayerItem`s; don't rebuild the player or the view per clip.

## 1. Opening a file

```swift
let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
let (duration, tracks) = try await asset.load(.duration, .tracks)
let video = try await asset.loadTracks(withMediaType: .video).first
let fps = try await video?.load(.nominalFrameRate) ?? 30
```

`PreferPreciseDurationAndTiming` costs a little at open but is required for frame-accurate in/out points.

## 2. Scrubbing and frame stepping

```swift
// during drag: fast, approximate. Coalesce: don't queue a new seek while one is in flight.
func scrub(to t: CMTime) {
    pending = t
    guard !isSeeking else { return }
    isSeeking = true
    player.seek(to: t, toleranceBefore: .positiveInfinity, toleranceAfter: .positiveInfinity) { [weak self] _ in
        self?.isSeeking = false
        if let p = self?.pending, p != t { self?.scrub(to: p) }
    }
}
// on drag end, and for marking in/out: exact
player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
// arrow keys (one frame):
player.currentItem?.step(byCount: ±1)
```

The seek coalescing is the single biggest scrubbing win: without it, seeks pile up and the playhead lags behind the mouse.

Time display: store everything as `CMTime` with the track's timescale. Never round-trip through `Double` for in/out points, or clips drift by a frame.

## 3. Timeline thumbnails (filmstrip)

```swift
let gen = AVAssetImageGenerator(asset: asset)
gen.maximumSize = CGSize(width: 160 * scale, height: 90 * scale) // only what we draw
gen.appliesPreferredTrackTransform = true
gen.requestedTimeToleranceBefore = .positiveInfinity // filmstrip: nearest keyframe is fine, much faster
gen.requestedTimeToleranceAfter = .positiveInfinity
for await result in gen.images(for: times) {
    if let image = try? result.image { cache[result.requestedTime] = image }
}
```

- Use `NSCache` keyed by time; generate only the strip visible on screen; cancel the task when the file changes.
- For the clip sidebar, generate one thumbnail per clip at its in-point with zero tolerance (exact frame), and cache it with the clip.

## 4. Exporting a clip (the hot path)

```swift
let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough)!
session.timeRange = CMTimeRange(start: inPoint, end: outPoint)
try await session.export(to: outURL, as: .mov) // or .mp4 if the source codec allows it
```

**Passthrough and frame accuracy.** Passthrough can only cut cleanly on keyframes for the *start* of a clip. AVFoundation handles a non-keyframe start by writing an edit list, so the clip *plays* from the exact frame in QuickTime, Final Cut, Safari, etc. Some tools that ignore edit lists will show a few extra frames before the in-point. Offer two modes:

| Mode | Preset | Speed | Accuracy |
|---|---|---|---|
| Fast (default) | `AVAssetExportPresetPassthrough` | near disk speed | exact in players that respect edit lists |
| Exact re-encode | `AVAssetExportPresetHEVCHighestQuality` (hardware encoder) | ~realtime or faster on Apple silicon | exact everywhere |

Don't build smart-render (re-encode only the first GOP, passthrough the rest). It is a lot of `AVAssetWriter` code for a small gain over edit lists. Revisit only if users complain about a specific tool.

Other export rules:
- Run exports in a serial `Task` queue so two exports don't fight for the media engine; show progress from `session.states(updateInterval:)`.
- Write to a temp file in the same volume, then `FileManager.replaceItemAt` / move into place so a crash never leaves a half-written clip.
- Check `AVAssetExportSession.compatibility(ofExportPreset:with:outputFileType:)` before export; fall back to the re-encode preset if passthrough can't write the chosen container.

## 5. The clip sidebar

- A clip is just `{ id, sourceURL (bookmark), inPoint: CMTime, outPoint: CMTime, thumbnail }`. Store it in a small JSON file (`Codable`). No database.
- Clips are virtual until exported: making a clip costs nothing. Previewing a clip = set the player item's `forwardPlaybackEndTime` and seek to the in-point. No composition, no export.
- Use `List`/`LazyVStack` so offscreen rows and thumbnails aren't built.

## 6. Things to skip (YAGNI)

- Metal/custom video rendering: `AVPlayerView`/`AVPlayerLayer` is already hardware-accelerated.
- FFmpeg or any third-party media framework.
- A custom decoder pipeline (`AVAssetReader`) for scrubbing: tolerant seeks + `step(byCount:)` are enough.
- Multi-track timelines, transitions, effects. This is a clipper.

## 7. How to measure

- Instruments: *Time Profiler* + *os_signpost* around open, first-frame, seek, and export.
- Targets on an M-series Mac with a 1080p/4K H.264/HEVC file:
  - open to first frame: < 150 ms
  - scrub: playhead never more than one seek behind the mouse
  - passthrough export of a 30 s clip: < 1 s
- Add an `XCTest` that exports a 2 s passthrough clip from a bundled sample and asserts the output duration matches within one frame.

Sources: [AVAssetExportSession](https://developer.apple.com/documentation/avfoundation/avassetexportsession), [Export presets](https://developer.apple.com/documentation/avfoundation/export-presets), [Implementing trimming in a macOS player](https://developer.apple.com/documentation/avkit/implementing-trimming-in-a-macos-player), [Creating images from a video asset](https://developer.apple.com/documentation/avfoundation/creating-images-from-a-video-asset), [WWDC22: Create a more responsive media app](https://developer.apple.com/videos/play/wwdc2022/110379)
