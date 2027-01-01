import ADBKit
import Darwin
import Foundation
import MTPKit

/// One run of a command: what it said on each of its outputs, and whether it finished.
/// Kept as a protocol so tests can answer without an adb on the machine.
public protocol ADBCommandRunning: Sendable {
    /// Runs `executable` with `arguments`, no longer than `timeout`, and says what came back.
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) async throws -> ADBCommandOutput
}

/// What one command said. `status` is the command's exit status, or nil if it never
/// finished in time; adb's own complaints, such as "error: device unauthorized.", arrive
/// on standard error, as text.
public struct ADBCommandOutput: Sendable, Equatable {
    /// What the command wrote on standard output.
    public let stdout: Data
    /// What the command wrote on standard error, as text.
    public let stderr: String
    /// The command's exit status; nil when it never finished in time.
    public let status: Int32?

    public init(stdout: Data, stderr: String, status: Int32?) {
        self.stdout = stdout
        self.stderr = stderr
        self.status = status
    }

    /// Whether the command says it did what was asked.
    public var succeeded: Bool { status == 0 }
}

/// Runs commands for real, the way SupportKit runs launchctl: a pipe for each of standard
/// output and error, read while the command runs, and a wait that gives up on a command
/// that won't finish.
public struct ProcessADBRunner: ADBCommandRunning {
    public init() {}

    public func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) async throws -> ADBCommandOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        do {
            try process.run()
        } catch {
            throw ADBError.transport("The adb command couldn't be run (\(error.localizedDescription)).")
        }
        // Both pipes are read while the command runs, because a screen picture is bigger
        // than a pipe's buffer, and a command nobody reads from sits waiting to be drained.
        // Each read waits for its pipe's end, which the command closes when it's done.
        let out = Task.detached(priority: .userInitiated) { stdout.fileHandleForReading.readDataToEndOfFile() }
        let err = Task.detached(priority: .userInitiated) { stderr.fileHandleForReading.readDataToEndOfFile() }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        var ranOutOfTime = false
        if process.isRunning {
            ranOutOfTime = true
            process.terminate()
            let grace = Date().addingTimeInterval(5)
            while process.isRunning, Date() < grace {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            if process.isRunning {
                // A command that ignores being asked to stop is stopped.
                kill(process.processIdentifier, SIGKILL)
            }
        }
        let output = await out.value
        let complaint = await err.value
        if Task.isCancelled { throw ADBError.cancelled }
        if ranOutOfTime { throw ADBError.timedOut }
        return ADBCommandOutput(
            stdout: output,
            stderr: String(data: complaint, encoding: .utf8) ?? "",
            status: process.terminationStatus
        )
    }
}

/// The phone's screen read through the adb command that comes with Android's
/// platform-tools: the same two things MacCopy's own stack asks of the phone, through a
/// program Google keeps working against every phone that ships. It is the other choice in
/// `ScreenSource`, there for a phone that won't settle down with MacCopy's own handshake.
public struct StockADBScreen: ScrollingScreen {
    /// How long one command may take; the first one may have to start adb's server first.
    public static let commandTimeout: TimeInterval = 30

    public let executable: String
    /// The phone adb was told to talk to, so it never has to guess with two attached.
    public let serial: String?
    private let runner: any ADBCommandRunning
    private let log: DiagnosticsLog
    private let timeout: TimeInterval

    public init(
        executable: String,
        serial: String?,
        runner: any ADBCommandRunning = ProcessADBRunner(),
        log: DiagnosticsLog = .shared,
        timeout: TimeInterval = StockADBScreen.commandTimeout
    ) {
        self.executable = executable
        self.serial = serial
        self.runner = runner
        self.log = log
        self.timeout = timeout
    }

    public func capture() async throws -> ScreenFrame {
        // exec-out, not shell: what the phone sends is bytes, and a shell would be free to
        // meddle with them.
        let output = try await runner.run(executable, serialOptions + ["exec-out", "screencap", "-p"], timeout: timeout)
        try Self.check(output, of: "screencap")
        do {
            return try ScreenFrame(png: output.stdout)
        } catch let error as StitchError {
            throw error
        } catch {
            throw StitchError.undecodable(error.localizedDescription)
        }
    }

    public func swipe(x1: Int, y1: Int, x2: Int, y2: Int, millis: Int) async throws {
        // The same spelled-out command the built-in stack sends, clamping and all, so both
        // stacks drag the phone's screen in exactly the same way.
        let command = ADBService.swipe(x1: x1, y1: y1, x2: x2, y2: y2, millis: millis).name
        let input = String(command.dropFirst("exec:".count))
        log.debug("adb", "Running swipe through the adb command")
        let output = try await runner.run(executable, serialOptions + ["shell", input], timeout: timeout)
        try Self.check(output, of: "input swipe")
    }

    // MARK: Opening

    /// The places an adb command might live on a Mac, in the order they're tried: the copy
    /// a download put in Application Support, the copy MacCopy itself carries, and only
    /// then the machine's own — Homebrew, the shell's PATH, and Android Studio's SDK — so
    /// the fallback never depends on what the machine happens to have. A PATH entry is
    /// joined with the command's name — the directories on PATH are not themselves adb,
    /// and macOS reports any traversable directory as "executable", so a bare entry would
    /// be mistaken for one.
    public static func findADBCandidates(downloadedRoot: String? = nil, carriedRoot: String? = nil) -> [String] {
        var candidates: [String?] = [
            (downloadedRoot ?? CarriedADB.downloadedFolder().path) + "/adb",
            (carriedRoot ?? CarriedADB.carriedFolder()?.path).map { $0 + "/adb" },
        ]
        candidates += ["/opt/homebrew/bin/adb", "/usr/local/bin/adb"]
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        candidates += pathCandidates(path)
        candidates += [NSHomeDirectory() + "/Library/Android/sdk/platform-tools/adb"]
        return candidates.compactMap { $0 }
    }

    /// Lifts a Gatekeeper quarantine off a copy MacCopy put there itself — the app bundle's
    /// or the downloaded one. MacCopy never writes the marker, but a bundle carried through
    /// a browser may arrive wearing it, and one `removexattr` settles it before the system
    /// is asked to run the command. Anything outside MacCopy's own folders is left alone.
    static func stripQuarantineIfOurs(_ path: String, ourPrefixes: [String]? = nil) {
        let prefixes = ourPrefixes ?? [
            CarriedADB.downloadedFolder().deletingLastPathComponent().path,
            Bundle.main.resourceURL?.path,
            Bundle.main.bundleURL.path,
        ].compactMap { $0 }
        guard prefixes.contains(where: { path.hasPrefix($0) }) else { return }
        removexattr(path, "com.apple.quarantine", 0)
    }

    /// Each entry of a PATH, as where adb would sit in it.
    static func pathCandidates(_ path: String) -> [String] {
        path.split(separator: ":").map { $0 + "/adb" }
    }

    /// Whether the path holds a program that could be adb: a file, not a folder — again,
    /// macOS calls a folder executable — and one this user may run.
    static func isUsableADBFile(atPath candidate: String, fileManager: FileManager = .default) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: candidate, isDirectory: &isDirectory), !isDirectory.boolValue else { return false }
        return fileManager.isExecutableFile(atPath: candidate)
    }

    /// Opens the phone's screen through the adb command: finds the command, checks in with
    /// it, and picks the phone it will talk to. Anything in the way is explained by
    /// throwing, in the same words the built-in stack uses. `candidates` says where to look
    /// instead of the usual places, which is what tests hand in.
    public static func open(
        path: String?,
        runner: (any ADBCommandRunning)? = nil,
        log: DiagnosticsLog = .shared,
        progress: (@Sendable (ADBSession.Stage) -> Void)? = nil,
        candidates: [String]? = nil
    ) async throws -> StockADBOpenedScreen {
        let runner = runner ?? ProcessADBRunner()
        if let path {
            guard isUsableADBFile(atPath: path) else {
                var isDirectory: ObjCBool = false
                let isFolder = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
                throw ScreenAccessError(
                    headline: isFolder
                        ? "There's no adb command at \(path): that's a folder. Point at the adb file inside it."
                        : "There's no adb command at \(path).",
                    advice: nil
                )
            }
            let version = try await runner.run(path, ["version"], timeout: 10)
            guard version.succeeded else {
                throw ADBError.transport("The adb command at \(path) couldn't be run.")
            }
            return try await opened(at: path, version: version, runner: runner, log: log, progress: progress)
        }
        // No path was given, so the usual places are tried in order, and a place that has
        // something adb-like is checked in with before it's trusted: the first one that
        // actually answers to `adb version` wins. Once one answers, whatever it then says
        // about the phone is said on unchanged — it's adb, and the phone is the problem.
        var seenButUnrunnable: String?
        for candidate in candidates ?? findADBCandidates() where isUsableADBFile(atPath: candidate) {
            Self.stripQuarantineIfOurs(candidate)
            let version: ADBCommandOutput
            do {
                version = try await runner.run(candidate, ["version"], timeout: 10)
            } catch is CancellationError {
                throw CancellationError()
            } catch ADBError.cancelled {
                throw ADBError.cancelled
            } catch {
                seenButUnrunnable = candidate
                log.debug("adb", "\(candidate) couldn't be run (\(error.localizedDescription)); trying the next place")
                continue
            }
            guard version.succeeded else {
                seenButUnrunnable = candidate
                log.debug("adb", "\(candidate) didn't answer as an adb command; trying the next place")
                continue
            }
            return try await opened(at: candidate, version: version, runner: runner, log: log, progress: progress)
        }
        if let found = seenButUnrunnable {
            throw ScreenAccessError(
                headline: "There's an adb command at \(found), but macOS refused to run it. If it was downloaded, clear the quarantine in Terminal: `xattr -d com.apple.quarantine \(found)`. Or install it fresh with: brew install --cask android-platform-tools.",
                advice: nil
            )
        }
        throw ScreenAccessError(
            headline: "MacCopy couldn't find the adb command. It comes with Android's platform-tools: brew install --cask android-platform-tools.",
            advice: nil
        )
    }

    /// The command at `executable` has answered to `adb version`: find the phone it will
    /// talk to and open the screen. Everything thrown from here is about the phone, not
    /// about finding the command.
    private static func opened(
        at executable: String,
        version: ADBCommandOutput,
        runner: any ADBCommandRunning,
        log: DiagnosticsLog,
        progress: (@Sendable (ADBSession.Stage) -> Void)?
    ) async throws -> StockADBOpenedScreen {
        let versionLine = String(data: version.stdout, encoding: .utf8)?
            .split(separator: "\n").first.map(String.init) ?? "Android Debug Bridge"
        log.info("adb", "Reading the phone's screen with the adb command at \(executable) (\(versionLine))")

        let listed = try await runner.run(executable, ["devices", "-l"], timeout: 15)
        let phones = Self.phones(in: String(data: listed.stdout, encoding: .utf8) ?? "")
        if let first = phones.first(where: { $0.state == "device" }) {
            // With two phones attached, adb won't guess which to talk to; MacCopy reads the
            // first, as its own stack does, and says so.
            if phones.dropFirst().contains(where: { $0.state == "device" }) {
                log.warning("adb", "More than one phone is attached; reading the first one, \(first.serial)")
            }
            return StockADBOpenedScreen(screen: StockADBScreen(executable: executable, serial: first.serial, runner: runner, log: log))
        }
        if phones.contains(where: { $0.state == "unauthorized" }) {
            // The phone is showing its Allow box, for the adb command's key rather than
            // MacCopy's own. Nothing waits here for the answer: the one asking is told to
            // look for the box, and the next try connects.
            progress?(.waitingForAuthorization)
            throw ADBError.authorizationPending
        }
        // No phone adb will talk to. The Mac's own look at the bus says which of two things
        // that is: no phone with USB debugging switched on, or a phone that's there but not
        // answering, which is what `notReady` has always meant.
        let attached = (try? USBDevice.list()) ?? []
        if let blocker = ScreenAccess.blocker(in: attached) { throw blocker }
        if ScreenAccess.phone(in: attached) == nil {
            throw ScreenAccessError(headline: "The Mac can't see a phone with USB debugging switched on.", advice: nil)
        }
        throw ADBError.notReady
    }

    // MARK: Internals

    /// The phones `adb devices -l` listed: a serial and the one word of state, which is
    /// all it takes to tell a phone that's ready from one showing its Allow box. The two
    /// are separated by whatever whitespace adb felt like, usually a tab.
    static func phones(in devicesOutput: String) -> [(serial: String, state: String)] {
        devicesOutput.split(separator: "\n").dropFirst().compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 2, fields[0] != "List" else { return nil }
            return (String(fields[0]), String(fields[1]))
        }
    }

    /// What adb said, said back as the things MacCopy's own stack would say: a phone that
    /// isn't authorized is showing its Allow box; a phone that isn't answering is asked for
    /// again; anything else that failed is a refusal, with adb's own words attached.
    static func check(_ output: ADBCommandOutput, of command: String) throws {
        if output.status == nil { throw ADBError.timedOut }
        if output.succeeded { return }
        let complaint = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if complaint.contains("unauthorized") { throw ADBError.authorizationPending }
        if complaint.contains("no devices") || complaint.contains("device offline") || complaint.contains("not found") {
            throw ADBError.notReady
        }
        throw ADBError.serviceRefused(complaint.isEmpty ? "\(command) failed" : complaint)
    }

    private var serialOptions: [String] {
        serial.map { ["-s", $0] } ?? []
    }
}
