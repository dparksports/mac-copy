import CryptoKit
import Foundation
import Security

/// What a simulated phone shows: asked for a picture of its screen, the way `screencap` asks,
/// and told of a finger dragged across it, the way `input swipe` does.
public protocol SimulatedDisplay: Sendable {
    /// The screen as it is now, as a PNG.
    func screenPNG() -> Data
    func drag(x1: Int, y1: Int, x2: Int, y2: Int, millis: Int)
}

/// An Android phone's debug service with a `SimulatedDisplay` behind it and nothing else: it
/// remembers this Mac, answers `screencap` from the display, and passes `input swipe` on to it.
/// For `maccopy demo`, and for trying a capture with no phone on the cable.
///
///     let keys = ADBKeyStore(fileURL: somewhereTemporary)
///     let phone = SimulatedAdbd(display: SimulatedChatScreen(), keys: keys)
///     let session = try await ADBSession.open(transport: phone.makeTransport(), keys: keys)
public final class SimulatedAdbd: @unchecked Sendable {
    public static let model = "Pixel 9 (simulated)"

    private let lock = NSLock()
    private let display: any SimulatedDisplay
    private let keys: ADBKeyStore
    private let cable: SimulatedCable
    private var token = Data((0..<20).map { UInt8(($0 * 7 + 3) % 256) })
    /// Every command the Mac has opened, in order.
    private var commands: [String] = []

    public init(display: any SimulatedDisplay, keys: ADBKeyStore) {
        self.display = display
        self.keys = keys
        cable = SimulatedCable()
        // The cable keeps its phone alive for as long as it's open: a session holds only the cable.
        cable.answer(with: self)
    }

    /// The Mac's end of the cable, for `ADBSession.open(transport:)`.
    public func makeTransport() -> any ADBTransport {
        cable
    }

    /// Every command the Mac has run, in order, such as "exec:screencap -p".
    public var commandsRun: [String] {
        lock.lock()
        defer { lock.unlock() }
        return commands
    }

    func answer(_ packet: ADBPacket) -> [ADBPacket] {
        lock.lock()
        defer { lock.unlock() }
        switch packet.command {
        case .connect:
            // As a phone with USB debugging on does: a challenge, to be signed.
            return [ADBPacket(command: .auth, arg0: ADBPacket.AuthType.token.rawValue, payload: token)]
        case .auth:
            guard packet.arg0 == ADBPacket.AuthType.signature.rawValue, Self.accepts(packet.payload, for: token, signedBy: keys) else { return [] }
            return [Self.connected]
        case .open:
            let service = String(decoding: packet.payload, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
            commands.append(service)
            guard let output = Self.run(service, on: display) else {
                // Before saying anything else about it, as adbd does with a command it won't run.
                return [ADBPacket(command: .close, arg0: 0, arg1: packet.arg0)]
            }
            return [ADBPacket(command: .ready, arg0: Self.localID, arg1: packet.arg0)]
                + output.map { ADBPacket(command: .write, arg0: Self.localID, arg1: packet.arg0, payload: $0) }
                + [ADBPacket(command: .close, arg0: Self.localID, arg1: packet.arg0)]
        case .ready, .close, .write:
            return []
        }
    }

    private static let localID: UInt32 = 501

    private static let connected = ADBPacket(
        command: .connect,
        arg0: ADBPacket.version,
        arg1: ADBPacket.maxPayload,
        payload: Data("device::ro.product.name=tegu;ro.product.model=\(model);ro.product.device=tegu\0".utf8)
    )

    /// What `exec:` on the phone would print, in the pieces it goes over the cable in; nil for
    /// a command the phone has no `screencap` or `input` for.
    private static func run(_ service: String, on display: any SimulatedDisplay) -> [Data]? {
        if service == ADBService.screencap.name {
            return [display.screenPNG()]
        }
        if Self.keyevent(in: service) != nil || Self.scroll(in: service) != nil {
            return []
        }
        guard let swipe = Self.swipe(in: service) else { return nil }
        display.drag(x1: swipe.x1, y1: swipe.y1, x2: swipe.x2, y2: swipe.y2, millis: swipe.millis)
        return []
    }

    private static func scroll(in service: String) -> (x: Int, y: Int, vscroll: Int)? {
        let words = service.split(separator: " ")
        guard words.count == 7,
              words[0] == "exec:input", words[1] == "mouse", words[2] == "scroll",
              words[5] == "--axis", words[6].hasPrefix("VSCROLL,") else { return nil }
        guard let x = Int(words[3]), let y = Int(words[4]),
              let v = Int(words[6].dropFirst("VSCROLL,".count)) else { return nil }
        return (x, y, v)
    }

    private static func keyevent(in service: String) -> Int? {
        let words = service.split(separator: " ")
        guard words.count == 3, words[0] == "exec:input", words[1] == "keyevent" else { return nil }
        return Int(words[2])
    }

    /// The drag an `exec:input swipe x1 y1 x2 y2 millis` names.
    private static func swipe(in service: String) -> (x1: Int, y1: Int, x2: Int, y2: Int, millis: Int)? {
        let words = service.split(separator: " ")
        guard words.count == 7, words[0] == "exec:input", words[1] == "swipe" else { return nil }
        let numbers = words.dropFirst(2).compactMap { Int($0) }
        guard numbers.count == 5 else { return nil }
        return (numbers[0], numbers[1], numbers[2], numbers[3], numbers[4])
    }

    /// Whether `signature` is the token signed with the key's private half, as adbd checks it.
    private static func accepts(_ signature: Data, for token: Data, signedBy keys: ADBKeyStore) -> Bool {
        guard let privateHalf = try? keys.privateKey(), let publicHalf = SecKeyCopyPublicKey(privateHalf) else { return false }
        return isAdbSignature(signature, of: token, by: publicHalf)
    }
}

/// Whether `signature` is what adbd accepts for `token`: RSA PKCS#1 v1.5 over the SHA-1
/// DigestInfo of the token, checked by rebuilding the signed block and raising the signature to
/// the public exponent with the raw RSA algorithm, which has to give that block back.
func isAdbSignature(_ signature: Data, of token: Data, by publicHalf: SecKey) -> Bool {
    // DigestInfo(SHA-1): SEQUENCE { SEQUENCE { OID 1.3.14.3.2.26, NULL }, OCTET STRING hash }
    let digestInfo: [UInt8] = [0x30, 0x21, 0x30, 0x09, 0x06, 0x05, 0x2B, 0x0E, 0x03, 0x02, 0x1A, 0x05, 0x00, 0x04, 0x14]
        + Array(Insecure.SHA1.hash(data: token))
    guard signature.count >= 3 + digestInfo.count + 8 else { return false }
    // 0x00 0x01, as many 0xFF as it takes, 0x00, then the DigestInfo.
    let padding = [UInt8](repeating: 0xFF, count: signature.count - 3 - digestInfo.count)
    let block = Data([0x00, 0x01] + padding + [0x00] + digestInfo)
    var error: Unmanaged<CFError>?
    guard let recovered = SecKeyCreateEncryptedData(publicHalf, .rsaEncryptionRaw, signature as CFData, &error) else { return false }
    return (recovered as Data) == block
}

/// The Mac's end of the cable to a `SimulatedAdbd`. What the phone says waits in a queue; what
/// the Mac says is answered on the spot. When nothing is waiting, a read says "nothing yet",
/// as a real one times out, and the layer above keeps asking.
public final class SimulatedCable: ADBTransport, @unchecked Sendable {
    public let maxPacketSize = 512
    private let lock = NSLock()
    private var incoming = Data()
    private var unparsed = Data()
    private var responder: (@Sendable (ADBPacket) -> [ADBPacket])?
    private var closed = false
    private(set) var written: [ADBPacket] = []
    private var writtenRaw = Data()


    /// Makes `phone` answer whatever the Mac writes, packet for packet, until the cable closes.
    func answer(with phone: SimulatedAdbd) {
        lock.lock()
        responder = { phone.answer($0) }
        lock.unlock()
    }

    public func read(into buffer: UnsafeMutableRawBufferPointer, timeout: TimeInterval) throws -> Int {
        lock.lock()
        if closed {
            lock.unlock()
            throw ADBTransportError.closed
        }
        guard !incoming.isEmpty else {
            lock.unlock()
            // A moment's quiet before "nothing yet", as a real cable has, so that asking again
            // isn't a busy loop.
            Thread.sleep(forTimeInterval: 0.002)
            throw ADBTransportError.timeout
        }
        let count = min(buffer.count, 64 * 1024, incoming.count)
        let head = incoming.prefix(count)
        head.withUnsafeBytes { raw in
            if let base = raw.baseAddress, let destination = buffer.baseAddress {
                destination.copyMemory(from: base, byteCount: count)
            }
        }
        incoming.removeFirst(count)
        lock.unlock()
        return count
    }

    public func write(_ buffer: UnsafeRawBufferPointer, timeout: TimeInterval) throws {
        lock.lock()
        if closed { lock.unlock(); throw ADBTransportError.closed }
        writtenRaw.append(contentsOf: buffer)
        unparsed.append(contentsOf: buffer)
        var fresh: [ADBPacket] = []
        while let packet = Self.packet(atHeadOf: &unparsed) {
            fresh.append(packet)
        }
        written += fresh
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

    public func abort() {}

    public func close() {
        lock.lock()
        closed = true
        responder = nil
        lock.unlock()
    }

    /// Everything the Mac has written so far, as packets.
    public var packetsWritten: [ADBPacket] {
        lock.lock()
        defer { lock.unlock() }
        return written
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
