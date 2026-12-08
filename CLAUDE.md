# Rewind Machine

Native macOS video clipper. Swift 6.2, SwiftUI, AVFoundation only. Read `PLAN.md` for scope and `docs/OPTIMIZATION.md` for the performance rules before changing media code.

## Commands

- Build: `swift build`
- Run: `swift run RewindMachine`
- Test: `swift test`
- Open in Xcode: `open Package.swift`

## Rules

- `RewindCore` must not import SwiftUI or AppKit. UI lives in `Sources/RewindMachine`.
- Time is `CMTime` end to end. Never store or compare in/out points as `Double`.
- No third-party dependencies, and no FFmpeg, without a decision recorded in `PLAN.md`.
- All colors, radii, spacing and fonts come from `Theme.swift`.
- Every keyboard shortcut lives in a menu (`ClipCommands`).
- Performance changes state the budget they target (PLAN.md §6) and how it was measured.
- Keep PRs small: one concern each.
