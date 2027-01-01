import Foundation

/// The adb command MacCopy carries or has downloaded, and how to tell which copy is newer.
/// Google's platform-tools describe themselves in a `source.properties` file beside the
/// binary, whose `Pkg.Revision` is a dotted version ("37.0.3"). The release date is the
/// binary's own modification time, which Google's zip preserves, and which Google's server
/// also reports as Last-Modified for the zip itself.
public struct CarriedADBInfo: Sendable, Equatable {
    /// Where the adb command sits.
    public let path: String
    /// The dotted revision, as Google writes it: "37.0.3".
    public let revision: String
    /// When Google shipped it, as far as the file says. Nil when nothing says.
    public let released: Date?

    /// The line the settings show: "37.0.3 (19 Nov 2026)".
    public var description: String {
        released.map { "\(revision) (\(CarriedADB.dateText($0)))" } ?? revision
    }
}

public enum CarriedADB {
    /// The folder under Application Support that a downloaded adb is installed into, where
    /// MacCopy's own files live already.
    public static func downloadedFolder(fileManager: FileManager = .default) -> URL {
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("MacCopy/platform-tools")
    }

    /// The folder inside what's running: the app bundle's resources, or, for the
    /// command-line tool, a platform-tools folder beside the binary. The candidate is
    /// filtered later if nothing is there.
    public static func carriedFolder(bundle: Bundle = .main) -> URL? {
        if bundle.bundleURL.pathExtension == "app", let resources = bundle.resourceURL {
            return resources.appendingPathComponent("platform-tools")
        }
        guard let executable = bundle.executableURL else { return nil }
        return executable.deletingLastPathComponent().appendingPathComponent("platform-tools")
    }

    /// The copy to show and compare against: a downloaded one, else the carried one.
    public static func preferredInfo(fileManager: FileManager = .default, bundle: Bundle = .main) -> CarriedADBInfo? {
        let downloaded = downloadedFolder(fileManager: fileManager).appendingPathComponent("adb").path
        if let info = info(atADB: downloaded, fileManager: fileManager) { return info }
        guard let carried = carriedFolder(bundle: bundle) else { return nil }
        return info(atADB: carried.appendingPathComponent("adb").path, fileManager: fileManager)
    }

    /// The adb command's identity, from the `source.properties` beside it. Nil when there's
    /// no file there, or it doesn't say what it is.
    public static func info(atADB adbPath: String, fileManager: FileManager = .default) -> CarriedADBInfo? {
        guard fileManager.fileExists(atPath: adbPath) else { return nil }
        let folder = (adbPath as NSString).deletingLastPathComponent
        let properties = URL(fileURLWithPath: folder).appendingPathComponent("source.properties")
        guard let text = try? String(contentsOf: properties, encoding: .utf8),
              let revision = parse(text) else { return nil }
        let attributes = try? fileManager.attributesOfItem(atPath: adbPath)
        let released = attributes?[.modificationDate] as? Date
        return CarriedADBInfo(path: adbPath, revision: revision, released: released)
    }

    /// The `Pkg.Revision` value in a properties file's text; nil when it isn't said.
    public static func parse(_ properties: String) -> String? {
        for line in properties.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0] == "Pkg.Revision", !parts[1].isEmpty { return parts[1] }
        }
        return nil
    }

    /// -1, 0 or 1: whether `lhs` names an older, the same, or a newer adb than `rhs`.
    /// Dotted numbers, compared part by part; a missing part counts as zero, so "37" and
    /// "37.0.0" are the same.
    public static func compareRevision(_ lhs: String, _ rhs: String) -> Int {
        let left = numbers(lhs)
        let right = numbers(rhs)
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a != b { return a < b ? -1 : 1 }
        }
        return 0
    }

    private static func numbers(_ revision: String) -> [Int] {
        revision.split(separator: ".").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// A date as a person reads it: "19 Nov 2026".
    public static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d MMM yyyy"
        return formatter.string(from: date)
    }
}
