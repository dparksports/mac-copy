import Foundation

/// ADB's wire format: every message is a 24-byte header followed by a payload.
///
/// ```
/// command   uint32   "CNXN", "AUTH", "OPEN", "OKAY", "WRTE", "CLSE"
/// arg0      uint32   a stream's local id, or the AUTH type, or the protocol version
/// arg1      uint32   a stream's remote id, or 0
/// length    uint32   payload length
/// crc32     uint32   of the payload
/// magic     uint32   command ^ 0xFFFFFFFF
/// ```
///
/// Everything is little-endian. See `FORMAT.txt` in Android's `system/core/adb`.
public struct ADBPacket: Equatable, Sendable {
    public static let headerLength = 24

    public enum Command: UInt32, Sendable {
        case connect = 0x4E58_4E43   // "CNXN"
        case auth = 0x4854_5541      // "AUTH"
        case open = 0x4E45_504F      // "OPEN"
        case ready = 0x5941_4B4F     // "OKAY"
        case write = 0x4554_5257     // "WRTE"
        case close = 0x4553_4C43     // "CLSE"
    }

    /// The AUTH `arg0` values: which step of the handshake an AUTH message belongs to.
    public enum AuthType: UInt32, Sendable {
        case token = 1       // the phone's challenge
        case signature = 2   // this Mac's answer, signed with its key
        case publicKey = 3   // this Mac's key, when the phone doesn't know it
    }

    /// The protocol version Android's own client sends, which every adbd accepts. From this
    /// version on, neither side checks a packet's checksum, so a wrong one isn't a lost packet.
    public static let version: UInt32 = 0x0100_0001

    /// Largest payload this Mac takes in one message, which is also adbd's limit. The phone
    /// states its own limit in its CNXN; the smaller of the two is honoured.
    public static let maxPayload: UInt32 = 256 * 1024

    /// What this Mac says about itself in the CNXN: a host with no optional features. A
    /// feature named here would have to be honoured, and none of them is needed.
    public static let banner = "host::"

    public let command: Command
    public let arg0: UInt32
    public let arg1: UInt32
    public let payload: Data

    public init(command: Command, arg0: UInt32 = 0, arg1: UInt32 = 0, payload: Data = Data()) {
        self.command = command
        self.arg0 = arg0
        self.arg1 = arg1
        self.payload = payload
    }

    /// One header followed by the payload, as it goes on the wire. The checksum is filled in
    /// even though current phones don't look at it: old ones do, and it costs almost nothing.
    public func encoded() -> Data {
        var out = Data(capacity: Self.headerLength + payload.count)
        out.appendLE(command.rawValue)
        out.appendLE(arg0)
        out.appendLE(arg1)
        out.appendLE(UInt32(payload.count))
        out.appendLE(Self.checksum(payload))
        out.appendLE(command.rawValue ^ 0xFFFF_FFFF)
        out.append(payload)
        return out
    }

    /// Builds a packet from its 24-byte header and its payload. Throws if the header isn't
    /// ADB at all or the payload doesn't match what the header promised. The checksum isn't
    /// checked: adbd's has been wrong on some versions, and the protocol no longer relies on it.
    public init(header: Data, payload: Data) throws {
        precondition(header.count == Self.headerLength)
        let word = header.readLE32(at: 0)
        guard let command = Command(rawValue: word) else {
            throw ADBError.malformedResponse("unknown command 0x\(String(word, radix: 16))")
        }
        guard header.readLE32(at: 20) == word ^ 0xFFFF_FFFF else {
            throw ADBError.malformedResponse("bad magic on \(command)")
        }
        let length = header.readLE32(at: 12)
        guard length == payload.count else {
            throw ADBError.malformedResponse("\(command) said \(length) bytes but \(payload.count) came")
        }
        self.init(command: command, arg0: header.readLE32(at: 4), arg1: header.readLE32(at: 8), payload: payload)
    }

    /// CRC-32 (IEEE 802.3, reflected, as zlib computes it) of the payload, which is what
    /// adbd expects in the checksum field.
    public static func checksum(_ payload: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in payload {
            crc = CRC32.table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return ~crc
    }
}

extension ADBPacket.Command: CustomStringConvertible {
    public var description: String {
        switch self {
        case .connect: return "CNXN"
        case .auth: return "AUTH"
        case .open: return "OPEN"
        case .ready: return "OKAY"
        case .write: return "WRTE"
        case .close: return "CLSE"
        }
    }
}

/// The lookup table that makes `ADBPacket.checksum` a shift and an xor a byte.
private enum CRC32 {
    static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = (value & 1) == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1
        }
        return value
    }
}

/// Little-endian reads and appends for `Data`.
extension Data {
    func readLE32(at offset: Int) -> UInt32 {
        let i = startIndex + offset
        return UInt32(self[i]) | UInt32(self[i + 1]) << 8 | UInt32(self[i + 2]) << 16 | UInt32(self[i + 3]) << 24
    }

    mutating func appendLE(_ value: UInt32) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
        append(UInt8(truncatingIfNeeded: value >> 16))
        append(UInt8(truncatingIfNeeded: value >> 24))
    }
}
