import Foundation

/// Android's own binary layout for an RSA public key, which is what adbd and the phone's
/// "Allow USB debugging?" box decode. It isn't the usual X.509 form: 524 bytes for a 2048-bit
/// key, every field little-endian.
///
/// ```
/// uint32  64             the modulus length in 32-bit words; only 2048-bit keys are accepted
/// uint32  n0inv          -1 / n mod 2^32
/// uint8   modulus[256]   n, least-significant byte first
/// uint8   rr[256]        (2^2048)^2 mod n
/// uint32  65537          the exponent
/// ```
///
/// Mirrors `android_pubkey_encode` in Android's `system/core/libcrypto_utils`.
enum AndroidPublicKey {
    static let modulusSize = 256
    static let encodedSize = 3 * 4 + 2 * modulusSize

    /// The layout for the key with the big-endian `modulus` and the `exponent`. Only a
    /// 2048-bit modulus is accepted, because that's all the phone decodes.
    static func encode(modulus: Data, exponent: UInt32) throws -> Data {
        guard modulus.count == modulusSize, modulus.first! & 0x80 != 0, modulus.last! & 1 == 1 else {
            throw ADBError.keyUnavailable("not a 2048-bit RSA key")
        }
        let n = Words(bigEndian: modulus)
        var out = Data(capacity: encodedSize)
        out.appendLE(UInt32(modulusSize / 4))
        out.appendLE(Words.negatedInverse(ofOdd: n.limbs[0]))
        out.append(contentsOf: modulus.reversed())
        // (2^2048)^2 mod n is 2^4096 mod n.
        out.append(contentsOf: Words.powerOfTwo(2 * modulusSize * 8, modulo: n).littleEndianBytes(count: modulusSize))
        out.appendLE(exponent)
        return out
    }
}

/// An unsigned integer as little-endian 32-bit words: just enough arithmetic for the two
/// values Android's key layout needs, and no more.
struct Words: Equatable {
    /// Least significant word first.
    var limbs: [UInt32]

    init(limbs: [UInt32]) {
        self.limbs = limbs
    }

    /// The number `bytes` spells, most significant byte first.
    init(bigEndian bytes: Data) {
        precondition(bytes.count % 4 == 0)
        var limbs = [UInt32](repeating: 0, count: (bytes.count + 3) / 4)
        for (index, byte) in bytes.enumerated() {
            limbs[limbs.count - 1 - index / 4] |= UInt32(byte) << UInt32(8 * (3 - index % 4))
        }
        self.limbs = limbs
    }

    /// -1 / x mod 2^32 for an odd `x`, which is the first Montgomery parameter. Newton's
    /// method: each step doubles how many bits of the answer are right, so six is plenty.
    static func negatedInverse(ofOdd x: UInt32) -> UInt32 {
        var inverse: UInt32 = 1
        for _ in 0..<6 {
            inverse = inverse &* (2 &- x &* inverse)
        }
        return 0 &- inverse
    }

    /// 2^`bits` modulo `modulus`. Doubling a number below the modulus leaves it below twice
    /// the modulus, so one extra word is all the room needed.
    static func powerOfTwo(_ bits: Int, modulo modulus: Words) -> Words {
        let count = modulus.limbs.count
        var value = [UInt32](repeating: 0, count: count + 1)
        value[0] = 1
        for _ in 0..<bits {
            var carry: UInt32 = 0
            for index in 0...count {
                let top = value[index] >> 31
                value[index] = value[index] << 1 | carry
                carry = top
            }
            if value[count] != 0 || atLeast(value, modulus.limbs) {
                subtract(&value, modulus.limbs)
            }
        }
        return Words(limbs: Array(value[0..<count]))
    }

    /// Whether the first `count` words of `lhs` are at least `rhs`.
    private static func atLeast(_ lhs: [UInt32], _ rhs: [UInt32]) -> Bool {
        var index = rhs.count - 1
        while index >= 0 {
            if lhs[index] != rhs[index] { return lhs[index] > rhs[index] }
            index -= 1
        }
        return true
    }

    /// Takes `rhs` off the first `rhs.count` words of `lhs`, which is at least as large.
    private static func subtract(_ lhs: inout [UInt32], _ rhs: [UInt32]) {
        var borrow: UInt64 = 0
        for index in 0..<rhs.count {
            let difference = UInt64(lhs[index]) &- UInt64(rhs[index]) &- borrow
            lhs[index] = UInt32(truncatingIfNeeded: difference)
            borrow = difference >> 32 & 1
        }
        // Anything borrowed beyond the words of rhs comes off the extra word on top.
        if borrow != 0 { lhs[rhs.count] -= 1 }
    }

    /// The number as `count` bytes, least significant first.
    func littleEndianBytes(count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        for (index, limb) in limbs.enumerated() where index * 4 < count {
            bytes[index * 4] = UInt8(truncatingIfNeeded: limb)
            bytes[index * 4 + 1] = UInt8(truncatingIfNeeded: limb >> 8)
            bytes[index * 4 + 2] = UInt8(truncatingIfNeeded: limb >> 16)
            bytes[index * 4 + 3] = UInt8(truncatingIfNeeded: limb >> 24)
        }
        return bytes
    }
}
