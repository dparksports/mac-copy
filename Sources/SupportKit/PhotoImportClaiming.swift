import CoreFoundation
import Foundation

/// Whether Apple's photo importer claims phones as they're plugged in, and the two switches
/// that stop it.
///
/// Plugging a phone in wakes `ptpcamerad`, Apple's import scanner, which claims the USB
/// interface before anything else can open it. Neither switch needs an administrator password,
/// and both are undone the same way they were set:
///
/// - `claimsAtPlugIn` is the Image Capture stack's own `disableHotPlug` setting. Switched off,
///   the automatic scan stops, while imports started by hand in Photos keep working.
/// - `daemonDisabled` asks launchd to keep the scanner from running at all; until it's switched
///   back on, Photos and Image Capture can't import from any camera.
public struct PhotoImportClaiming: Sendable {
    /// The preferences domain the Image Capture stack reads its settings from.
    public let domain: String
    /// The launchd label of the import scanner's daemon.
    public let daemonLabel: String

    /// The real settings. Tests pass their own domain and label so they touch nothing of
    /// Apple's.
    public init(domain: String = "com.apple.ImageCapture", daemonLabel: String = "com.apple.ptpcamerad") {
        self.domain = domain
        self.daemonLabel = daemonLabel
    }

    // MARK: The automatic scan

    /// Whether the scanner still claims phones as they're plugged in.
    public var claimsAtPlugIn: Bool {
        !isHotPlugDisabled
    }

    private var isHotPlugDisabled: Bool {
        (CFPreferencesCopyAppValue("disableHotPlug" as CFString, domain as CFString) as? NSNumber)?.boolValue ?? false
    }

    /// Lets the scanner claim phones as they're plugged in (`true`), or stops it (`false`).
    /// Stopping it removes the stored setting, returning to the system default.
    public func setClaimsAtPlugIn(_ allowed: Bool) {
        let key = "disableHotPlug" as CFString
        CFPreferencesSetValue(key, allowed ? nil : true as CFNumber, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesAppSynchronize(domain as CFString)
    }

    // MARK: The daemon itself

    /// Whether launchd is keeping the scanner from running at all. Nil when launchctl couldn't
    /// be asked.
    public var daemonDisabled: Bool? {
        let outcome = launchctl(["print-disabled", "gui/\(getuid())"])
        guard outcome.succeeded else { return nil }
        return Self.parseDisabled(outcome.output, label: daemonLabel)
    }

    /// Why a change to the daemon was refused: what launchctl said.
    public struct Refusal: Error, Sendable {
        public let message: String
    }

    /// Keeps the scanner from running at all (`true`), or lets it run again (`false`). When
    /// macOS refuses the request, returns what it said.
    public func setDaemonDisabled(_ disabled: Bool) -> Result<Void, Refusal> {
        let target = "gui/\(getuid())/\(daemonLabel)"
        if disabled {
            // Stop a running scanner; one that isn't running is fine, so its refusal is ignored.
            _ = launchctl(["bootout", target])
            let outcome = launchctl(["disable", target])
            return outcome.succeeded ? .success(()) : .failure(Refusal(message: outcome.output))
        }
        let outcome = launchctl(["enable", target])
        return outcome.succeeded ? .success(()) : .failure(Refusal(message: outcome.output))
    }

    // MARK: launchctl

    private struct Outcome {
        let succeeded: Bool
        let output: String
    }

    private func launchctl(_ arguments: [String]) -> Outcome {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return Outcome(succeeded: false, output: error.localizedDescription)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Outcome(
            succeeded: process.terminationStatus == 0,
            output: String(data: data, encoding: .utf8) ?? ""
        )
    }

    /// Reads launchctl's `print-disabled` listing for whether `label` is disabled. Lines look
    /// like `"com.apple.example" => disabled`; a label missing from the list is enabled.
    public static func parseDisabled(_ output: String, label: String) -> Bool {
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.contains("=>") else { continue }
            let sides = line.split(separator: "=>", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\"", with: "")
            }
            if sides.count == 2, sides[0] == label, sides[1] == "disabled" { return true }
        }
        return false
    }
}
