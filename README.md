# Rewind Machine

A blazing-fast, good-looking macOS app for cutting clips out of videos.

Open a video, scrub, mark in (**I**) and out (**O**), press **C**. The clip lands in the sidebar instantly, and exporting it is a lossless copy that takes about a second. No marks? **C** grabs the last 10 seconds, like instant replay. **R** rewinds 5 seconds.

Built with Swift 6.2, SwiftUI (Liquid Glass) and AVFoundation. No third-party dependencies. Requires macOS 26.

```sh
swift run RewindMachine   # launch
swift test                # tests
open Package.swift        # open in Xcode
```

- [PLAN.md](PLAN.md): product scope, architecture, milestones
- [docs/OPTIMIZATION.md](docs/OPTIMIZATION.md): performance rules
- Exports go to `~/Movies/Rewind Machine/`
