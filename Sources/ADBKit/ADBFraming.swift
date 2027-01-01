import Foundation

/// One conversation over an `ADBTransport`: sends packets whole, and reads them back whole
/// however the USB layer chose to split them. Used from one thread at a time.
final class ADBFraming: @unchecked Sendable {
    private let transport: any ADBTransport
    private var buffered = Data()

    init(transport: any ADBTransport) {
        self.transport = transport
    }

    /// Sends one packet, in pieces if the transport has a small buffer.
    func send(_ packet: ADBPacket) throws {
        let wire = packet.encoded()
        try wire.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let end = min(raw.count, offset + Self.writeChunk)
                try transport.write(UnsafeRawBufferPointer(rebasing: raw[offset..<end]), timeout: Self.writeTimeout)
                offset = end
            }
        }
    }

    /// Reads until one whole packet has arrived and returns it. A read that comes back empty
    /// just means nothing arrived in that second: it's tried again until `deadline`. `check` is
    /// asked between reads whether to give up, which is how a stop from the Mac gets through.
    func receive(until deadline: Date, check: () throws -> Void) throws -> ADBPacket {
        while true {
            try check()
            if let packet = try decodeBuffered() {
                buffered.removeFirst(ADBPacket.headerLength + packet.payload.count)
                return packet
            }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw ADBTransportError.timeout }
            let chunk = UnsafeMutableRawBufferPointer.allocate(byteCount: Self.readChunk, alignment: 16)
            defer { chunk.deallocate() }
            let got: Int
            do {
                got = try transport.read(into: chunk, timeout: min(remaining, Self.readTimeout))
            } catch ADBTransportError.timeout {
                // A quiet second. The deadline, not this read, decides when waiting is over.
                continue
            }
            guard got > 0 else { continue }
            buffered.append(contentsOf: UnsafeRawBufferPointer(start: chunk.baseAddress, count: got))
            if buffered.count > Int(ADBPacket.maxPayload) * 2 {
                throw ADBError.malformedResponse("half a megabyte without a whole message")
            }
        }
    }

    /// Drops anything partially read, for when the connection is closed for good.
    func discardBuffered() {
        buffered.removeAll()
    }

    /// Parses the packet at the head of `buffered`, if a whole one is there. A header that
    /// isn't ADB is an error rather than "keep waiting", since more bytes won't fix it.
    private func decodeBuffered() throws -> ADBPacket? {
        guard buffered.count >= ADBPacket.headerLength else { return nil }
        let header = Data(buffered.prefix(ADBPacket.headerLength))
        let command = header.readLE32(at: 0)
        let length = header.readLE32(at: 12)
        guard ADBPacket.Command(rawValue: command) != nil, header.readLE32(at: 20) == command ^ 0xFFFF_FFFF else {
            throw ADBError.malformedResponse("the phone sent something that isn't ADB")
        }
        guard length <= ADBPacket.maxPayload else {
            throw ADBError.malformedResponse("payload of \(length) bytes is over the limit")
        }
        guard buffered.count >= ADBPacket.headerLength + Int(length) else { return nil }
        // Data's indices move as its head is consumed, so everything is relative to startIndex.
        let payloadStart = buffered.startIndex + ADBPacket.headerLength
        let payload = Data(buffered[payloadStart..<(payloadStart + Int(length))])
        return try ADBPacket(header: header, payload: payload)
    }

    private static let writeChunk = 16 * 1024
    private static let writeTimeout: TimeInterval = 10
    private static let readChunk = 64 * 1024
    /// How long one USB read waits for data before coming back empty and being tried again.
    private static let readTimeout: TimeInterval = 1
}
