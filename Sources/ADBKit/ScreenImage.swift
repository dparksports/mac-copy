import Foundation

/// One frame of the phone's screen, as the PNG `screencap` wrote.
public struct ScreenImage: Sendable, Equatable {
    public static let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    public let png: Data
    /// The pixel size, read from the file's header; the image itself isn't decoded.
    public let width: Int
    public let height: Int

    /// Wraps what the phone sent, or says why it isn't a screen image. Anything that isn't a
    /// PNG is quoted, since it's usually the phone's own reason on one line.
    public init(png: Data) throws {
        let bytes = Array(png.prefix(33))
        guard bytes.count >= 33, Array(bytes.prefix(8)) == Self.pngMagic else {
            throw ADBError.undecodableCapture(png.firstLineOfText)
        }
        func bigEndian(_ at: Int) -> Int {
            (Int(bytes[at]) << 24) | (Int(bytes[at + 1]) << 16) | (Int(bytes[at + 2]) << 8) | Int(bytes[at + 3])
        }
        // A PNG starts with its 8-byte signature, then a 13-byte IHDR chunk: length, "IHDR",
        // width, height.
        let width = bigEndian(16)
        let height = bigEndian(20)
        guard bytes[12] == 0x49, bytes[13] == 0x48, bytes[14] == 0x44, bytes[15] == 0x52,
              (1...16_384).contains(width), (1...16_384).contains(height) else {
            throw ADBError.undecodableCapture("a PNG with no readable size")
        }
        self.png = png
        self.width = width
        self.height = height
    }
}

extension Data {
    /// The first line of what the phone said, kept to printable text and 120 characters.
    var firstLineOfText: String {
        var text = String(decoding: prefix(400), as: UTF8.self)
        if let end = text.firstIndex(where: { $0 == "\n" || $0 == "\r" || $0 == "\0" }) {
            text = String(text[..<end])
        }
        let printable = text.filter { $0.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) } }
        return printable.count > 120 ? String(printable.prefix(120)) + "…" : printable
    }
}
