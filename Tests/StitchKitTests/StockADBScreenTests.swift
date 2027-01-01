import Foundation
import MTPKit
import Testing

import ADBKit
@testable import StitchKit

/// Reading the screen through the adb command, against an adb that answers from a script:
/// no adb is needed on the machine, and every complaint it can make is made here once.
@Suite struct StockADBScreenTests {
    private let log = DiagnosticsLog(echoToStderr: false)
    /// An executable that's there, standing in for adb: the runner is scripted, so nothing
    /// actually runs.
    private let pretendADB = "/bin/echo"

    private func connectedRunner(phone state: String = "device", serial: String = "ABC123") -> ScriptedADB {
        let runner = ScriptedADB()
        runner.answer("version", with: ADBCommandOutput(
            stdout: Data("Android Debug Bridge version 35.0.0\n".utf8),
            stderr: "",
            status: 0
        ))
        runner.answer("devices -l", with: ADBCommandOutput(
            stdout: Data("List of devices attached\n\(serial)\t\(state) product:tegu model:Pixel transport:usb\n".utf8),
            stderr: "",
            status: 0
        ))
        return runner
    }

    @Test func theScreenIsReadThroughTheAdbCommand() async throws {
        let runner = connectedRunner()
        let picture = try ScreenFrame(width: 4, height: 4, rgba: (0x11, 0x22, 0x33, 0xFF)).png()
        runner.answer("-s ABC123 exec-out screencap -p", with: ADBCommandOutput(stdout: picture, stderr: "", status: 0))
        runner.answer("-s ABC123 shell input swipe 120 400 120 100 800", with: ADBCommandOutput(stdout: Data(), stderr: "", status: 0))
        let opened = try await StockADBScreen.open(path: pretendADB, runner: runner, log: log)

        let frame = try await opened.screen.capture()

        #expect(frame.width == 4 && frame.height == 4)
        try await opened.screen.swipe(x1: 120, y1: 400, x2: 120, y2: 100, millis: 800)
        // What was asked of adb: the phone by serial, then the same two commands the built-in
        // stack sends, spelled out in full. The swipe goes as one word to the adb command,
        // which hands it to the phone's own shell.
        #expect(runner.runs.contains(["-s", "ABC123", "exec-out", "screencap", "-p"]))
        #expect(runner.runs.contains(["-s", "ABC123", "shell", "input swipe 120 400 120 100 800"]))
        await opened.close()
    }

    @Test func aSwipeIsClampedTheWayTheBuiltInStackClampsIt() async throws {
        let runner = connectedRunner()
        runner.answer("-s ABC123 shell input swipe 0 600 540 99999 1800", with: ADBCommandOutput(stdout: Data(), stderr: "", status: 0))
        let opened = try await StockADBScreen.open(path: pretendADB, runner: runner, log: log)

        // Below zero comes out as zero, above 99,999 as 99,999 — ADBService's own words, so
        // both stacks drag the screen in exactly the same way.
        try await opened.screen.swipe(x1: -5, y1: 600, x2: 540, y2: 123_456, millis: 1800)

        #expect(runner.runs.contains(["-s", "ABC123", "shell", "input swipe 0 600 540 99999 1800"]))
    }

    @Test func anUnauthorizedPhoneIsSaidToBeShowingItsAllowBox() async throws {
        let runner = connectedRunner(phone: "unauthorized")
        let heard = StageHeard()
        var thrown: Error?
        do {
            _ = try await StockADBScreen.open(path: pretendADB, runner: runner, log: log, progress: { heard.stage = $0 })
        } catch {
            thrown = error
        }
        // The one thing worth saying on the way: the person should be looking at the phone.
        #expect((thrown as? ADBError) == .authorizationPending)
        #expect(heard.stage == .waitingForAuthorization)
    }

    @Test func anAdbCommandThatIsnTThereIsSaidPlainly() async throws {
        await #expect(throws: ScreenAccessError.self) {
            try await StockADBScreen.open(path: "/definitely/not/adb", runner: connectedRunner(), log: log)
        }
    }

    @Test func adbSComplaintsAreSaidInMacCopySOwnWords() {
        func complaint(_ text: String) -> ADBError {
            do {
                try StockADBScreen.check(ADBCommandOutput(stdout: Data(), stderr: text, status: 1), of: "screencap")
                // A failed command always has something to complain about; this shouldn't run.
                return .debuggingOff
            } catch let error as ADBError {
                return error
            } catch {
                return .debuggingOff
            }
        }
        #expect(complaint("error: device unauthorized.\nSee the dialog on the device.") == .authorizationPending)
        #expect(complaint("error: no devices/emulators found") == .notReady)
        #expect(complaint("error: device offline") == .notReady)
        // Anything else adb might say is a refusal with its own words attached.
        if case .serviceRefused(let reason) = complaint("error: closed") {
            #expect(reason == "error: closed")
        } else {
            Issue.record("expected serviceRefused")
        }
        // A command that never finished is a timeout, not a refusal with nothing to say.
        #expect(throws: ADBError.timedOut) {
            try StockADBScreen.check(ADBCommandOutput(stdout: Data(), stderr: "", status: nil), of: "screencap")
        }
    }

    // MARK: Discovery

    @Test func aPathEntryIsNotItselfTheAdbCommand() {
        // The directories on PATH are joined with the command's name. Taken as-is, any
        // traversable directory passes macOS's "is executable" check, and running one is
        // "Permission denied" — which is exactly what a Mac without adb used to see.
        #expect(StockADBScreen.pathCandidates("/usr/bin:/bin:/opt/homebrew/bin") == ["/usr/bin/adb", "/bin/adb", "/opt/homebrew/bin/adb"])
        // Empty entries, as from a doubled colon, name nothing.
        #expect(StockADBScreen.pathCandidates(":/bin::") == ["/bin/adb"])
        #expect(StockADBScreen.pathCandidates("") == [])
    }

    @Test func aFolderIsNotAnAdbCommand() throws {
        let folder = try temporaryDirectory()
        // The path the settings field is most likely to be filled with by accident: the
        // platform-tools folder, not the adb file inside it.
        #expect(!StockADBScreen.isUsableADBFile(atPath: folder.path))
        let program = folder.appendingPathComponent("adb")
        try Data("#!/bin/sh\n".utf8).write(to: program)
        #expect(!StockADBScreen.isUsableADBFile(atPath: program.path))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        #expect(StockADBScreen.isUsableADBFile(atPath: program.path))
        #expect(!StockADBScreen.isUsableADBFile(atPath: folder.appendingPathComponent("nope").path))
    }

    @Test func aPathGivenAsAFolderIsSaidSoPlainly() async {
        let folder = try? temporaryDirectory()
        guard let folder else { Issue.record("no temporary folder"); return }
        do {
            _ = try await StockADBScreen.open(path: folder.path, runner: connectedRunner(), log: log)
            Issue.record("expected a refusal")
        } catch let refused as ScreenAccessError {
            #expect(refused.headline.contains("that's a folder"))
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func candidatesAreTriedUntilOneAnswersAsAdb() async throws {
        let runner = connectedRunner()
        // Only the good candidate answers to `adb version`; the rest are files in the way,
        // which the runner answers with its default refusal. The generic devices answer
        // then carries the good candidate the rest of the way to an open screen.
        let good = pretendADB
        runner.answer(executable: good, "version", with: ADBCommandOutput(
            stdout: Data("Android Debug Bridge version 35.0.0\n".utf8), stderr: "", status: 0
        ))
        let opened = try await StockADBScreen.open(
            path: nil,
            runner: runner,
            log: log,
            candidates: ["/no/such/adb", "/a/folder/adb", good]
        )
        _ = opened
        // Only the good one was ever run — the missing paths and folders are skipped before
        // anything is asked of them — and the good one twice: its version, then its phones.
        #expect(!runner.executablesRun.isEmpty && runner.executablesRun.allSatisfy { $0 == good })
    }

    @Test func nothingUsableIsSaidAsNothingFound() async {
        do {
            _ = try await StockADBScreen.open(path: nil, runner: ScriptedADB(), log: log, candidates: ["/no/such/adb"])
            Issue.record("expected a refusal")
        } catch let refused as ScreenAccessError {
            #expect(refused.headline.contains("couldn't find the adb command"))
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func aBlockedAdbCommandIsSaidApartFromAMissingOne() async {
        // A file sits in the first place, but macOS won't run it: the runner's default
        // refusal stands in for the system's "Permission denied".
        do {
            _ = try await StockADBScreen.open(path: nil, runner: ScriptedADB(), log: log, candidates: [pretendADB])
            Issue.record("expected a refusal")
        } catch let refused as ScreenAccessError {
            #expect(refused.headline.contains("macOS refused to run it"))
            #expect(refused.headline.contains("xattr"))
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("StockADBScreenTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// The one stage the opening heard, kept for the test to look at afterwards.
private final class StageHeard: @unchecked Sendable {
    var stage: ADBSession.Stage?
}

/// An adb command that answers from a script: what to say for each command — for one
/// executable in particular or for any — and a record of everything it was asked.
final class ScriptedADB: ADBCommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var scripted: [String: ADBCommandOutput] = [:]
    private var asked: [[String]] = []
    private var askedOf: [String] = []

    /// Says what to answer for `command`, from any executable.
    func answer(_ command: String, with output: ADBCommandOutput) {
        lock.lock()
        scripted[command] = output
        lock.unlock()
    }

    /// Says what to answer for `command` from `executable` alone, overriding the general
    /// answer: how discovery tells a real adb from another file in the way.
    func answer(executable: String, _ command: String, with output: ADBCommandOutput) {
        lock.lock()
        scripted["\(executable)|\(command)"] = output
        lock.unlock()
    }

    var runs: [[String]] {
        lock.lock()
        defer { lock.unlock() }
        return asked
    }

    /// The executables that were run, in order.
    var executablesRun: [String] {
        lock.lock()
        defer { lock.unlock() }
        return askedOf
    }

    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) async throws -> ADBCommandOutput {
        answer(from: executable, for: arguments)
    }

    private func answer(from executable: String, for arguments: [String]) -> ADBCommandOutput {
        lock.lock()
        defer { lock.unlock() }
        asked.append(arguments)
        askedOf.append(executable)
        let command = arguments.joined(separator: " ")
        let output = scripted["\(executable)|\(command)"] ?? scripted[command]
        return output ?? ADBCommandOutput(stdout: Data(), stderr: "error: closed", status: 1)
    }
}
