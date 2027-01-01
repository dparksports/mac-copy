import Foundation
import IOKit
import Testing
@testable import ADBKit

/// The wire format, and reading it back however the cable split it.
@Suite struct PacketAndFramingTests {
    @Test func theCommandWordsAreTheOnesAdbdUses() {
        #expect(ADBPacket.Command.connect.rawValue == 0x4E58_4E43)   // "CNXN"
        #expect(ADBPacket.Command.auth.rawValue == 0x4854_5541)      // "AUTH"
        #expect(ADBPacket.Command.open.rawValue == 0x4E45_504F)      // "OPEN"
        #expect(ADBPacket.Command.ready.rawValue == 0x5941_4B4F)     // "OKAY"
        #expect(ADBPacket.Command.write.rawValue == 0x4554_5257)     // "WRTE"
        #expect(ADBPacket.Command.close.rawValue == 0x4553_4C43)     // "CLSE"
        // The version current phones speak, and the payload limit both sides assume.
        #expect(ADBPacket.version == 0x0100_0001)
        #expect(ADBPacket.maxPayload == 256 * 1024)
    }

    @Test func theChecksumIsTheStandardCrc32() {
        #expect(ADBPacket.checksum(Data("123456789".utf8)) == 0xCBF4_3926)
        #expect(ADBPacket.checksum(Data()) == 0)
    }

    @Test func aPacketGoesOnTheWireLittleEndianWithItsChecksum() {
        let packet = ADBPacket(command: .write, arg0: 7, arg1: 9, payload: Data([1, 2, 3]))
        let wire = packet.encoded()
        #expect(wire.count == ADBPacket.headerLength + 3)
        #expect(wire.readLE32(at: 0) == 0x4554_5257)
        #expect(wire.readLE32(at: 4) == 7)
        #expect(wire.readLE32(at: 8) == 9)
        #expect(wire.readLE32(at: 12) == 3)
        #expect(wire.readLE32(at: 16) == ADBPacket.checksum(Data([1, 2, 3])))
        #expect(wire.readLE32(at: 20) == 0x4554_5257 ^ 0xFFFF_FFFF)
        #expect(Array(wire.dropFirst(24)) == [1, 2, 3])
    }

    @Test func aPacketComesBackFromItsHeaderAndPayload() throws {
        let packet = ADBPacket(command: .auth, arg0: 1, arg1: 0, payload: Data(repeating: 0xAB, count: 20))
        let wire = packet.encoded()
        let read = try ADBPacket(header: Data(wire.prefix(24)), payload: Data(wire.dropFirst(24)))
        #expect(read == packet)
    }

    @Test func aHeaderThatIsntADBIsAMalformedResponse() {
        let good = ADBPacket(command: .connect, arg0: 1, arg1: 2, payload: Data([9])).encoded()
        var badMagic = good
        badMagic[20] = 0
        #expect(throws: ADBError.malformedResponse("bad magic on CNXN")) {
            try ADBPacket(header: Data(badMagic.prefix(24)), payload: Data([9]))
        }
        var unknown = good
        unknown[0] = 0x42
        unknown[20] = unknown[0] ^ 0xFF
        #expect(throws: ADBError.malformedResponse("unknown command 0x4e584e42")) {
            try ADBPacket(header: Data(unknown.prefix(24)), payload: Data([9]))
        }
        #expect(throws: ADBError.malformedResponse("CNXN said 1 bytes but 0 came")) {
            try ADBPacket(header: Data(good.prefix(24)), payload: Data())
        }
    }

    @Test func transportStatusesMapOntoTheirOwnCases() {
        #expect(ADBTransportError.from(1005) == .timeout)     // CUSBX_ERR_TIMEOUT
        #expect(ADBTransportError.from(1002) == .busy)        // CUSBX_ERR_BUSY
        #expect(ADBTransportError.from(1006) == .aborted)     // CUSBX_ERR_ABORTED
        #expect(ADBTransportError.from(1004) == .closed)      // CUSBX_ERR_CLOSED
        #expect(ADBTransportError.from(Int32(kIOReturnNoDevice)) == .disconnected)
        #expect(ADBTransportError.from(12345) == .system(code: 12345))
    }

    // MARK: Framing

    private let soon: Date = .distantFuture

    @Test func aPacketSplitAcrossManyReadsIsReadBackWhole() throws {
        let packets = [
            ADBPacket(command: .connect, arg0: ADBPacket.version, arg1: 4096, payload: Data("device::sm-a426u;ro.product.name=…\0".utf8)),
            ADBPacket(command: .write, arg0: 1, arg1: 2, payload: Data(repeating: 0x5A, count: 5000)),
        ]
        let wire = packets.map { $0.encoded() }.reduce(into: Data()) { $0.append($1) }
        let framing = ADBFraming(transport: ScriptedTransport(wire, piece: 7))
        let first = try framing.receive(until: soon, check: {})
        let second = try framing.receive(until: soon, check: {})
        #expect(first == packets[0])
        #expect(second == packets[1])
    }

    @Test func twoPacketsInOneReadComeBackOneEach() throws {
        let wire = ADBPacket(command: .ready, arg0: 3, arg1: 1).encoded() + ADBPacket(command: .close, arg0: 3, arg1: 1).encoded()
        let transport = ScriptedTransport(wire, piece: 64 * 1024)
        let framing = ADBFraming(transport: transport)
        let first = try framing.receive(until: soon, check: {})
        let second = try framing.receive(until: soon, check: {})
        #expect(first.command == .ready)
        #expect(second.command == .close)
        #expect(transport.hasNothingLeft)
    }

    @Test func aQuietSecondIsWaitedOutUntilTheDeadline() throws {
        // The regression this guards: a read that times out used to end the whole wait, so a
        // screenshot that took more than a second to start came back as "no response in time".
        let wire = ADBPacket(command: .ready, arg0: 3, arg1: 1).encoded()
        let framing = ADBFraming(transport: ScriptedTransport(wire, piece: 3, quietReads: 3, quietEvery: 2))
        let packet = try framing.receive(until: Date().addingTimeInterval(5), check: {})
        #expect(packet.command == .ready)
    }

    @Test func nothingByTheDeadlineIsATimeout() {
        let framing = ADBFraming(transport: ScriptedTransport())
        #expect(throws: ADBTransportError.timeout) {
            try framing.receive(until: Date().addingTimeInterval(0.05), check: {})
        }
    }

    @Test func garbageIsRejectedAtOnce() {
        let framing = ADBFraming(transport: ScriptedTransport(Data("not ADB at all, really not".utf8)))
        #expect(throws: ADBError.malformedResponse("the phone sent something that isn't ADB")) {
            try framing.receive(until: soon, check: {})
        }
    }

    @Test func aStopBetweenReadsGetsThrough() {
        let framing = ADBFraming(transport: ScriptedTransport())
        #expect(throws: ADBError.cancelled) {
            try framing.receive(until: soon, check: { throw ADBError.cancelled })
        }
    }

    @Test func sendingSplitsToFitTheCable() throws {
        let transport = ScriptedTransport()
        let framing = ADBFraming(transport: transport)
        let payload = Data((0..<(40 * 1024)).map { UInt8($0 % 251) })
        try framing.send(ADBPacket(command: .write, arg0: 1, arg1: 2, payload: payload))
        #expect(transport.packetsWritten.count == 1)
        #expect(transport.packetsWritten.first?.payload == payload)
    }
}
