import ADBKit
import Foundation
import MTPKit

/// Which way the phone's screen is reached: MacCopy's own stack over the cable, or the
/// adb command. A person can choose in the app's settings or on the command line; the
/// usual course is MacCopy's own stack, which falls back to the adb command only when a
/// phone keeps asking to be allowed and never remembers the answer.
public enum ScreenBackend: String, CaseIterable, Sendable {
    /// MacCopy's own stack first; the adb command when a phone keeps forgetting the Allow.
    case automatic
    /// MacCopy's own stack, whatever happens.
    case builtIn
    /// The adb command, whatever happens.
    case adb

    /// The line the settings picker shows.
    public var description: String {
        switch self {
        case .automatic: return "Automatic — MacCopy's own stack first, the adb command if the phone keeps asking"
        case .builtIn: return "MacCopy's own stack"
        case .adb: return "The adb command"
        }
    }
}

/// What a phone's screen was opened through, so a capture can say so in its own corner.
public enum OpenedVia: Sendable, Equatable {
    /// MacCopy's own stack over the cable.
    case builtIn
    /// The adb command; `fellBack` says this was MacCopy's own doing, after the phone kept
    /// asking to be allowed, rather than a choice someone made in settings.
    case adb(fellBack: Bool)

    /// What the capture sheet says under a picture read through the adb command. Nil for
    /// MacCopy's own stack, which needs no saying.
    public var caption: String? {
        switch self {
        case .builtIn:
            return nil
        case .adb(let fellBack):
            return fellBack
                ? "Read with the adb command, because the phone keeps asking to be allowed"
                : "Read with the adb command"
        }
    }
}

/// Whether the built-in stack has worn out its welcome with a phone that keeps asking to
/// be allowed, remembered between runs so nobody waits out two more Allow boxes every time
/// MacCopy starts. The app keeps it in the user's defaults; a test keeps it in its head.
public protocol ScreenFallbackMemory: Sendable {
    /// Whether captures should go straight to the adb command.
    var engaged: Bool { get }
    /// Remember: this phone keeps asking; use the adb command from now on.
    func engage()
    /// Forget: give the built-in stack another chance.
    func clear()
}

/// The fallback state in the user's defaults, where it lasts across runs and is shared by
/// the app and the command-line tool: one Mac, one phone, one answer.
public final class DefaultsScreenFallbackMemory: ScreenFallbackMemory, @unchecked Sendable {
    /// Where the state is kept, in the user's defaults.
    public static let key = "screenFallbackEngaged"
    /// Guarding `observer`, which the app points at its own state once, at startup.
    private let lock = NSLock()
    private let defaults: UserDefaults
    private var observer: @Sendable (Bool) -> Void = { _ in }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var engaged: Bool { defaults.bool(forKey: Self.key) }

    public func engage() {
        defaults.set(true, forKey: Self.key)
        say(true)
    }

    public func clear() {
        defaults.removeObject(forKey: Self.key)
        say(false)
    }

    /// Tells `handler` after each change, from whatever thread the change happened on. The
    /// app uses it to keep its settings in step with what a capture found out.
    public func observe(_ handler: @escaping @Sendable (Bool) -> Void) {
        lock.lock()
        observer = handler
        lock.unlock()
    }

    private func say(_ engaged: Bool) {
        lock.lock()
        let handler = observer
        lock.unlock()
        handler(engaged)
    }
}

/// Chooses which stack to open the phone's screen through, and remembers what went wrong
/// last time. One per app or command-line run.
public actor ScreenSource {
    /// How many times in a row a phone may ask to be allowed, without ever remembering the
    /// answer, before the adb command takes over. Two is enough to say it isn't a person
    /// walking away from one box.
    private static let asksBeforeFallingBack = 2
    /// What the log says when the adb command takes over.
    static let fallbackNotice = "This phone keeps asking to be allowed, even with \"Always allow\" ticked; the adb command will read its screen until Settings says otherwise"

    private let log: DiagnosticsLog
    /// What the settings say, read on the main actor where the settings live.
    private let backend: @MainActor @Sendable () -> ScreenBackend
    private let adbPath: @MainActor @Sendable () -> String?
    private let memory: any ScreenFallbackMemory
    /// The two ways of opening, in case a test would rather answer for the phone.
    private let builtin: @Sendable (_ progress: @escaping ADBSession.Progress, _ log: DiagnosticsLog) async throws -> any OpenedScreen
    private let adb: @Sendable (_ path: String?, _ progress: @escaping ADBSession.Progress, _ log: DiagnosticsLog) async throws -> any OpenedScreen
    /// How many times in a row the built-in stack has been asked to be allowed. A capture
    /// that works puts it back to nothing.
    private var asksInARow = 0

    public init(
        log: DiagnosticsLog = .shared,
        keys: ADBKeyStore = .standard,
        backend: @escaping @MainActor @Sendable () -> ScreenBackend = { .automatic },
        adbPath: @escaping @MainActor @Sendable () -> String? = { nil },
        memory: any ScreenFallbackMemory = DefaultsScreenFallbackMemory(),
        builtin: (@Sendable (_ progress: @escaping ADBSession.Progress, _ log: DiagnosticsLog) async throws -> any OpenedScreen)? = nil,
        adb: (@Sendable (_ path: String?, _ progress: @escaping ADBSession.Progress, _ log: DiagnosticsLog) async throws -> any OpenedScreen)? = nil
    ) {
        self.log = log
        self.backend = backend
        self.adbPath = adbPath
        self.memory = memory
        self.builtin = builtin ?? { progress, log in
            ADBOpenedScreen(session: try await ScreenOpening.openSession(keys: keys, log: log, progress: progress))
        }
        self.adb = adb ?? { path, progress, log in
            try await StockADBScreen.open(path: path, log: log, progress: progress)
        }
    }

    /// Opens the phone's screen through whichever stack the choice and the history say, and
    /// says which one it was. Everything either stack throws is thrown on unchanged.
    public func openScreen(progress: @escaping ADBSession.Progress) async throws -> (opened: any OpenedScreen, via: OpenedVia) {
        switch await backend() {
        case .adb:
            log.info("screen", "Opening the phone's screen with the adb command")
            return (try await adb(await adbPath(), progress, log), .adb(fellBack: false))
        case .builtIn:
            log.info("screen", "Opening the phone's screen with MacCopy's own stack")
            return (try await builtin(progress, log), .builtIn)
        case .automatic:
            if memory.engaged {
                log.info("screen", "Opening the phone's screen with the adb command, as this phone made necessary last time")
                do {
                    return (try await adb(await adbPath(), progress, log), .adb(fellBack: true))
                } catch let missing as ScreenAccessError {
                    // The adb command was there once; now it isn't. Forget the fallback and
                    // try MacCopy's own stack rather than fail for want of a program.
                    log.warning("screen", "The adb command couldn't be used (\(missing.headline)); trying MacCopy's own stack")
                    memory.clear()
                    return (try await builtin(progress, log), .builtIn)
                }
            }
            log.info("screen", "Opening the phone's screen with MacCopy's own stack")
            do {
                let opened = try await builtin(progress, log)
                asksInARow = 0
                return (opened, .builtIn)
            } catch ADBError.authorizationPending {
                // The phone showed its Allow box and never said yes: a person who didn't
                // answer, or a phone that forgets "Always allow" every time. The second time
                // in a row, the adb command is remembered as the way to read this phone.
                asksInARow += 1
                if asksInARow >= Self.asksBeforeFallingBack {
                    memory.engage()
                    log.warning("screen", Self.fallbackNotice)
                }
                throw ADBError.authorizationPending
            }
        }
    }

    /// The fallback state, for whoever wants to show it or change it.
    public var fallbackMemory: any ScreenFallbackMemory { memory }
}
