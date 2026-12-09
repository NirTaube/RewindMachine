# Rewind Machine: plan

A native macOS app for cutting clips out of videos, fast. Open a file, scrub, mark in and out, hit **C**, and the clip lands in the sidebar. Export is a lossless copy that takes about a second. It should feel like a precision instrument and look like a piece of polished hardware.

This file is the source of truth for scope and architecture. The performance rules come from [docs/OPTIMIZATION.md](docs/OPTIMIZATION.md) and are binding.

## 1. Product

### Core loop (v1)

1. **Open** a video: drag it onto the window, or ⌘O.
2. **Scrub** the filmstrip timeline, or use J/K/L shuttle and ←/→ frame steps.
3. **Mark** in (I) and out (O). With no marks, a clip is "the last 10 seconds", like instant replay.
4. **Clip it** (C or the big button). The clip appears at the top of the sidebar instantly. It is virtual: no file is written yet.
5. **Review** by clicking a clip in the sidebar. It plays just that range in the main player.
6. **Export** (⌘E, or right-click a clip). Default is *Fast* (lossless passthrough); *Exact* re-encodes with the hardware HEVC encoder. Files go to `~/Movies/Rewind Machine/`. Drag a clip from the sidebar straight into Finder, Slack or Final Cut.

### The "rewind" in Rewind Machine

- **R** jumps back 5 seconds and keeps playing: the instant replay button.
- **Clip with no marks** grabs the 10 seconds before the playhead. Watch, see something good, press C.
- The visual identity leans into it: a rewind glyph, a hot magenta to amber accent, a playhead with a glow.

### Live mode: rewind while recording

**Go Live** (⌥⌘R) records a display, a camera, or a capture card into a rolling buffer on disk (last 5, 10, 30 or 60 minutes). While it records:

- The stage shows the live picture with a red LIVE badge. Space pauses on the moment just captured; R, J, ← and dragging the timeline go back in time. Recording never stops.
- Behind live, the badge shows how far behind ("−0:12.4 · Go Live"). ⇧L, the LIVE button, or dragging to the right edge jumps back to live.
- I and O mark the past or the present. **C** saves the marks (or the 10 seconds before the playhead, or In → now) as a clip file in `~/Movies/Rewind Machine/` and adds it to the sidebar. Live clips are always files, because the buffer they came from rolls away.
- Stop keeps the buffer, so it can still be clipped; Close discards it. Opening a file or a clip while recording switches the editor to it, and "Back to Live" returns.

How it works (`LiveRecorder`, `LiveController`):

- **Capture.** Displays through ScreenCaptureKit (native pixels up to 4K, 60 fps, cursor, optional system audio, Rewind Machine's own window and sound left out). Cameras and capture cards through `AVCaptureSession` with the card's own audio or a microphone.
- **Capture cards.** `LiveDeviceMonitor` keeps cameras, cards and microphones current from `AVCaptureDevice` connect and disconnect notifications, so a card appears in Go Live the moment it is plugged in (and is selected if the picker is open). Cards are told apart from webcams by muxed media or by name (Elgato, Cam Link, AVerMedia, Blackmagic, Magewell…). Each lists its sizes and frame rates (1920×1080 · 59.94 fps); the chosen one is set as the device's active format. A card's sound is matched to it (muxed input, same name, or same model) and recorded by default; cameras default to the system mic.
- **Unplugged mid-recording.** Losing the video device (or a screen stream) stops recording cleanly: open segments are closed, the buffer up to the last frame is kept and can still be clipped, and the app says what happened. Losing only the audio device keeps recording, silent.
- **Segmented writing.** `AVAssetWriter` writes hardware HEVC (keyframe every second, no B-frames) and 16-bit PCM into 2 second `.mov` segments in the temp folder. Each segment's session starts at its first frame and ends at the next segment's first frame, so segments are exactly contiguous. Audio is PCM because AAC priming would click at every boundary. A still screen sends no frames, so the last frame is repeated to keep segments rolling.
- **Preview.** Every frame is enqueued to an `AVSampleBufferDisplayLayer` as it arrives (display immediately), so live has no player latency.
- **The past.** Finished segments are stitched into an `AVMutableComposition` with track inserts only (no media reads) and played by a second `AVPlayer`, separate from the file player. The composition is rebuilt only when the playhead needs a newer segment than it holds. A seek into the newest 2 seconds asks the writer to roll now, so it waits tens of milliseconds, not seconds. Playing behind live that catches up to within 3 seconds hands over to live instead of stuttering.
- **Clipping from live.** The segments the range spans are stitched and exported like any clip: passthrough for Fast, HEVC for Exact. Their files are pinned until the export finishes, so the rolling buffer can't delete them mid-write.

Decision (2026-12-09): ScreenCaptureKit is the one framework beyond AVFoundation, because AVFoundation can no longer capture the screen on macOS 15+. `Support/Info.plist` is linked into the executable (`-sectcreate`, see `Package.swift`) so the camera and microphone prompts work from `swift run`.

### Out of scope

Multi-track editing, transitions, effects, titles, audio mixing, color. This is a clipper, not an editor. No FFmpeg or third-party media libraries. No cloud.

### Later (v2+, only if v1 is solid)

- Batch export of selected clips, and export presets (container, size, "for Slack" under N MB).
- Clip groups per source file, search, and tags in the sidebar.
- Audio waveform under the filmstrip.
- Smart-render (re-encode only the first GOP) **only** if Fast export's edit lists cause real problems in a tool people use. See OPTIMIZATION.md §4.
- Quick Look / Share extension, menu bar quick-clip.

## 2. Platform and stack

| Choice | Decision | Why |
|---|---|---|
| OS | macOS 26 (Tahoe) and later, Apple silicon first | Liquid Glass (`glassEffect`, `.glass` button styles) gives the shiny look natively; 26 includes everything the perf guide needs from 15 (async export, `states(updateInterval:)`). |
| Language | Swift 6.2, strict concurrency | Data-race safety across player, thumbnail and export work. |
| UI | SwiftUI, with `NSViewRepresentable` only for the player layer | Native, fast to iterate, matches Figma components 1:1. |
| Media | AVFoundation only (`AVPlayer`, `AVPlayerLayer`, `AVAssetImageGenerator`, `AVAssetExportSession`) | Hardware decode/encode, no dependencies. |
| Persistence | One `clips.json` in Application Support (`Codable`) | Tiny data, zero setup. No database. |
| Build | Swift Package (`swift build`, `swift run`, `swift test`); Xcode opens `Package.swift` directly | Agents and CI can build without a checked-in `.xcodeproj`. Add an app-bundle target (Xcode project or XcodeGen) in milestone 5 for signing and an icon. |
| Tests | Swift Testing (`@Test`) | Built into the toolchain. |
| AI models | On-device Foundation Models and Apple PCC by default; Claude only as opt-in Director mode with the person's own key | Decided by nir 2026-12-08. Claude is called over plain HTTPS through `KeyedHTTPClient` (2026-12-09), so no Anthropic package was added after all. |

## 3. Architecture

```
Sources/
  RewindCore/            media engine, no SwiftUI
    Clip.swift           Clip + SourceRef (bookmark) models, CMTime everywhere
    ClipStore.swift      @Observable list of clips, JSON persistence
    PlayerController.swift  the one AVPlayer: load, transport, coalesced scrub, exact seek, marks, preview
    Thumbnails.swift     actor: filmstrip (tolerant) and exact frames, NSCache
    ClipExporter.swift   actor (serial): passthrough or HEVC export, temp file then move
    Timecode.swift       HH:MM:SS:FF formatting
    ExportNaming.swift   export file names that never collide
    Waveform.swift       actor: audio peaks for the scrubber lane (low-rate mono decode, cached)
    SceneDetector.swift  actor: hard-cut times, on demand only ("Detect scenes")
    Snapping.swift       the magnet: snap a time to cuts and clip edges
    LiveSource.swift     what can be recorded: displays, cameras, capture cards, microphones
    LiveRecorder.swift   capture (ScreenCaptureKit / AVCaptureSession), rolling 2 s segments, preview
    SegmentWriter.swift  one segment: HEVC + PCM via AVAssetWriter
    LiveBuffer.swift     LiveSegment, SegmentRing (the rolling window), composition stitching
    LiveController.swift live mode state: buffer, playhead, go live, marks, clip from the past
  RewindMachine/         SwiftUI app shell
    RewindMachineApp.swift  scene, menus and every keyboard shortcut
    ContentView.swift    split view, drop target, stage, TransportBar
    ScrubberView.swift   filmstrip timeline, in/out range, playhead
    LiveStage.swift, LiveTransportBar.swift, LiveTimeline.swift, LivePicker.swift  live mode UI
    ClipSidebar.swift    clip list, rows, context menu, drag out
    ExportQueue.swift    UI-side export progress and errors
    PlayerView.swift     AVPlayerLayer host
    Theme.swift          design tokens (the Figma handoff point)
Tests/RewindCoreTests/
```

### Rules that keep it fast

These restate OPTIMIZATION.md; read that for the code.

1. **Never re-encode unless asked.** Fast export is passthrough. `compatibility(ofExportPreset:)` is checked first, falling back to Exact.
2. **Scrub loose, land exact.** Drag = tolerant seeks, coalesced so only one is in flight. Release, mark, or jump = zero-tolerance seek. ←/→ = `step(byCount:)`.
3. **Nothing media-related on the main thread.** Async `load(...)`, thumbnails and export run in actors.
4. **Small cached thumbnails.** Request the drawn pixel size only. Filmstrip uses keyframe tolerance; sidebar rows use one exact in-point frame.
5. **One player.** Opening a file or previewing a clip swaps the `AVPlayerItem`. Clip preview uses `forwardPlaybackEndTime`, not a composition.
6. **Clips are virtual.** Making a clip is an array insert plus a small JSON write.
7. **Time is `CMTime`.** In/out points never round-trip through `Double`.

### Data model

```swift
struct Clip { id, name, source: SourceRef, inPoint: CMTime, outPoint: CMTime, createdAt, exportedURL? }
struct SourceRef { url, bookmark: Data? }  // follows the file if it is moved
```

Clips are newest first. `clips.json` is written atomically on every change; it is a few KB even with hundreds of clips.

### Concurrency

- `PlayerController`, `ClipStore`, `ExportQueue` are `@MainActor @Observable`: they are UI state.
- `Thumbnails` and `ClipExporter` are actors. The exporter actor is the serial export queue.
- Progress flows back via `@Sendable` callbacks hopping to the main actor.

## 4. Keyboard map

| Key | Action |
|---|---|
| Space | Play / pause |
| J / K / L | Reverse (press again for 2x, 4x, 8x) / stop / forward |
| ← / → | Previous / next frame |
| R | Rewind 5 s and keep playing |
| I / O | Mark in / out |
| ⇧-click timeline | Select from the playhead to the click; with marks, move the nearer one (drag to adjust) |
| ⇧I / ⇧O | Go to in / out |
| / | Play the marked range once |
| X | Clear marks |
| C | Make clip (marks, or last 10 s), then clear the marks |
| U | Update the selected clip to the current marks |
| ⌘E | Make clip and export (exports the selected clip if its marks are untouched) |
| ⇧⌘R | Show the last export in Finder |
| ⌘Z | Undo deleting clips |
| ⌘O | Open video |
| ⌫ | Delete selected clips |
| ⌥⌘R | Go live (pick a source) / stop recording |
| ⇧L | Jump back to live |

In live mode, Space, J/K/L, ←/→, R, I/O, ⇧I/⇧O, X, C and ⌘E drive the live buffer instead of the file.

All shortcuts live in the Playback and Clip menus so they are discoverable. While a text field is being edited, plain keys go to the field (`TypingGuard`); Return or Escape ends the edit.

## 5. UI spec (for the Figma thread)

One window, dark only for v1, Liquid Glass chrome.

- **Sidebar (left, 240 to 380 pt):** header "Clips · N". Rows: 80×45 thumbnail with a duration pill, editable name, then one of source filename, export progress bar, or "Exported ✓". Selected row uses the accent selection color. Empty state: scissors glyph, "Mark In (I) and Out (O), then press C."
- **Stage:** video in a 14 pt rounded rect with a 1 pt hairline; the hairline becomes the accent gradient at 3 pt while a file is dragged over. Empty state: rewind glyph in the accent gradient, "Drop a video to start clipping", "or press ⌘O".
- **Scrubber (64 pt tall):** filmstrip tiles edge to edge, in/out range as a translucent accent fill with a gradient border, white playhead with an accent glow.
- **Transport bar (glass capsule):** timecode on the left (monospaced), rewind / frame back / play / frame forward centered, In / Out / **Clip it** on the right. Clip it is the one prominent, tinted glass button.
- **Toolbar:** Open Video, Fast | Exact export toggle.

**Handoff contract:** every color, gradient, radius, spacing and font the UI uses comes from `Theme.swift`. Figma variables should map to those names (`background`, `surface`, `stroke`, `textPrimary`, `textSecondary`, `accent`, `accentGradient`, `selection`, `radius`, `smallRadius`, `spacing`, `timecodeFont`). Add tokens there rather than hardcoding values in views. Component names in Figma should match the Swift views: `ClipRow`, `ClipSidebar`, `ScrubberView`, `TransportBar`, stage empty state.

## 6. Performance budgets

Measured on an M-series Mac with 1080p and 4K H.264/HEVC files, using Instruments (Time Profiler plus `os_signpost` around open, first frame, seek, export).

| Moment | Budget |
|---|---|
| Open to first frame | < 150 ms |
| Scrub | playhead never more than one seek behind the pointer |
| Make clip | < 16 ms (one frame) |
| Fast export of a 30 s clip | < 1 s |
| Sidebar with 500 clips | scrolls at 120 fps, memory flat |
| Live: newest moment you can rewind into | ≤ 2 s behind live (one segment); a pause or step at live waits < 300 ms for the roll |
| Live: capture to preview | one frame (frames go straight to the display layer) |
| Live: rebuild the buffer composition | < 16 ms on the main thread for a 10 min buffer (300 segments); signpost "Rebuild composition" |
| Live: dropped frames while recording 4K60 | 0 on Apple silicon (realtime HEVC, frames dropped rather than queued if the encoder falls behind) |

## 7. Milestones

Each milestone ends with `swift build` and `swift test` green and the app launching via `swift run`.

| # | Milestone | Done when |
|---|---|---|
| 0 | **Scaffold** (this commit) | Package builds; app opens a file, plays, scrubs, marks, makes clips, exports; unit tests for timecode, clip and store. |
| 1 | **Engine hardening** | Export integration test (2 s passthrough clip from a bundled fixture, duration within one frame); signposts on the hot paths; budgets in §6 measured and recorded in `docs/PERF.md`. |
| 2 | **Interaction polish** | Shortcuts don't fire while editing text; scrubber handles for dragging in/out; hover preview on the filmstrip; timecode click-to-type; undo for clip delete and rename. |
| 3 | **Figma design pass** | Theme tokens replaced from Figma; components match the design; app icon; animations (clip flying into the sidebar, glow on the playhead). |
| 4 | **Sidebar power** | Multi-select batch export, group by source, search, export presets. |
| 5 | **Ship** | App bundle target, signing, notarization, Sparkle or App Store decision, crash-free 1-week dogfood. |

## 8. How the threads work together

- **Plan + scaffold (this repo):** owns `PLAN.md`, `RewindCore` and the app shell.
- **Figma UI thread:** designs against §5 and delivers tokens that map onto `Theme.swift`; implementation of the design lands in milestone 3.
- **Optimize thread (ponytail):** owns performance PRs against §3 rules and §6 budgets. Keep changes small, measured, and one concern per PR.

Contributor rules are in [CLAUDE.md](CLAUDE.md).

## 9. Open questions

- Minimum OS: macOS 26 is chosen for Liquid Glass. Dropping to 15 means replacing the `glass` styles with materials behind `#available`; say so if older Macs matter.
- Default export container: `.mov` always works with passthrough. `.mp4` is friendlier for web uploads but fails for some codecs; consider an "MP4 when possible" setting.
- Distribution: direct download (notarized + Sparkle) or Mac App Store (sandbox, security-scoped bookmarks). Decide before milestone 5.
