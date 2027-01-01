import Foundation
import Security
@testable import ADBKit

/// A cable with whatever the test scripted on the other end: it hands back the bytes it was
/// given, a piece at a time, keeps what the Mac wrote, and lets a scripted phone answer it.
final class ScriptedTransport: ADBTransport, @unchecked Sendable {
    let maxPacketSize = 512
    private let lock = NSLock()
    private var incoming: Data
    private let piece: Int
    private var quietReads: Int
    private var reads = 0
    private let quietEvery: Int
    private let quietDelay: TimeInterval
    private var dropped = false
    private var unparsed = Data()
    private var responder: (@Sendable (ADBPacket) -> [ADBPacket])?
    private(set) var written = Data()
    private(set) var aborted = false
    private var closed = false

    /// The first `quietReads` reads, and then every `quietEvery`-th one, answer "nothing yet".
    init(_ incoming: Data = Data(), piece: Int = 64 * 1024, quietReads: Int = 0, quietEvery: Int = 0, quietDelay: TimeInterval = 0) {
        self.incoming = incoming
        self.piece = piece
        self.quietReads = quietReads
        self.quietEvery = quietEvery
        self.quietDelay = quietDelay
    }

    /// Makes the phone answer whatever the Mac writes, packet for packet.
    func onWrite(_ responder: @escaping @Sendable (ADBPacket) -> [ADBPacket]) {
        lock.lock()
        self.responder = responder
        lock.unlock()
    }

    /// Makes the next `count` reads come back empty.
    func beQuiet(forReads count: Int) {
        lock.lock()
        quietReads = count
        lock.unlock()
    }

    /// Queues more for the Mac to read.
    func send(_ data: Data) {
        lock.lock()
        incoming.append(data)
        lock.unlock()
    }

    /// From now on the cable is out: every read fails for good.
    func dropConnection() {
        lock.lock()
        dropped = true
        lock.unlock()
    }

    var hasNothingLeft: Bool {
        lock.lock()
        defer { lock.unlock() }
        return incoming.isEmpty
    }

    func read(into buffer: UnsafeMutableRawBufferPointer, timeout: TimeInterval) throws -> Int {
        lock.lock()
        if closed { lock.unlock(); throw ADBTransportError.closed }
        if dropped { lock.unlock(); throw ADBTransportError.disconnected }
        reads += 1
        let quiet = quietReads > 0 || (quietEvery > 0 && reads % quietEvery == 0)
        if quietReads > 0 { quietReads -= 1 }
        if !quiet, !incoming.isEmpty {
            let count = min(buffer.count, piece, incoming.count)
            let head = incoming.prefix(count)
            _ = head.withUnsafeBytes { raw in
                if let base = raw.baseAddress, let destination = buffer.baseAddress {
                    destination.copyMemory(from: base, byteCount: count)
                }
            }
            incoming.removeFirst(count)
            lock.unlock()
            return count
        }
        lock.unlock()
        if quietDelay > 0 { Thread.sleep(forTimeInterval: quietDelay) }
        throw ADBTransportError.timeout
    }

    func write(_ buffer: UnsafeRawBufferPointer, timeout: TimeInterval) throws {
        lock.lock()
        if closed { lock.unlock(); throw ADBTransportError.closed }
        written.append(contentsOf: buffer)
        unparsed.append(contentsOf: buffer)
        var fresh: [ADBPacket] = []
        while let packet = ScriptedTransport.packet(atHeadOf: &unparsed) {
            fresh.append(packet)
        }
        let responder = self.responder
        lock.unlock()
        for packet in fresh {
            let reply = responder?(packet) ?? []
            guard !reply.isEmpty else { continue }
            lock.lock()
            for item in reply { incoming.append(item.encoded()) }
            lock.unlock()
        }
    }

    func abort() {
        lock.lock()
        aborted = true
        lock.unlock()
    }

    func close() {
        lock.lock()
        closed = true
        lock.unlock()
    }

    /// Everything the Mac has written so far, as packets.
    var packetsWritten: [ADBPacket] {
        lock.lock()
        defer { lock.unlock() }
        var rest = written
        var packets: [ADBPacket] = []
        while let packet = ScriptedTransport.packet(atHeadOf: &rest) {
            packets.append(packet)
        }
        return packets
    }

    /// The packet at the front of `data`, if a whole one is there, taking it off.
    private static func packet(atHeadOf data: inout Data) -> ADBPacket? {
        guard data.count >= ADBPacket.headerLength else { return nil }
        let length = Int(data.readLE32(at: 12))
        guard data.count >= ADBPacket.headerLength + length else { return nil }
        let header = Data(data.prefix(ADBPacket.headerLength))
        let payload = Data(data.dropFirst(ADBPacket.headerLength).prefix(length))
        data.removeFirst(ADBPacket.headerLength + length)
        return try! ADBPacket(header: header, payload: payload)
    }
}

/// The phone's side of the handshake and of commands, behaving as adbd does: it challenges
/// once, turns a signature down by challenging again, says nothing at all when the person
/// taps Deny, and closes a refused stream before acknowledging it.
final class FakeAdbd: @unchecked Sendable {
    enum Authorization {
        /// The signature is checked, and accepted if it's this Mac's: a phone that remembers it.
        case knowsThisMac(ADBKeyStore)
        /// The first signature is turned down. Then the public key is either allowed or ignored,
        /// which is what tapping Deny does: the phone never says no, it just never answers.
        case asks(allow: Bool)
    }

    let transport: ScriptedTransport
    private let lock = NSLock()
    private let authorization: Authorization
    private var token = Data((0..<20).map { UInt8(($0 * 7 + 3) % 256) })
    private var replied = false
    /// What each command answers, by service name, in the chunks it's sent in.
    private var replies: [String: [Data]] = [:]
    /// Commands whose stream is closed before it opens.
    private var refused: Set<String> = []
    /// Commands whose stream opens and then never says anything more.
    private var stalled: Set<String> = []
    /// Commands on which the cable comes out.
    private var diesOn: Set<String> = []
    private(set) var opened: [String] = []
    private(set) var tokensSent = 0
    private(set) var publicKeys: [String] = []

    /// `quietReads` is how many reads start with "nothing yet", for tests about waiting.
    init(authorization: Authorization, quietReads: Int = 0) {
        self.authorization = authorization
        transport = ScriptedTransport(quietReads: quietReads)
        let transport = self.transport
        transport.onWrite { [weak self] packet in
            guard let self else { return [] }
            return self.answer(packet, over: transport)
        }
    }

    func replies(to service: String, with chunks: [Data]) {
        lock.lock()
        replies[service] = chunks
        lock.unlock()
    }

    func beQuiet(forReads count: Int) {
        transport.beQuiet(forReads: count)
    }

    func refuses(_ service: String) {
        lock.lock()
        refused.insert(service)
        lock.unlock()
    }

    func stalls(on service: String) {
        lock.lock()
        stalled.insert(service)
        lock.unlock()
    }

    func dies(on service: String) {
        lock.lock()
        diesOn.insert(service)
        lock.unlock()
    }

    private func answer(_ packet: ADBPacket, over transport: ScriptedTransport) -> [ADBPacket] {
        lock.lock()
        defer { lock.unlock() }
        switch packet.command {
        case .connect:
            // One challenge starts things off. A phone with no security would say CNXN here.
            tokensSent += 1
            return [ADBPacket(command: .auth, arg0: ADBPacket.AuthType.token.rawValue, payload: token)]
        case .auth:
            if packet.arg0 == ADBPacket.AuthType.signature.rawValue {
                guard case .knowsThisMac(let keys) = authorization, Self.accepts(packet.payload, for: token, signedBy: keys) else {
                    // Turned down: a new challenge, so the Mac sends its public key next.
                    tokensSent += 1
                    token = Data(token.map { $0 &+ 1 })
                    return [ADBPacket(command: .auth, arg0: ADBPacket.AuthType.token.rawValue, payload: token)]
                }
                return [Self.connected]
            }
            publicKeys.append(String(decoding: packet.payload, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\0")))
            if case .asks(allow: true) = authorization { return [Self.connected] }
            return []
        case .open:
            let service = String(decoding: packet.payload, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
            opened.append(service)
            if diesOn.contains(service) {
                transport.dropConnection()
                return []
            }
            if refused.contains(service) { return [ADBPacket(command: .close, arg0: 0, arg1: packet.arg0)] }
            var reply = [ADBPacket(command: .ready, arg0: 501, arg1: packet.arg0)]
            if !stalled.contains(service) {
                for chunk in replies[service] ?? [] {
                    reply.append(ADBPacket(command: .write, arg0: 501, arg1: packet.arg0, payload: chunk))
                }
                reply.append(ADBPacket(command: .close, arg0: 501, arg1: packet.arg0))
            }
            return reply
        case .ready, .close:
            return []
        case .write:
            return []
        }
    }

    private static let connected = ADBPacket(
        command: .connect,
        arg0: ADBPacket.version,
        arg1: ADBPacket.maxPayload,
        payload: Data("device::ro.product.name=a53x;ro.product.model=SM-A426U1;ro.product.device=a53x\0".utf8)
    )

    /// Whether `signature` is the token signed with the key's private half, as adbd checks it.
    private static func accepts(_ signature: Data, for token: Data, signedBy keys: ADBKeyStore) -> Bool {
        guard let privateHalf = try? keys.privateKey(), let publicHalf = SecKeyCopyPublicKey(privateHalf) else { return false }
        return isAdbSignature(signature, of: token, by: publicHalf)
    }
}

/// Gathers the stages a session reports, from whatever thread it reports them on.
final class StageRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ADBSession.Stage] = []

    var stages: [ADBSession.Stage] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func record(_ stage: ADBSession.Stage) {
        lock.lock()
        stored.append(stage)
        lock.unlock()
    }
}

/// Polls until `condition` holds, giving up after `timeout` seconds.
func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

/// A unique temporary directory; the caller removes it when done.
func makeTemporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("maccopy-adb-tests-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
