# Rewind Machine

A blazing-fast, good-looking macOS app for cutting clips out of videos.

Open a video, scrub, mark in (**I**) and out (**O**), press **C**. The clip lands in the sidebar instantly, and exporting it is a lossless copy that takes about a second. No marks? **C** grabs the last 10 seconds, like instant replay. **R** rewinds 5 seconds.

Built with Swift 6.2, SwiftUI (Liquid Glass) and AVFoundation. No third-party dependencies. Requires macOS 26.

```sh
scripts/install.sh        # build, sign and install /Applications/RewindMachine.app
swift run RewindMachine   # launch from the clone
swift test                # tests
open Package.swift        # open in Xcode
```

- [PLAN.md](PLAN.md): product scope, architecture, milestones
- [docs/OPTIMIZATION.md](docs/OPTIMIZATION.md): performance rules
- The installed app updates itself from this clone: the update button pulls main and reruns `scripts/install.sh`. Keep the clone where it is.
- Exports go to `~/Movies/Rewind Machine/`
