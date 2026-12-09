import AppKit
import Foundation
import Observation

/// Updates a copy of the app built from its git clone: checks whether origin/main has commits
/// this build doesn't, and on request pulls, rebuilds and relaunches. A `swift run` build
/// relaunches the new binary; the installed .app reruns `scripts/install.sh` and reopens itself.
///
/// Cost: one `git fetch` of main in a child process every 15 minutes, plus one when the app
/// comes back to the front if the last check is over 5 minutes old. Nothing runs on the main
/// thread but reading the result. A build that isn't in a git clone on main never checks.
@MainActor @Observable
final class SelfUpdater {
    enum State: Equatable {
        case idle
        /// origin/main is this many commits ahead of the running build.
        case available(commits: Int)
        case updating(step: String)
        case failed(String)
    }

    private(set) var state: State = .idle
    /// The subject of origin/main's newest commit, for the button's tooltip.
    private(set) var latestSubject = ""
    /// The build output behind the last failure, if it came from `swift build`.
    private(set) var failureLog = ""

    var isVisible: Bool { state != .idle }
    var canUpdate: Bool {
        if case .available = state { true } else { false }
    }

    private let repo: URL?
    private var launchCommit: String?
    private var lastCheck = Date.distantPast
    private var checking = false
    private var pollTask: Task<Void, Never>?

    private static let pollInterval: Duration = .seconds(15 * 60)
    private static let activationThrottle: TimeInterval = 5 * 60

    init() {
        repo = Self.findRepo()
        guard repo != nil else { return }
        pollTask = Task { [weak self] in
            await self?.start()
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pollInterval)
                await self?.check()
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfStale() }
        }
    }

    // MARK: Checking

    private func start() async {
        guard let repo else { return }
        // HEAD at launch stands in for the running build's commit, so a pull made in the
        // terminal without a rebuild still offers the update.
        // The installed .app records the commit it was built from.
        if let built = Bundle.main.object(forInfoDictionaryKey: "RMGitCommit") as? String, built.count == 40 {
            launchCommit = built
        } else {
            launchCommit = await Shell.git(["rev-parse", "HEAD"], in: repo).trimmedOutput
        }
        await check()
    }

    func checkIfStale() {
        guard repo != nil, Date().timeIntervalSince(lastCheck) > Self.activationThrottle else { return }
        Task { await check() }
    }

    /// Fetches main and compares it with the running build. Leaves an update in progress,
    /// and a failure the user hasn't dismissed, alone.
    func check() async {
        guard let repo, let launchCommit, !checking else { return }
        switch state {
        case .updating, .failed: return
        case .idle, .available: break
        }
        checking = true
        defer { checking = false }
        lastCheck = Date()

        // Only the clone on main updates itself; worktrees on feature branches don't.
        let branch = await Shell.git(["rev-parse", "--abbrev-ref", "HEAD"], in: repo).trimmedOutput
        guard branch == "main" else { state = .idle; return }
        // Offline or signed out: say nothing and try again next time.
        guard await Shell.git(["fetch", "--quiet", "origin", "main"], in: repo, timeout: 60).ok else { return }
        let count = await Shell.git(["rev-list", "--count", "\(launchCommit)..origin/main"], in: repo)
        let ahead = Int(count.trimmedOutput) ?? 0
        if ahead > 0 {
            latestSubject = await Shell.git(["log", "-1", "--format=%s", "origin/main"], in: repo).trimmedOutput
            state = .available(commits: ahead)
        } else {
            state = .idle
        }
    }

    // MARK: Updating

    /// Pull, build, relaunch. Each step stops with a plain message if it fails, leaving the
    /// running app untouched.
    func update() async {
        guard let repo, canUpdate else { return }

        state = .updating(step: "Checking")
        let status = await Shell.git(["status", "--porcelain", "--untracked-files=no"], in: repo)
        guard status.ok else { return fail("Couldn't read the clone's status.\n\(status.output)") }
        guard status.trimmedOutput.isEmpty else {
            return fail("You have uncommitted changes in \(repo.lastPathComponent). Commit or stash them, then update.")
        }

        state = .updating(step: "Pulling")
        let pull = await Shell.git(["pull", "--ff-only", "--quiet", "origin", "main"], in: repo, timeout: 120)
        guard pull.ok else {
            return fail("Couldn't fast-forward main. It may have local commits that aren't on origin.\n\(pull.output)")
        }

        if Self.isAppBundle {
            state = .updating(step: "Building")
            let install = await Shell.run(["scripts/install.sh", "--no-launch"], in: repo, timeout: 1200)
            guard install.ok else {
                failureLog = install.output
                return fail("The new code didn't install. This copy keeps running; the code is pulled, so fix it and update again.")
            }
            state = .updating(step: "Relaunching")
            return relaunch(["/usr/bin/open", Bundle.main.bundleURL.path])
        }

        state = .updating(step: "Building")
        let build = await Shell.run(["swift", "build", "--product", "RewindMachine"], in: repo, timeout: 900)
        guard build.ok else {
            failureLog = build.output
            return fail("The new code didn't build. This copy keeps running; the code is pulled, so fix it and update again.")
        }
        let binPath = await Shell.run(["swift", "build", "--show-bin-path"], in: repo).trimmedOutput
        let binary = binPath.isEmpty
            ? Bundle.main.executableURL
            : URL(fileURLWithPath: binPath).appendingPathComponent("RewindMachine")
        guard let binary, FileManager.default.isExecutableFile(atPath: binary.path) else {
            return fail("Built, but couldn't find the new app to launch.")
        }

        state = .updating(step: "Relaunching")
        relaunch([binary.path])
    }

    /// Running from a .app bundle (the installed copy) rather than a bare `swift run` binary.
    private static var isAppBundle: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    /// Dismisses a failure; the next check shows the button again if there's still an update.
    func dismissFailure() {
        state = .idle
        failureLog = ""
        Task { await check() }
    }

    func copyFailureLog() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(failureLog, forType: .string)
    }

    private func fail(_ message: String) {
        state = .failed(message)
    }

    /// Starts a detached shell that waits for this process to exit and then runs `command`
    /// (the new binary, or `open` on the app), then quits normally so the clip store and open
    /// windows close cleanly.
    private func relaunch(_ command: [String]) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let script = "while kill -0 \(pid) 2>/dev/null; do sleep 0.1; done; exec \"$@\""
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "relaunch"] + command
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return fail("Built, but couldn't relaunch: \(error.localizedDescription). Quit and run it again.")
        }
        NSApplication.shared.terminate(nil)
    }

    // MARK: Finding the clone

    /// The clone this binary was built from: the folder above this source file that holds
    /// Package.swift and .git. Nil for a copy that has moved away from its source.
    private static func findRepo(sourceFile: String = #filePath) -> URL? {
        let fm = FileManager.default
        var dir = URL(fileURLWithPath: sourceFile).deletingLastPathComponent()
        while dir.path != "/" {
            if fm.fileExists(atPath: dir.appendingPathComponent("Package.swift").path),
               fm.fileExists(atPath: dir.appendingPathComponent(".git").path) {
                return dir
            }
            dir.deleteLastPathComponent()
        }
        return nil
    }
}

/// Runs a command line tool off the main thread and collects its output.
enum Shell {
    struct Result: Sendable {
        var status: Int32
        var output: String
        var ok: Bool { status == 0 }
        var trimmedOutput: String { output.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    static func git(_ args: [String], in dir: URL, timeout: TimeInterval = 20) async -> Result {
        await run(["git"] + args, in: dir, timeout: timeout)
    }

    /// `args[0]` is looked up on PATH. Never prompts: a git that wants a password fails instead.
    static func run(_ args: [String], in dir: URL, timeout: TimeInterval = 20) async -> Result {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                process.arguments = args
                process.currentDirectoryURL = dir
                var env = ProcessInfo.processInfo.environment
                env["GIT_TERMINAL_PROMPT"] = "0"
                env["GIT_ASKPASS"] = "/usr/bin/false"
                process.environment = env
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                process.standardInput = FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: Result(status: -1, output: error.localizedDescription))
                    return
                }
                let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
                // Read to the end before waiting, so a chatty build can't fill the pipe and stall.
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                timer.cancel()
                let output = String(decoding: data, as: UTF8.self)
                continuation.resume(returning: Result(status: process.terminationStatus, output: output))
            }
        }
    }
}
