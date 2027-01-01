import Darwin
import Foundation
import MTPKit

/// What Google currently offers for the Mac, as the update check found it.
public struct ADBLatest: Sendable, Equatable {
    /// The dotted revision the manifest names: "37.0.3".
    public let revision: String
    /// The zip to download for it.
    public let zipURL: URL
    /// When Google shipped it, from the zip's Last-Modified. Nil if the server didn't say.
    public let released: Date?
}

/// Where an adb update stands, for the settings to show.
public enum ADBUpdateState: Sendable, Equatable {
    case idle
    case downloading
    case failed(String)
}

/// Checks Google for a newer adb command than the one MacCopy carries, and installs a
/// newer one into Application Support, where discovery prefers it. The network is one
/// injectable closure — tests hand back fixture bytes from file URLs — and everything
/// else is local file work done the way the rest of MacCopy does it: temp names, then a
/// move into place, and a proof the new command runs before the old one is replaced.
public struct ADBUpdater: Sendable {
    /// Google's SDK repository manifest, the same file Android Studio's manager reads.
    public static let manifestURL = URL(string: "https://dl.google.com/android/repository/repository2-3.xml")!

    public let log: DiagnosticsLog
    /// The one door to the network. Returns the body (nil for a HEAD) and the response.
    public let fetch: @Sendable (URLRequest) async throws -> (Data?, HTTPURLResponse)
    /// Where downloaded and carried copies sit; injected by tests, real by default.
    public let downloadedRoot: String?
    public let carriedRoot: String?

    public init(
        log: DiagnosticsLog = .shared,
        fetch: @escaping @Sendable (URLRequest) async throws -> (Data?, HTTPURLResponse) = Self.urlSession,
        downloadedRoot: String? = nil,
        carriedRoot: String? = nil
    ) {
        self.log = log
        self.fetch = fetch
        self.downloadedRoot = downloadedRoot
        self.carriedRoot = carriedRoot
    }

    /// The real network: URLSession, with the status checked at the call sites.
    public static let urlSession: @Sendable (URLRequest) async throws -> (Data?, HTTPURLResponse) = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ADBUpdateError.notHTTP }
        return (data, http)
    }

    /// The copy to compare a check against: the downloaded one, else the carried one.
    /// Local; the network is never touched. Both roots are the platform-tools folders.
    public func carriedOrDownloadedInfo(fileManager: FileManager = .default) -> CarriedADBInfo? {
        let downloaded = downloadedRoot ?? CarriedADB.downloadedFolder(fileManager: fileManager).path
        if let info = CarriedADB.info(atADB: downloaded + "/adb", fileManager: fileManager) { return info }
        guard let carried = carriedRoot ?? CarriedADB.carriedFolder()?.path else { return nil }
        return CarriedADB.info(atADB: carried + "/adb", fileManager: fileManager)
    }

    /// What Google currently offers for the Mac: the manifest gives the revision and the
    /// zip's name, and the zip's Last-Modified gives the release date. The date failing to
    /// come back costs only the date.
    public func latest() async throws -> ADBLatest {
        let (data, _) = try await Self.fetch2xx(Self.manifestURL, method: "GET", using: fetch)
        guard let xml = data.flatMap({ String(data: $0, encoding: .utf8) }),
              let found = Self.platformTools(in: xml, from: Self.manifestURL) else {
            throw ADBUpdateError.manifestUnreadable
        }
        let released = try? await Self.lastModified(of: found.zip, using: fetch)
        return ADBLatest(revision: found.revision, zipURL: found.zip, released: released)
    }

    /// Downloads `latest`, unpacks it, proves the adb command in it runs, and only then
    /// replaces the copy in Application Support with it. Anything going wrong leaves the
    /// old copy standing.
    public func install(_ latest: ADBLatest, fileManager: FileManager = .default) async throws -> CarriedADBInfo {
        let (data, _) = try await Self.fetch2xx(latest.zipURL, method: "GET", using: fetch)
        guard let data, !data.isEmpty else { throw ADBUpdateError.emptyDownload }

        let target = URL(fileURLWithPath: downloadedRoot ?? CarriedADB.downloadedFolder(fileManager: fileManager).path)
        let work = target.deletingLastPathComponent().appendingPathComponent("platform-tools-installing-" + UUID().uuidString)
        try? fileManager.removeItem(at: work)
        defer { try? fileManager.removeItem(at: work) }
        try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
        let zip = work.appendingPathComponent("platform-tools.zip")
        try data.write(to: zip, options: .atomic)
        try Self.unzip(zip, into: work)

        let extracted = work.appendingPathComponent("platform-tools")
        let adb = extracted.appendingPathComponent("adb")
        guard fileManager.fileExists(atPath: adb.path) else { throw ADBUpdateError.notPlatformTools }
        // The proof before the replacement: if this command can't say its own version,
        // nothing is moved and the old copy stands.
        let probe = try await ProcessADBRunner().run(adb.path, ["version"], timeout: 15)
        guard probe.succeeded else {
            throw ADBUpdateError.wouldntRun(probe.stderr)
        }
        // Nothing MacCopy writes carries a quarantine — the download never came through a
        // browser — but a marker left by anything else in the way is lifted all the same.
        removexattr(adb.path, "com.apple.quarantine", 0)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: adb.path)

        // Replace the whole folder in one move, so a capture running meanwhile sees either
        // the old copy or the new one, never a mixture.
        if fileManager.fileExists(atPath: target.path) {
            try fileManager.removeItem(at: target)
        }
        try fileManager.moveItem(at: extracted, to: target)

        guard let info = CarriedADB.info(atADB: target.appendingPathComponent("adb").path, fileManager: fileManager) else {
            throw ADBUpdateError.notPlatformTools
        }
        log.info("adb", "Installed the adb command \(info.revision) at \(target.path)")
        return info
    }

    // MARK: Internals

    /// A 2xx answer or an error that says what came back instead.
    static func fetch2xx(
        _ url: URL,
        method: String,
        using fetch: @Sendable (URLRequest) async throws -> (Data?, HTTPURLResponse)
    ) async throws -> (Data?, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        let (data, http) = try await fetch(request)
        guard (200..<300).contains(http.statusCode) else { throw ADBUpdateError.requestRefused(http.statusCode) }
        return (data, http)
    }

    /// The zip's Last-Modified, as Google's server says it. Nil when it doesn't say.
    static func lastModified(
        of url: URL,
        using fetch: @Sendable (URLRequest) async throws -> (Data?, HTTPURLResponse)
    ) async throws -> Date? {
        let (_, http) = try await Self.fetch2xx(url, method: "HEAD", using: fetch)
        guard let text = http.value(forHTTPHeaderField: "Last-Modified") else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: text)
    }

    /// The platform-tools package in Google's SDK manifest: its dotted revision and the
    /// Mac zip's address, sitting beside the manifest that named them. The manifest names
    /// every host system; the one that ends in `-darwin.zip` is the Mac's. The manifest's
    /// own URL decides where the zip is, so a test serving a fixture manifest gets its
    /// fixture zip looked for beside it.
    static func platformTools(in xml: String, from manifest: URL) -> (revision: String, zip: URL)? {
        guard let marker = xml.range(of: "path=\"platform-tools\""),
              let end = xml.range(of: "</sdk:remotePackage>", range: marker.upperBound..<xml.endIndex) else {
            return nil
        }
        let block = String(xml[marker.upperBound..<end.lowerBound])
        let blockRange = NSRange(block.startIndex..<block.endIndex, in: block)
        func number(_ tag: String) -> Int? {
            let pattern = "<sdk:\(tag)>(\\d+)</sdk:\(tag)>"
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: block, range: blockRange),
                  let group = Range(match.range(at: 1), in: block) else { return nil }
            return Int(block[group])
        }
        guard let major = number("major") else { return nil }
        let minor = number("minor") ?? 0
        let micro = number("micro") ?? 0
        let pattern = "<sdk:url>([^<]*-darwin\\.zip)</sdk:url>"
        guard let urlRegex = try? NSRegularExpression(pattern: pattern),
              let match = urlRegex.firstMatch(in: block, range: blockRange),
              let group = Range(match.range(at: 1), in: block) else {
            return nil
        }
        let fileName = String(block[group])
        return ("\(major).\(minor).\(micro)", manifest.deletingLastPathComponent().appendingPathComponent(fileName))
    }

    /// Unpacks a zip with the system's own `ditto`, the way the build script and the
    /// release packaging both do.
    static func unzip(_ zip: URL, into folder: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", zip.path, folder.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            throw ADBUpdateError.unpacking(error.localizedDescription)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let complaint = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw ADBUpdateError.unpacking(complaint.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}

/// Why an adb update couldn't happen, phrased for the person at the Mac.
public enum ADBUpdateError: Error, LocalizedError, Equatable {
    /// The answer wasn't HTTP at all.
    case notHTTP
    /// The server said no.
    case requestRefused(Int)
    /// Google's manifest couldn't be made sense of.
    case manifestUnreadable
    /// The download came back with nothing in it.
    case emptyDownload
    /// The zip didn't contain an adb command where platform-tools keeps it.
    case notPlatformTools
    /// The adb command in the zip wouldn't run.
    case wouldntRun(String)
    /// The zip couldn't be unpacked.
    case unpacking(String)

    public var errorDescription: String? {
        switch self {
        case .notHTTP:
            return "The answer from Google's server wasn't one MacCopy could read."
        case .requestRefused(let status):
            return "Google's server refused the request (status \(status))."
        case .manifestUnreadable:
            return "Google's list of releases couldn't be read."
        case .emptyDownload:
            return "The download came back with nothing in it."
        case .notPlatformTools:
            return "What was downloaded wasn't a platform-tools zip MacCopy could use."
        case .wouldntRun(let detail):
            return "The adb command in the download wouldn't run.\(detail.isEmpty ? "" : " (\(detail))")"
        case .unpacking(let detail):
            return "The download couldn't be unpacked.\(detail.isEmpty ? "" : " (\(detail))")"
        }
    }
}
