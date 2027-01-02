import Foundation
import MTPKit

/// A high-level, asynchronous view over `ADBConnection`, shaped like `PhoneSession`.
///
/// Calls run one at a time on a private queue, so a slow screenshot never stalls a cooperative
/// thread-pool thread. Exactly two things can be asked of the phone, both in `ADBService`; there
/// is no way to ask for anything else, and nothing here puts anything on the phone.
public actor ADBSession {
    public enum Stage: Sendable, Equatable {
        case connecting
        case waitingForAuthorization
        /// The phone let this Mac in only after its Allow box was answered: it didn't remember
        /// the Mac by itself. Told once the connection is through, so whoever is counting can
        /// tell a phone that keeps asking from one that remembers.
        case allowedAfterAsking
    }

    public typealias Progress = @Sendable (Stage) -> Void

    /// How the session gets from a `USBDevice` to an open transport. The real one opens the
    /// ADB interface through IOKit; tests hand in a scripted one.
    public struct Opening: Sendable {
        public var transport: @Sendable (USBDevice) throws -> any ADBTransport

        public init(transport: @escaping @Sendable (USBDevice) throws -> any ADBTransport) {
            self.transport = transport
        }

        /// Opens the phone's debugging interface through IOKit.
        public static var iokit: Opening {
            Opening(transport: { try IOKitADBTransport(device: $0) })
        }
    }

    public nonisolated let device: USBDevice?
    public nonisolated let log: DiagnosticsLog

    private let connection: ADBConnection
    private let queue: DispatchQueue
    private var isOpen = true

    /// How long to wait for the person to answer the phone's "Allow USB debugging?" box.
    public static let authorizationTimeout: TimeInterval = 90
    /// How long one command may take before the phone is given up on for it.
    public static let commandTimeout: TimeInterval = 30

    /// Opens the phone's debugging interface and gets past its authorization, or explains why not.
    public static func open(
        device: USBDevice,
        opening: Opening = .iokit,
        keys: ADBKeyStore = .standard,
        log: DiagnosticsLog = .shared,
        authorizationTimeout: TimeInterval = ADBSession.authorizationTimeout,
        progress: Progress? = nil
    ) async throws -> ADBSession {
        guard device.adbInterface != nil else { throw ADBError.debuggingOff }
        let transport: any ADBTransport
        do {
            transport = try opening.transport(device)
        } catch {
            throw ADBError.wrapping(error)
        }
        return try await open(transport: transport, device: device, keys: keys, log: log, authorizationTimeout: authorizationTimeout, progress: progress)
    }

    /// The same over a transport the caller already has, which is what tests use.
    public static func open(
        transport: any ADBTransport,
        device: USBDevice? = nil,
        keys: ADBKeyStore = .standard,
        log: DiagnosticsLog = .shared,
        authorizationTimeout: TimeInterval = ADBSession.authorizationTimeout,
        progress: Progress? = nil
    ) async throws -> ADBSession {
        let connection = ADBConnection(transport: transport, log: log)
        let queue = DispatchQueue(label: "maccopy.adb-session", qos: .userInitiated)
        let cancellation = ADBCancellation()
        let stage: @Sendable (ADBSession.Stage) -> Void = { progress?($0) }
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    queue.async {
                        continuation.resume(with: Result {
                            try connection.connect(
                                keys: keys,
                                deadline: Date().addingTimeInterval(authorizationTimeout),
                                check: { try connection.checkActive(cancellation) },
                                progress: stage
                            )
                        })
                    }
                }
            } onCancel: {
                cancellation.set()
                connection.abortIfWaiting()
            }
        } catch {
            connection.close()
            let failure = ADBError.wrapping(error)
            log.info("adb", "Didn't connect: \(failure.kind)")
            throw failure
        }
        return ADBSession(connection: connection, queue: queue, device: device, log: log)
    }

    private init(connection: ADBConnection, queue: DispatchQueue, device: USBDevice?, log: DiagnosticsLog) {
        self.connection = connection
        self.queue = queue
        self.device = device
        self.log = log
    }

    public var isReady: Bool { isOpen }

    /// Takes one screenshot of the phone's main display.
    public func screencap() async throws -> ScreenImage {
        let data = try await run { connection, cancellation in
            try connection.run(.screencap, timeout: Self.commandTimeout, check: { try connection.checkActive(cancellation) })
        }
        return try ScreenImage(png: data)
    }

    /// Drags one finger across the screen, for a scrolling screenshot. The drag goes from
    /// (`x1`, `y1`) to (`x2`, `y2`), in pixels of the screen `screencap` reports, and takes
    /// `millis`. It's the whole of what MacCopy ever does to the phone beyond reading it.
    ///
    /// The phone's answer is read, not thrown away: `input` says nothing when a swipe works,
    /// so anything it does say is a refusal or a failure no exit status ever reports back
    /// over this channel. A phone that silently ignores the swipe stays silent — this is
    /// for the phone that says why.
    public func swipe(x1: Int, y1: Int, x2: Int, y2: Int, millis: Int) async throws {
        let reply = try await run { connection, cancellation in
            try connection.run(.swipe(x1: x1, y1: y1, x2: x2, y2: y2, millis: millis), timeout: Self.commandTimeout, check: { try connection.checkActive(cancellation) })
        }
        if !reply.isEmpty,
           let said = String(data: reply, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !said.isEmpty {
            log.warning("adb", "The phone answered the swipe command: \(said.prefix(240))")
        }
    }

    /// Sends one Android key event (`KEYCODE_MOVE_HOME` = 122, `KEYCODE_PAGE_UP` = 92, etc.).
    public func keyevent(_ code: Int) async throws {
        let reply = try await run { connection, cancellation in
            try connection.run(.keyevent(code: code), timeout: Self.commandTimeout, check: { try connection.checkActive(cancellation) })
        }
        if !reply.isEmpty,
           let said = String(data: reply, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !said.isEmpty {
            log.warning("adb", "The phone answered the keyevent command: \(said.prefix(240))")
        }
    }

    /// Sends one pointer-based mouse wheel scroll at `(x, y)` along `AXIS_VSCROLL`.
    public func scroll(x: Int, y: Int, vscroll: Int) async throws {
        let reply = try await run { connection, cancellation in
            try connection.run(.scroll(x: x, y: y, vscroll: vscroll), timeout: Self.commandTimeout, check: { try connection.checkActive(cancellation) })
        }
        if !reply.isEmpty,
           let said = String(data: reply, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !said.isEmpty {
            log.warning("adb", "The phone answered the scroll command: \(said.prefix(240))")
        }
    }

    /// Closes the connection and lets go of the phone's debug interface.
    public func close() async {
        guard isOpen else { return }
        isOpen = false
        // A read still waiting on the phone is given up on first: the session queue runs one
        // thing at a time, so the close below would otherwise wait out its timeout.
        connection.abortIfWaiting()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                self.connection.close()
                continuation.resume()
            }
        }
        log.info("adb", "Session closed")
    }

    /// Runs `body` on the session queue, one call at a time, and closes the connection when a
    /// failure leaves it unusable.
    @discardableResult
    private func run<T>(_ body: @escaping (ADBConnection, ADBCancellation) throws -> T) async throws -> T {
        guard isOpen else { throw ADBError.notConnected }
        let cancellation = ADBCancellation()
        let connection = self.connection
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                    queue.async {
                        continuation.resume(with: Result { try body(connection, cancellation) })
                    }
                }
            } onCancel: {
                cancellation.set()
                connection.abortIfWaiting()
            }
        } catch {
            let failure = ADBError.wrapping(error)
            if failure.isFatal { await close() }
            throw failure
        }
    }
}
