import Foundation
import TransferKit

/// What captured pictures are called on disk, and how they're written without anything being
/// written over. The command line and the app both come through here.
public enum CaptureFiles {
    /// "Screenshot 2027-01-01 at 14.02.11.png": what a picture is, and when, the way macOS
    /// names its own screenshots.
    public static func defaultName(kind: String, at date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "\(kind) \(formatter.string(from: date)).png"
    }

    /// The file names for `count` parts saved under one chosen name: the name itself for one
    /// picture, and "chat (1 of 3).png" and so on for several.
    public static func partNames(count: Int, as chosen: URL) -> [String] {
        let stem = chosen.deletingPathExtension().lastPathComponent
        guard count > 1 else { return ["\(stem).png"] }
        return (1...count).map { "\(stem) (\($0) of \(count)).png" }
    }

    /// Writes the pictures, oldest part first, next to `chosen` under the names `partNames`
    /// gives, as PNGs. Nothing is written over: a part that's already there is saved under the
    /// next free number, as Finder would name it. Returns where each went.
    public static func write(_ images: [CapturedImage], as chosen: URL, isTaken: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) throws -> [URL] {
        let folder = chosen.deletingLastPathComponent()
        let names = partNames(count: images.count, as: chosen)
        var written: [URL] = []
        for (image, name) in zip(images, names) {
            var url = folder.appendingPathComponent(name)
            // The first part goes where it was put, even over something: the save panel asked.
            if !written.isEmpty, isTaken(url) {
                url = url.numberedDuplicate(isTaken: isTaken)
            }
            try image.png.write(to: url, options: .atomic)
            written.append(url)
        }
        return written
    }
}
