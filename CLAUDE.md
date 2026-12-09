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
- Every feature is an action first (`ActionRegistry`, see `docs/AI.md`): register it in `CoreActions` (engine) or `AppActions` (app), declare its risk, take times as `TimeRef` strings, then call it from menus and buttons with `actions.run(id)`. If a person can do it, an assistant or agent can too.
- API keys live only in the Keychain (`AIKeys`) and leave the app only through `KeyedHTTPClient`. Never log, print, return or commit a key, and keep test keys obviously fake.
- Performance changes state the budget they target (PLAN.md §6) and how it was measured.
- Keep PRs small: one concern each.
