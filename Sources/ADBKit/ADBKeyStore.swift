import CryptoKit
import Foundation
import MTPKit
import Security

/// This Mac's RSA key for the phone, kept the way adb keeps its own: as a file only this user
/// can read, at ~/Library/Application Support/MacCopy/adbkey.
///
/// A phone remembers a computer by its public key, so the pair is made once and kept: a fresh
/// key every time would bring up "Allow USB debugging?" on every launch. A file rather than
/// the Keychain, because MacCopy is signed ad hoc (its identity changes with every build),
/// so the Keychain would ask for permission after each update, and again for the command-line
/// tool, which shares the key.
public struct ADBKeyStore: Sendable {
    public let fileURL: URL
    /// Told when a key is made or a useless one replaced, so the diagnostics log shows what
    /// the phone was offered. Optional because the key store is shared with tests, which stay
    /// quiet.
    private let log: DiagnosticsLog?

    public init(fileURL: URL, log: DiagnosticsLog? = nil) {
        self.fileURL = fileURL
        self.log = log
    }

    /// The key at ~/Library/Application Support/MacCopy/adbkey, made the first time it's needed.
    public static var standard: ADBKeyStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return ADBKeyStore(fileURL: support.appendingPathComponent("MacCopy/adbkey"))
    }

    /// Where adb writes "user@host" at the end of the line. Current phones don't show it.
    public static let name = "MacCopy"

    /// The public key as adb writes it: base64 of Android's binary layout, a space, and a name.
    public func publicKeyLine() throws -> String {
        try androidPublicKey().base64EncodedString() + " " + Self.name
    }

    /// The fingerprint the phone's "Allow USB debugging?" box shows for this key: MD5 of
    /// Android's binary layout of the public key, as uppercase hex pairs joined with colons.
    /// The log and the phone's screen can be compared side by side: the same fingerprint on
    /// two attempts means the phone was offered the same key both times, so a phone that still
    /// asks has forgotten what it was allowed to remember.
    public func fingerprint() throws -> String {
        Self.fingerprint(of: try androidPublicKey())
    }

    /// Same fingerprint, for a public key already in Android's layout.
    static func fingerprint(of androidPublicKey: Data) -> String {
        Insecure.MD5.hash(data: androidPublicKey)
            .map { String(format: "%02X", $0) }
            .joined(separator: ":")
    }

    /// Signs `token` the way adbd checks it: RSA PKCS#1 v1.5 over the SHA-1 of the token. The
    /// hash is SHA-1 because that's what both sides of adb use, and a phone won't take another.
    public func sign(_ token: Data) throws -> Data {
        let key = try privateKey()
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA1, token as CFData, &error) else {
            throw ADBError.keyUnavailable(Self.describe(error))
        }
        return signature as Data
    }

    /// Forgets the key: the one file goes, and nothing else. The next connection makes a new
    /// one, and the phone asks again.
    public func reset() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    // MARK: Internals

    /// The private half of this Mac's key, from the file or freshly made.
    func privateKey() throws -> SecKey {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            let der = try Data(contentsOf: fileURL)
            if let key = Self.importPrivateKey(der) { return key }
            // Present but useless: nothing can ever use it, so it's replaced. The phone asks
            // again, which beats failing every time. Said out loud, because a key that keeps
            // being replaced looks from the phone's side like a Mac it has never met.
            try? FileManager.default.removeItem(at: fileURL)
            log?.warning("adb", "The debugging key file couldn't be read, so a new key was made; the phone will ask to be allowed again")
        }
        return try makePrivateKey()
    }

    private func androidPublicKey() throws -> Data {
        let key = try privateKey()
        guard let publicHalf = SecKeyCopyPublicKey(key) else {
            throw ADBError.keyUnavailable("the key has no public half")
        }
        guard let der = SecKeyCopyExternalRepresentation(publicHalf, nil) as Data?,
              let numbers = RSAPublicKeyNumbers(der) else {
            throw ADBError.keyUnavailable("the key's public half couldn't be read")
        }
        return try AndroidPublicKey.encode(modulus: numbers.modulus, exponent: numbers.exponent)
    }

    private static func importPrivateKey(_ der: Data) -> SecKey? {
        // The class has to be said: without it the import is refused as "unsupported key class".
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
        ]
        var error: Unmanaged<CFError>?
        return SecKeyCreateWithData(der as CFData, attributes as CFDictionary, &error)
    }

    /// Makes a 2048-bit key (the one size the phone decodes) and writes it where it's kept.
    private func makePrivateKey() throws -> SecKey {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
            kSecAttrIsPermanent as String: false,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error),
              let der = SecKeyCopyExternalRepresentation(key, nil) as Data? else {
            throw ADBError.keyUnavailable(Self.describe(error))
        }
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Written under a private name first, then moved into place whole, so two copies of
        // MacCopy starting at once never read a half-written key.
        let temporary = directory.appendingPathComponent("adbkey-" + UUID().uuidString)
        guard FileManager.default.createFile(atPath: temporary.path, contents: der, attributes: [.posixPermissions: 0o600]) else {
            throw ADBError.keyUnavailable("couldn't write \(fileURL.lastPathComponent)")
        }
        do {
            _ = try FileManager.default.moveItem(at: temporary, to: fileURL)
            if let fingerprint = try? fingerprint() {
                log?.info("adb", "Made a new debugging key for this Mac; the phone will ask to be allowed once (fingerprint \(fingerprint))")
            }
            return key
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            // Another copy got there first. Its key stands, so the phone sees one key from this Mac.
            if let existing = Self.importPrivateKey(try Data(contentsOf: fileURL)) { return existing }
            throw ADBError.keyUnavailable("couldn't write \(fileURL.lastPathComponent)")
        }
    }

    private static func describe(_ error: Unmanaged<CFError>?) -> String {
        let code = (error?.takeRetainedValue() as NSError?)?.code ?? Int(errSecAuthFailed)
        return "status \(code)"
    }
}

/// The modulus and exponent out of an RSA public key in DER, in either form macOS hands out:
/// X.509 SubjectPublicKeyInfo (a certificate's public key) or the bare PKCS#1 form.
struct RSAPublicKeyNumbers {
    let modulus: Data
    let exponent: UInt32

    init?(_ der: Data) {
        var parser = DERParser(der)
        guard var sequence = parser.element(tag: 0x30) else { return nil }
        if sequence.element(tag: 0x30) != nil {
            // X.509: SEQUENCE { SEQUENCE { OID, NULL }, BIT STRING { unused bits, SEQUENCE { n, e } } }
            guard var bitString = sequence.element(tag: 0x03), bitString.byte() == 0,
                  var numbers = bitString.element(tag: 0x30) else { return nil }
            self.init(numbers: &numbers)
        } else {
            // PKCS#1: SEQUENCE { INTEGER n, INTEGER e }
            self.init(numbers: &sequence)
        }
    }

    private init?(numbers: inout DERParser) {
        guard let modulus = numbers.integer(), let exponent = numbers.integer(), exponent.count <= 4 else { return nil }
        self.modulus = modulus
        self.exponent = exponent.reduce(0) { $0 << 8 | UInt32($1) }
    }
}

/// Reads tagged elements off the front of a DER blob, one at a time.
struct DERParser {
    private let bytes: Data
    private var cursor: Int

    init(_ bytes: Data) {
        self.bytes = Data(bytes)
        self.cursor = 0
    }

    /// The next single byte.
    mutating func byte() -> UInt8? {
        guard cursor < bytes.count else { return nil }
        defer { cursor += 1 }
        return bytes[bytes.startIndex + cursor]
    }

    /// The contents of the next element, if it has `tag`.
    mutating func element(tag: UInt8) -> DERParser? {
        guard cursor + 2 <= bytes.count, bytes[bytes.startIndex + cursor] == tag else { return nil }
        let first = Int(bytes[bytes.startIndex + cursor + 1])
        var length = first
        var header = 2
        if first & 0x80 != 0 {
            let count = first & 0x7F
            guard count > 0, count <= 4, cursor + 2 + count <= bytes.count else { return nil }
            length = 0
            for index in 0..<count {
                length = length << 8 | Int(bytes[bytes.startIndex + cursor + 2 + index])
            }
            header = 2 + count
        }
        guard cursor + header + length <= bytes.count else { return nil }
        let start = bytes.startIndex + cursor + header
        cursor += header + length
        return DERParser(bytes[start..<(start + length)])
    }

    /// The next INTEGER as big-endian bytes, without the padding byte DER adds to keep it positive.
    mutating func integer() -> Data? {
        guard let content = element(tag: 0x02) else { return nil }
        var value = content.bytes
        while value.count > 1, value.first == 0 { value = value.dropFirst() }
        return value
    }
}
