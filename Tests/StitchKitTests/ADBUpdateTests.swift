import Foundation
import MTPKit
import Testing

@testable import StitchKit

/// Checking Google for a newer adb and installing it — against a scripted network and a
/// fixture zip, so no test reaches the internet.
@Suite struct ADBUpdateTests {
    private let log = DiagnosticsLog(echoToStderr: false)

    /// A manifest in Google's own shape, naming 38.1.0 for the Mac and other systems too.
    private static let manifest = """
    <?xml version="1.0" encoding="UTF-8"?>
    <sdk:sdk-repository
        xmlns:sdk="http://schemas.android.com/repository/android/generic/09">
      <sdk:remotePackage path="tools">
        <sdk:revision><sdk:major>26</sdk:major></sdk:revision>
        <sdk:archives><sdk:archive><sdk:url>tools_r26-macosx.zip</sdk:url></sdk:archive></sdk:archives>
      </sdk:remotePackage>
      <sdk:remotePackage path="platform-tools">
        <sdk:revision><sdk:major>38</sdk:major><sdk:minor>1</sdk:minor><sdk:micro>0</sdk:micro></sdk:revision>
        <sdk:archives>
          <sdk:archive><sdk:host-os>linux</sdk:host-os><sdk:url>platform-tools_r38.1.0-linux.zip</sdk:url></sdk:archive>
          <sdk:archive><sdk:host-os>macosx</sdk:host-os><sdk:url>platform-tools_r38.1.0-darwin.zip</sdk:url></sdk:archive>
        </sdk:archives>
      </sdk:remotePackage>
    </sdk:sdk-repository>
    """

    /// Builds a fixture platform-tools zip whose `adb` is a runnable script saying it is
    /// `revision`, and returns the zip's bytes.
    private func fixtureZip(revision: String) throws -> Data {
        let staging = makeTemporaryDirectory()
        let folder = staging.appendingPathComponent("platform-tools", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let adb = folder.appendingPathComponent("adb")
        try Data("#!/bin/sh\necho \"Android Debug Bridge version \(revision)\"\n".utf8).write(to: adb)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: adb.path)
        try Data("Pkg.Revision=\(revision)\n".utf8).write(to: folder.appendingPathComponent("source.properties"))
        try Data("Apache License 2.0\n".utf8).write(to: folder.appendingPathComponent("NOTICE.txt"))
        let zip = staging.appendingPathComponent("fixture.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        // The staging folder is archived, not the platform-tools folder itself: ditto packs
        // a folder's contents, and the zip has to carry the platform-tools folder as an
        // entry of its own, the way Google's does.
        process.arguments = ["-c", "-k", staging.path, zip.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            Issue.record("the fixture zip failed to build")
            return Data()
        }
        return try Data(contentsOf: zip)
    }

    /// A fetch that answers GETs from a table and HEADs with the given date — the whole
    /// network, scripted. `downloadedRoot` keeps every install inside the test's own
    /// folder; nothing a test does may touch the real Application Support.
    private func scriptedFetcher(
        responses: [String: Data],
        lastModified: String? = nil,
        downloadedRoot: String? = nil
    ) -> ADBUpdater {
        ADBUpdater(log: log, fetch: { request in
            if request.httpMethod == "HEAD" {
                var headers: [String: String] = [:]
                if let lastModified { headers["Last-Modified"] = lastModified }
                return (nil, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: headers)!)
            }
            let url = request.url?.absoluteString ?? ""
            guard let data = responses[url] else {
                return (Data(), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
            }
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, downloadedRoot: downloadedRoot)
    }

    @Test func theManifestNamesTheRevisionAndTheMacZip() {
        let found = ADBUpdater.platformTools(in: Self.manifest, from: ADBUpdater.manifestURL)
        #expect(found?.revision == "38.1.0")
        #expect(found?.zip.absoluteString.contains("platform-tools_r38.1.0-darwin.zip") == true)
        #expect(found?.zip.absoluteString.contains("linux") == false)
        // A manifest with no platform-tools package says nothing.
        #expect(ADBUpdater.platformTools(in: "<xml></xml>", from: ADBUpdater.manifestURL) == nil)
    }

    @Test func aCheckSaysWhatGoogleOffersAndWhen() async throws {
        let updater = scriptedFetcher(
            responses: [ADBUpdater.manifestURL.absoluteString: Data(Self.manifest.utf8)],
            lastModified: "Thu, 19 Nov 2026 19:01:07 GMT"
        )

        let latest = try await updater.latest()

        #expect(latest.revision == "38.1.0")
        #expect(latest.zipURL.absoluteString.hasSuffix("platform-tools_r38.1.0-darwin.zip"))
        #expect(latest.released == Date(fromRFC1123: "Thu, 19 Nov 2026 19:01:07 GMT"))
    }

    @Test func anUnreadableManifestIsSaidSo() async {
        // A 200 that says nothing a manifest would say.
        let updater = scriptedFetcher(responses: [ADBUpdater.manifestURL.absoluteString: Data("not a manifest".utf8)])
        await #expect(throws: ADBUpdateError.manifestUnreadable) {
            try await updater.latest()
        }
    }

    @Test func aRefusedRequestIsSaidSo() async {
        let updater = ADBUpdater(log: log, fetch: { _ in
            (nil, HTTPURLResponse(url: ADBUpdater.manifestURL, statusCode: 503, httpVersion: nil, headerFields: nil)!)
        })
        await #expect(throws: ADBUpdateError.requestRefused(503)) {
            try await updater.latest()
        }
    }

    @Test func anInstallReplacesTheOldCopyWholeAndProvesItRuns() async throws {
        let home = makeTemporaryDirectory()
        let target = home.appendingPathComponent("MacCopy/platform-tools")
        let zipURL = URL(string: "https://fixture.local/platform-tools_r38.1.0-darwin.zip")!
        let updater = scriptedFetcher(
            responses: [zipURL.absoluteString: try fixtureZip(revision: "38.1.0")],
            downloadedRoot: target.path
        )

        let installed = try await updater.install(
            ADBLatest(revision: "38.1.0", zipURL: zipURL, released: nil),
            fileManager: .default
        )

        #expect(installed.revision == "38.1.0")
        #expect(FileManager.default.fileExists(atPath: target.appendingPathComponent("adb").path))
        #expect(FileManager.default.fileExists(atPath: target.appendingPathComponent("source.properties").path))
        #expect(FileManager.default.fileExists(atPath: target.appendingPathComponent("NOTICE.txt").path))
        let attributes = try FileManager.default.attributesOfItem(atPath: target.appendingPathComponent("adb").path)
        #expect((attributes[.posixPermissions] as? Int) == 0o755)
        // The staging folder is gone; only the installed folder remains.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent("MacCopy").path)
            .filter { $0.hasPrefix("platform-tools-installing") }
        #expect(leftovers.isEmpty)
    }

    @Test func garbageLeavesTheOldCopyStanding() async throws {
        let home = makeTemporaryDirectory()
        // An old copy is there first.
        let old = home.appendingPathComponent("MacCopy/platform-tools")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("old adb".utf8).write(to: old.appendingPathComponent("adb"))

        let zipURL = URL(string: "https://fixture.local/platform-tools_r38.1.0-darwin.zip")!
        let updater = scriptedFetcher(
            responses: [zipURL.absoluteString: Data("this is not a zip".utf8)],
            downloadedRoot: old.path
        )

        await #expect(throws: ADBUpdateError.self) {
            try await updater.install(ADBLatest(revision: "38.1.0", zipURL: zipURL, released: nil), fileManager: .default)
        }
        #expect(try String(contentsOf: old.appendingPathComponent("adb"), encoding: .utf8) == "old adb")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent("MacCopy").path)
            .filter { $0.hasPrefix("platform-tools-installing") }
        #expect(leftovers.isEmpty)
    }

    @Test func aZipWithoutAdbIsRefusedBeforeAnythingIsReplaced() async throws {
        let home = makeTemporaryDirectory()
        let target = home.appendingPathComponent("MacCopy/platform-tools")
        // A zip that unpacks but has no adb command in it: not platform-tools. A file is
        // kept in the folder, because ditto won't pack an empty one.
        let staging = makeTemporaryDirectory()
        let speechless = staging.appendingPathComponent("platform-tools", isDirectory: true)
        try FileManager.default.createDirectory(at: speechless, withIntermediateDirectories: true)
        try Data("Pkg.Revision=38.1.0\n".utf8).write(to: speechless.appendingPathComponent("source.properties"))
        let zip = staging.appendingPathComponent("speechless.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", staging.path, zip.path]
        try process.run()
        process.waitUntilExit()
        let zipURL = URL(string: "https://fixture.local/platform-tools_r38.1.0-darwin.zip")!
        let updater = scriptedFetcher(
            responses: [zipURL.absoluteString: try Data(contentsOf: zip)],
            downloadedRoot: target.path
        )

        await #expect(throws: ADBUpdateError.notPlatformTools) {
            try await updater.install(ADBLatest(revision: "38.1.0", zipURL: zipURL, released: nil), fileManager: .default)
        }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    @Test func whatIsInUseIsTheDownloadedCopyElseTheCarriedOne() throws {
        // Both roots hold an adb; the downloaded one is the one in use.
        let home = makeTemporaryDirectory()
        for (name, revision) in [("downloaded", "38.1.0"), ("carried", "37.0.3")] {
            let folder = home.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("#!/bin/sh\n".utf8).write(to: folder.appendingPathComponent("adb"))
            try Data("Pkg.Revision=\(revision)\n".utf8).write(to: folder.appendingPathComponent("source.properties"))
        }
        let both = ADBUpdater(log: log, fetch: Self.neverFetched, downloadedRoot: home.appendingPathComponent("downloaded").path, carriedRoot: home.appendingPathComponent("carried").path)
        #expect(both.carriedOrDownloadedInfo()?.revision == "38.1.0")

        // With nothing downloaded, the carried one is named.
        let onlyCarried = ADBUpdater(log: log, fetch: Self.neverFetched, downloadedRoot: home.appendingPathComponent("nothing").path, carriedRoot: home.appendingPathComponent("carried").path)
        #expect(onlyCarried.carriedOrDownloadedInfo()?.revision == "37.0.3")

        // With neither, nothing is named.
        let neither = ADBUpdater(log: log, fetch: Self.neverFetched, downloadedRoot: home.appendingPathComponent("nothing").path, carriedRoot: home.appendingPathComponent("nothing").path)
        #expect(neither.carriedOrDownloadedInfo() == nil)
    }

    /// For paths the test never asks the updater to walk, a fetch that fails loudly if it
    /// is ever reached.
    private static let neverFetched: @Sendable (URLRequest) async throws -> (Data?, HTTPURLResponse) = { _ in
        Issue.record("the network was reached")
        throw ADBUpdateError.requestRefused(0)
    }
}

extension Date {
    /// Parses an RFC 1123 date, the form HTTP's Last-Modified comes in.
    init?(fromRFC1123 text: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: text) else { return nil }
        self = date
    }
}
