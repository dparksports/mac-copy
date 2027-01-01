import CryptoKit
import Foundation
import MTPKit
import Security
import Testing
@testable import ADBKit

/// The key the phone knows this Mac by.
@Suite struct KeyStoreTests {
    private func makeStore() -> (keys: ADBKeyStore, directory: URL) {
        let directory = makeTemporaryDirectory()
        return (ADBKeyStore(fileURL: directory.appendingPathComponent("MacCopy/adbkey")), directory)
    }

    /// The key line's binary half, as the fields Android's layout names them.
    private struct Layout {
        let words: UInt32
        let n0inv: UInt32
        /// Big-endian, the way the rest of the world writes a modulus.
        let modulus: Data
        /// Little-endian, as laid out.
        let rr: Data
        let exponent: UInt32

        init(_ line: String) throws {
            let base64 = try #require(line.split(separator: " ").first).trimmingCharacters(in: .whitespaces)
            let bytes = try #require(Data(base64Encoded: base64))
            try #require(bytes.count == 524)
            let start = bytes.startIndex
            func word(_ at: Int) -> UInt32 {
                UInt32(bytes[start + at]) | UInt32(bytes[start + at + 1]) << 8 | UInt32(bytes[start + at + 2]) << 16 | UInt32(bytes[start + at + 3]) << 24
            }
            words = word(0)
            n0inv = word(4)
            modulus = Data(bytes[(start + 8)..<(start + 264)].reversed())
            rr = Data(bytes[(start + 264)..<(start + 520)])
            exponent = word(520)
        }
    }

    @Test func aFreshKeyIsMadeOnceAndKept() throws {
        let (keys, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        let first = try keys.publicKeyLine()
        // Another copy of MacCopy, same file: the same key, so the phone sees one Mac.
        let again = try ADBKeyStore(fileURL: keys.fileURL).publicKeyLine()

        #expect(first == again)
        #expect(first.hasSuffix(" MacCopy"))
        #expect(try Data(contentsOf: keys.fileURL).count > 1000)
    }

    @Test func theKeyFileIsForThisUserAlone() throws {
        let (keys, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try keys.publicKeyLine()

        let attributes = try FileManager.default.attributesOfItem(atPath: keys.fileURL.path)
        #expect((attributes[.posixPermissions] as? Int) == 0o600)
    }

    @Test func thePublicKeyIsInAndroidsLayout() throws {
        let (keys, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        let layout = try Layout(try keys.publicKeyLine())

        #expect(layout.words == 64)
        #expect(layout.exponent == 65537)
        #expect(layout.modulus.count == 256)
        // A 2048-bit modulus is odd and uses all its bits.
        #expect(layout.modulus.first! & 0x80 != 0)
        #expect(layout.modulus.last! & 1 == 1)

        // The modulus and exponent in the layout are this key's. A public key rebuilt from
        // just those two numbers, in the bare PKCS#1 form, has to accept this key's signature.
        let pkcs1 = Data([0x30, 0x82, 0x01, 0x0A, 0x02, 0x82, 0x01, 0x01, 0x00]) + layout.modulus + Data([0x02, 0x03, 0x01, 0x00, 0x01])
        var error: Unmanaged<CFError>?
        let rebuilt = try #require(SecKeyCreateWithData(pkcs1 as CFData, [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeyClass as String: kSecAttrKeyClassPublic] as CFDictionary, &error))
        let token = Data(repeating: 0x5A, count: 20)
        #expect(isAdbSignature(try keys.sign(token), of: token, by: rebuilt))
    }

    @Test func theMontgomeryParametersAreTheOnesThePhoneWillCheck() throws {
        let (keys, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let layout = try Layout(try keys.publicKeyLine())
        let n = layout.modulus

        // n0inv is -1 / n mod 2^32, so n's low word times n0inv is -1 there.
        let low = UInt32(n[n.startIndex + 255]) | UInt32(n[n.startIndex + 254]) << 8 | UInt32(n[n.startIndex + 253]) << 16 | UInt32(n[n.startIndex + 252]) << 24
        #expect(low &* layout.n0inv == 0xFFFF_FFFF)

        // rr is (2^2048)^2 mod n. Squaring 2^2048 mod n by hand, a bit at a time over
        // big-endian bytes, has to land on it: a different route than the word-wise doubling
        // loop that made it, so a wrong rr can't pass.
        let r = Data(Words.powerOfTwo(2048, modulo: Words(bigEndian: n)).littleEndianBytes(count: 256).reversed())
        #expect(square(r, modulo: n) == Data(layout.rr.reversed()))
    }

    @Test func aSignatureIsTheSha1OneAdbdChecks() throws {
        let (keys, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let token = Data((0..<20).map { UInt8($0 &* 11) })

        let signature = try keys.sign(token)

        #expect(signature.count == 256)
        let privateHalf = try keys.privateKey()
        let publicHalf = try #require(SecKeyCopyPublicKey(privateHalf))
        // What adbd checks is the SHA-1 form, and only that. A SHA-256 signature, which an
        // earlier draft made, is a different block and never verifies on a phone.
        #expect(isAdbSignature(signature, of: token, by: publicHalf))
        var error: Unmanaged<CFError>?
        let sha256 = try #require(SecKeyCreateSignature(privateHalf, .rsaSignatureMessagePKCS1v15SHA256, token as CFData, &error))
        #expect(!isAdbSignature(sha256 as Data, of: token, by: publicHalf))
        #expect(!isAdbSignature(signature, of: Data(repeating: 1, count: 20), by: publicHalf))
    }

    @Test func resetRemovesTheKeyAndNothingElse() throws {
        let (keys, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let neighbour = keys.fileURL.deletingLastPathComponent().appendingPathComponent("notes.txt")
        let before = try Layout(try keys.publicKeyLine()).modulus
        try Data("keep me".utf8).write(to: neighbour)

        keys.reset()

        #expect(!FileManager.default.fileExists(atPath: keys.fileURL.path))
        #expect(FileManager.default.fileExists(atPath: neighbour.path))
        // The next key is a new one, so the phone asks again.
        #expect(try Layout(try keys.publicKeyLine()).modulus != before)
    }

    @Test func aKeyFileThatCanTBeReadIsReplacedRatherThanFailingForever() throws {
        let (keys, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: keys.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("this is not a key".utf8).write(to: keys.fileURL)

        let line = try keys.publicKeyLine()

        #expect(try Layout(line).words == 64)
        // What replaced it reads back the same next time.
        #expect(try ADBKeyStore(fileURL: keys.fileURL).publicKeyLine() == line)
    }

    @Test func theFingerprintIsTheOneThePhonesBoxShows() throws {
        let (keys, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        let fingerprint = try keys.fingerprint()

        // MD5, as 16 uppercase pairs joined with colons — the form the phone's box shows, so
        // a person can hold the log next to the phone's screen and compare.
        #expect(fingerprint.count == 47)
        #expect(fingerprint.allSatisfy { $0.isHexDigit || $0 == ":" })
        #expect(fingerprint == fingerprint.uppercased())
        // Same key, same fingerprint, every time it's asked for.
        #expect(try keys.fingerprint() == fingerprint)
        // The fingerprint is MD5 of the public key as sent: decode the line the phone got,
        // hash those bytes, and it has to come out the same. A different route to the same
        // answer, so a mistake in either path shows up here.
        let line = try keys.publicKeyLine()
        let base64 = try #require(line.split(separator: " ").first)
        let sent = try #require(Data(base64Encoded: String(base64)))
        let expected = Insecure.MD5.hash(data: sent)
            .map { String(format: "%02X", $0) }
            .joined(separator: ":")
        #expect(fingerprint == expected)
    }

    @Test func aKeyBeingMadeIsSaidInTheLogOnce() throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = DiagnosticsLog(echoToStderr: false)
        let keys = ADBKeyStore(fileURL: directory.appendingPathComponent("adbkey"), log: log)

        let fingerprint = try keys.fingerprint()

        // The key was made now, and the log says so with the fingerprint the phone will show.
        let made = log.snapshot().filter { $0.message.contains("Made a new debugging key") }
        #expect(made.count == 1)
        let entry = try #require(made.first)
        #expect(entry.message.contains(fingerprint))
        // Reading it again makes nothing: no second "made" line, or the phone would be meeting
        // a new Mac on every launch.
        _ = try ADBKeyStore(fileURL: keys.fileURL, log: log).fingerprint()
        #expect(log.snapshot().filter { $0.message.contains("Made a new debugging key") }.count == 1)
    }

    @Test func anUnusableKeyFileBeingReplacedIsSaidInTheLog() throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = DiagnosticsLog(echoToStderr: false)
        let keys = ADBKeyStore(fileURL: directory.appendingPathComponent("adbkey"), log: log)
        try FileManager.default.createDirectory(at: keys.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("this is not a key".utf8).write(to: keys.fileURL)

        _ = try keys.publicKeyLine()

        // The one line that would explain a phone that asks every time: the key it was allowed
        // to remember is gone, replaced by one it has never met.
        #expect(log.snapshot().contains { $0.level == "warning" && $0.message.contains("couldn't be read, so a new key was made") })
    }

    @Test func onlyA2048BitModulusCanBeEncoded() {
        #expect(throws: ADBError.keyUnavailable("not a 2048-bit RSA key")) {
            try AndroidPublicKey.encode(modulus: Data(repeating: 1, count: 128), exponent: 65537)
        }
    }

    @Test func theSmallArithmeticIsRight() {
        // -1 / 3 and -1 / 1 mod 2^32.
        #expect(Words.negatedInverse(ofOdd: 3) == 0x5555_5555)
        #expect(Words.negatedInverse(ofOdd: 1) == 0xFFFF_FFFF)
        // 2^10 mod 1000 is 24.
        let thousand = Words(bigEndian: Data([0x00, 0x00, 0x03, 0xE8]))
        #expect(Words.powerOfTwo(10, modulo: thousand) == Words(limbs: [24]))
        // 2^2048 mod 2 is 0. With 2^32 + 1 as the modulus, 2^32 is -1, so 2^32 is one short
        // of the modulus, 2^33 is two short, and 2^64 is 1. Results come back as wide as the modulus.
        #expect(Words.powerOfTwo(2048, modulo: Words(limbs: [2])) == Words(limbs: [0]))
        #expect(Words.powerOfTwo(32, modulo: Words(limbs: [1, 1])) == Words(limbs: [0, 1]))
        #expect(Words.powerOfTwo(33, modulo: Words(limbs: [1, 1])) == Words(limbs: [0xFFFF_FFFF, 0]))
        #expect(Words.powerOfTwo(64, modulo: Words(limbs: [1, 1])) == Words(limbs: [1, 0]))

        // 0x0102030405060708, either way round.
        #expect(Words(limbs: [0x0506_0708, 0x0102_0304]).littleEndianBytes(count: 8) == [8, 7, 6, 5, 4, 3, 2, 1])
        #expect(Words(bigEndian: Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08])) == Words(limbs: [0x0506_0708, 0x0102_0304]))
    }

    /// `value` squared, modulo `modulus`, both big-endian and as wide as the modulus. Walks
    /// `value`'s bits from the top: double, add `value` where the bit is set, and take the
    /// modulus off whenever the running total reaches it. Only byte-wise adds and subtracts.
    private func square(_ value: Data, modulo modulus: Data) -> Data {
        let n = [UInt8](modulus)
        let v = [UInt8](value)
        let width = n.count
        var total = [UInt8](repeating: 0, count: width)
        for byte in v {
            for shift in (0..<8).reversed() {
                var carry: UInt16 = 0
                for index in (0..<width).reversed() {
                    let doubled = UInt16(total[index]) << 1 | carry
                    total[index] = UInt8(doubled & 0xFF)
                    carry = doubled >> 8
                }
                if carry != 0 { BigBytes.subtract(&total, n) }
                if byte >> shift & 1 == 1 {
                    carry = 0
                    for index in (0..<width).reversed() {
                        let summed = UInt16(total[index]) &+ UInt16(v[index]) &+ carry
                        total[index] = UInt8(summed & 0xFF)
                        carry = summed >> 8
                    }
                    if carry != 0 { BigBytes.subtract(&total, n) }
                }
                if BigBytes.atLeast(total, n) { BigBytes.subtract(&total, n) }
            }
        }
        return Data(total)
    }
}

/// Big-endian bytes, with the two things the check above needs.
private enum BigBytes {
    static func atLeast(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        for index in 0..<rhs.count where lhs[index] != rhs[index] {
            return lhs[index] > rhs[index]
        }
        return true
    }

    /// Takes `rhs` off `lhs`, which is at least as large.
    static func subtract(_ lhs: inout [UInt8], _ rhs: [UInt8]) {
        var borrow: Int = 0
        for index in (0..<rhs.count).reversed() {
            let difference = Int(lhs[index]) - Int(rhs[index]) - borrow
            borrow = difference < 0 ? 1 : 0
            lhs[index] = UInt8(truncatingIfNeeded: difference)
        }
    }
}
