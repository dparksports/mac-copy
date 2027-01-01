import Foundation

/// Something that went wrong between the Mac and the phone's debug service, phrased for the
/// person at the Mac. Each case says what happened and, where there's something to do, what.
public enum ADBError: Error, LocalizedError, Sendable, Equatable {
    /// The phone doesn't expose its debug interface: USB debugging is switched off.
    case debuggingOff
    /// The phone's debug interface is held by another process, such as Android Studio or a
    /// running `adb` server. `who` names it when the system does.
    case busy(who: String?)
    /// The phone was asked whether this Mac may connect and never answered. The person hasn't
    /// tapped Allow, or tapped Deny, which the phone doesn't report to the Mac at all.
    case authorizationPending
    /// The phone refused the connection outright. A phone that has forgotten this Mac's key
    /// asks again instead, so this is rare.
    case authorizationRefused
    /// This Mac's key couldn't be made or used, so there was nothing to answer the phone with.
    case keyUnavailable(String)
    /// The phone closed the command's stream before starting it, saying `reason` if it said
    /// anything.
    case serviceRefused(String)
    /// The phone answered, but not with anything that made sense.
    case malformedResponse(String)
    /// The screen was captured, but what came back couldn't be turned into an image.
    case undecodableCapture(String)
    /// Stopped from this Mac before it finished.
    case cancelled
    /// The phone stopped answering in time for one command. The connection itself is fine.
    case timedOut
    /// There's no connection to run anything on.
    case notConnected
    /// The phone's debug service didn't answer the first hello at all. It gets that way a
    /// moment after plug-in.
    case notReady
    /// The cable came out, or a USB transfer failed for good. `detail` is the USB layer's own.
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .debuggingOff:
            return "USB debugging is switched off on the phone."
        case .busy(let who):
            if let who { return "\(who) is using the phone's debug interface." }
            return "Another app is using the phone's debug interface."
        case .authorizationPending:
            return "The phone hasn't said whether this Mac may connect. Look for the \"Allow USB debugging?\" box, or try again if it was turned down."
        case .authorizationRefused:
            return "The phone turned this Mac away. On the phone, open Developer options, tap Revoke USB debugging authorizations, and try again."
        case .keyUnavailable(let detail):
            return "MacCopy couldn't make or read its debugging key. (\(detail))"
        case .serviceRefused(let reason):
            return reason.isEmpty ? "The phone wouldn't run what was asked of it." : "The phone wouldn't run what was asked of it. (\(reason))"
        case .malformedResponse(let detail):
            return "The phone's debug service answered oddly. (\(detail))"
        case .undecodableCapture(let detail):
            return "The phone sent a screen image that couldn't be read. (\(detail))"
        case .cancelled:
            return "Stopped."
        case .timedOut:
            return "The phone didn't answer in time."
        case .notConnected:
            return "The phone's debug connection is closed."
        case .notReady:
            return "The phone's debug service didn't answer. Unplug the phone, plug it back in, and try again."
        case .transport(let detail):
            return detail
        }
    }

    /// Whether the connection has to be reopened before it can be used again.
    public var isFatal: Bool {
        switch self {
        case .debuggingOff, .authorizationRefused, .malformedResponse, .notConnected, .notReady, .transport:
            return true
        case .busy, .authorizationPending, .keyUnavailable, .serviceRefused, .undecodableCapture,
             .cancelled, .timedOut:
            return false
        }
    }

    /// The thing that has to be sorted out at the phone end, for the advice shown in the app
    /// and the CLI. Mirrors `ConnectionIssue`'s shape: a title, why, and what to try.
    public var advice: ADBAdvice? {
        switch self {
        case .debuggingOff: return .enableUSBDebugging
        case .busy: return .freeTheDebugInterface
        case .authorizationPending, .authorizationRefused: return .allowThisMac
        default: return nil
        }
    }

    /// A key for logging and tests, without the variable parts.
    public var kind: String {
        switch self {
        case .debuggingOff: return "debugging-off"
        case .busy: return "busy"
        case .authorizationPending: return "authorization-pending"
        case .authorizationRefused: return "authorization-refused"
        case .keyUnavailable: return "key-unavailable"
        case .serviceRefused: return "service-refused"
        case .malformedResponse: return "malformed"
        case .undecodableCapture: return "undecodable"
        case .cancelled: return "cancelled"
        case .timedOut: return "timed-out"
        case .notConnected: return "not-connected"
        case .notReady: return "not-ready"
        case .transport: return "transport"
        }
    }

    /// The ADB-side wording for a failure from the layers below.
    static func wrapping(_ error: Error) -> ADBError {
        if let adb = error as? ADBError { return adb }
        if let transport = error as? ADBTransportError {
            switch transport {
            case .busy: return .busy(who: nil)
            case .timeout: return .timedOut
            case .aborted: return .cancelled
            case .disconnected, .closed, .stalled, .system:
                return .transport(transport.errorDescription ?? "The phone stopped answering.")
            }
        }
        return .transport(error.localizedDescription)
    }
}

/// What to do about an `ADBError`, in the plain style of `ConnectionIssue`.
public enum ADBAdvice: Sendable, Equatable {
    case enableUSBDebugging
    case freeTheDebugInterface
    case allowThisMac

    public var title: String {
        switch self {
        case .enableUSBDebugging: return "USB debugging is off"
        case .freeTheDebugInterface: return "Another app has the debug interface"
        case .allowThisMac: return "Check the phone"
        }
    }

    public var explanation: String {
        switch self {
        case .enableUSBDebugging:
            return "Screenshots from the Mac use Android's debug interface, which is switched off by default. MacCopy uses it to read the screen, and to swipe when you ask for a scrolling screenshot. It never puts anything on the phone."
        case .freeTheDebugInterface:
            return "Only one program can talk to the phone's debug interface at a time. Android Studio, or an `adb` server left running, keeps hold of it even when idle."
        case .allowThisMac:
            return "The phone is asking whether to let this Mac debug it. That's the one-time tap that lets MacCopy take screenshots; the phone remembers the answer. If you tapped Deny, the phone doesn't tell the Mac, so it waits until you try again."
        }
    }

    public var steps: [String] {
        switch self {
        case .enableUSBDebugging:
            return [
                "Open Settings on the phone, then About phone.",
                "Tap Build number seven times. A message says when the options are unlocked.",
                "Go back to Settings, open System, then Developer options, and switch on USB debugging.",
                "If the phone asks to allow USB debugging on this network, that's fine to leave off; only the cable is used.",
            ]
        case .freeTheDebugInterface:
            return [
                "Quit Android Studio, or any other tool that shows the phone's screen or log.",
                "Or, in Terminal: `adb kill-server`. It starts again by itself when something needs it.",
                "Then try again.",
            ]
        case .allowThisMac:
            return [
                "Wake the phone and look for the \"Allow USB debugging?\" box.",
                "Tick \"Always allow from this computer\" so this is the last time it asks, then tap Allow.",
                "If there's no box, unplug the phone and plug it back in with its screen unlocked.",
                "If the phone keeps asking even with that ticked, the adb command can read the screen instead: Settings, Screenshots, \"The adb command\" (or `--adb` on the command line).",
            ]
        }
    }

    /// A symbol for the Mac's interface, in the style `ConnectionIssue` is shown with.
    public var systemImage: String {
        switch self {
        case .enableUSBDebugging: return "cable.connector"
        case .freeTheDebugInterface: return "person.badge.key"
        case .allowThisMac: return "iphone.and.arrow.forward"
        }
    }
}
