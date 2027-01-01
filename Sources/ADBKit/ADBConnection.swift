import Foundation
import MTPKit
import os

/// The flag a cancelled task raises, read between packets on the session queue.
final class ADBCancellation: @unchecked Sendable {
    private let flag = OSAllocatedUnfairLock(initialState: false)
    var isSet: Bool { flag.withLock { $0 } }
    func set() { flag.withLock { $0 = true } }
}

/// One open connection to the phone's debug service.
///
/// Like `MTPConnection`, everything here blocks and is meant to be called from the
/// connection's own thread, one thing at a time; `ADBSession` is what runs it. The only
/// commands that can go over it are the two in `ADBService`.
final class ADBConnection: @unchecked Sendable {
    /// Asked between packets whether to give up; a stop from the Mac or a close throws here.
    typealias Check = () throws -> Void

    /// The AUTH TOKEN is a SHA-1 digest, so it is always this long.
    private static let tokenLength = 20

    private let transport: any ADBTransport
    private let framing: ADBFraming
    private let log: DiagnosticsLog
    private let inCommand = OSAllocatedUnfairLock(initialState: false)
    private let closing = OSAllocatedUnfairLock(initialState: false)
    /// The smaller of what both sides take, once the phone has said.
    private var maxPayload: UInt32 = ADBPacket.maxPayload
    /// Local ids count up from 1; the phone's ids arrive in its packets.
    private var nextLocalID: UInt32 = 1

    init(transport: any ADBTransport, log: DiagnosticsLog) {
        self.transport = transport
        self.framing = ADBFraming(transport: transport)
        self.log = log
    }

    /// Largest payload the phone takes in one message.
    var largestMessage: UInt32 { maxPayload }

    /// Says hello and gets past the phone's authorization. Reports `.waitingForAuthorization`
    /// once the phone has been shown its dialog. Throws `authorizationPending` if the phone
    /// hasn't said yes by `deadline`, which is what happens when the person walks away or taps
    /// Deny: the phone doesn't say no, it just never answers.
    ///
    /// The phone answers the hello with a challenge. The first challenge is answered with a
    /// signature, which is all it takes if the phone knows this Mac; the second with the public
    /// key, which makes the phone show "Allow USB debugging?"; and so on, one after the other,
    /// which is what adb's own client does with one key.
    func connect(keys: ADBKeyStore, deadline: Date, check: Check, progress: (ADBSession.Stage) -> Void) throws {
        try begin()
        defer { end() }
        progress(.connecting)
        try framing.send(ADBPacket(command: .connect, arg0: ADBPacket.version, arg1: ADBPacket.maxPayload, payload: Data((ADBPacket.banner + "\0").utf8)))
        var challenges = 0
        var asked = false
        do {
            while true {
                let packet = try framing.receive(until: deadline, check: check)
                switch packet.command {
                case .connect:
                    maxPayload = min(ADBPacket.maxPayload, max(4096, packet.arg1))
                    log.info("adb", challenges == 1
                        ? "Connected; the phone remembered this Mac and answered the signature alone (messages up to \(maxPayload) bytes)"
                        : "Connected after the phone's Allow box was answered (messages up to \(maxPayload) bytes)")
                    if asked { progress(.allowedAfterAsking) }
                    return
                case .auth:
                    guard packet.arg0 == ADBPacket.AuthType.token.rawValue else {
                        throw ADBError.malformedResponse("unexpected AUTH type \(packet.arg0) from the phone")
                    }
                    guard packet.payload.count == Self.tokenLength else {
                        throw ADBError.malformedResponse("an AUTH TOKEN of \(packet.payload.count) bytes, not \(Self.tokenLength)")
                    }
                    challenges += 1
                    if challenges % 2 == 1 {
                        let signature = try keys.sign(packet.payload)
                        try framing.send(ADBPacket(command: .auth, arg0: ADBPacket.AuthType.signature.rawValue, payload: signature))
                        log.debug("adb", "Answered AUTH challenge \(challenges) with this Mac's signature")
                    } else {
                        let line = try keys.publicKeyLine()
                        try framing.send(ADBPacket(command: .auth, arg0: ADBPacket.AuthType.publicKey.rawValue, payload: Data((line + "\0").utf8)))
                        asked = true
                        progress(.waitingForAuthorization)
                        if let fingerprint = try? keys.fingerprint() {
                            log.info("adb", "Offered this Mac's key (fingerprint \(fingerprint)); the phone is showing the \"Allow USB debugging?\" box")
                        }
                    }
                case .close:
                    throw ADBError.authorizationRefused
                case .ready, .write, .open:
                    throw ADBError.malformedResponse("unexpected \(packet.command) during the handshake")
                }
            }
        } catch ADBTransportError.timeout {
            throw asked ? ADBError.authorizationPending : ADBError.notReady
        }
    }

    /// Opens a stream for `service`, reads everything it sends, and closes it. This is the
    /// whole of ADB's stream protocol: OPEN, a run of WRTE each answered with OKAY, then CLSE
    /// each way. A stream the phone closes before it opens was refused, and is reported as
    /// that rather than as an empty answer.
    func run(_ service: ADBService, timeout: TimeInterval, check: Check) throws -> Data {
        try begin()
        defer { end() }
        let localID = nextLocalID
        nextLocalID += 1
        log.debug("adb", "Running \(service)")
        try framing.send(ADBPacket(command: .open, arg0: localID, arg1: 0, payload: Data((service.name + "\0").utf8)))

        let deadline = Date().addingTimeInterval(timeout)
        var remoteID: UInt32?
        var received = Data()
        while true {
            let packet = try framing.receive(until: deadline, check: check)
            // Anything about another stream isn't ours to read; a close is acknowledged so the
            // phone forgets it.
            guard packet.arg1 == localID else {
                if packet.command == .close, packet.arg0 != 0 {
                    try framing.send(ADBPacket(command: .close, arg0: localID, arg1: packet.arg0))
                }
                continue
            }
            switch packet.command {
            case .ready:
                guard remoteID == nil else {
                    throw ADBError.malformedResponse("stray OKAY on stream \(localID)")
                }
                remoteID = packet.arg0
            case .write:
                guard let remote = remoteID, packet.arg0 == remote else {
                    throw ADBError.malformedResponse("data on a stream that never opened")
                }
                received.append(packet.payload)
                try framing.send(ADBPacket(command: .ready, arg0: localID, arg1: remote))
            case .close:
                if let remote = remoteID {
                    try framing.send(ADBPacket(command: .close, arg0: localID, arg1: remote))
                }
                guard remoteID != nil else { throw ADBError.serviceRefused(received.firstLineOfText) }
                log.debug("adb", "\(service) sent \(received.count) bytes")
                return received
            case .auth:
                // The phone asks again mid-session only after it has forgotten this Mac, and
                // only a new connection answers that.
                log.info("adb", "The phone asked for authorization again mid-session; it has forgotten this Mac")
                throw ADBError.authorizationPending
            case .connect, .open:
                throw ADBError.malformedResponse("unexpected \(packet.command) on an open stream")
            }
        }
    }

    /// Unblocks a pending read from another thread, exactly once, so a close doesn't sit out
    /// a timeout. The connection can't be used again afterwards.
    func abortIfWaiting() {
        guard inCommand.withLock({ $0 }) else { return }
        closing.withLock { $0 = true }
        transport.abort()
    }

    func close() {
        closing.withLock { $0 = true }
        transport.abort()
        transport.close()
        framing.discardBuffered()
    }

    /// Whether to carry on: not stopped from the Mac, and not closed.
    func checkActive(_ cancellation: ADBCancellation) throws {
        if cancellation.isSet { throw ADBError.cancelled }
        if closing.withLock({ $0 }) { throw ADBTransportError.aborted }
    }

    private func begin() throws {
        guard !closing.withLock({ $0 }) else { throw ADBTransportError.closed }
        inCommand.withLock { $0 = true }
    }

    private func end() {
        inCommand.withLock { $0 = false }
    }

}
