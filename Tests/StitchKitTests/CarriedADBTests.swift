import Foundation
import Testing

@testable import StitchKit

/// The adb command MacCopy carries or downloads: how it says what it is, how two revisions
/// compare, and where MacCopy looks for its own copies before the machine's.
@Suite struct CarriedADBTests {
    @Test func theRevisionIsReadFromSourceProperties() {
        // The file Google ships, verbatim shape.
        let shipped = "Pkg.UserSrc=false\nPkg.Revision=37.0.3\n"
        #expect(CarriedADB.parse(shipped) == "37.0.3")
        // Whitespace around the parts changes nothing.
        #expect(CarriedADB.parse(" Pkg.Revision = 38.1.0 \n") == "38.1.0")
        // A file that doesn't say isn't an adb MacCopy can name.
        #expect(CarriedADB.parse("Pkg.UserSrc=false") == nil)
        #expect(CarriedADB.parse("") == nil)
        #expect(CarriedADB.parse("Pkg.Revision=") == nil)
    }

    @Test func revisionsCompareNumerically() {
        #expect(CarriedADB.compareRevision("37.0.3", "37.0.2") > 0)
        #expect(CarriedADB.compareRevision("36.0.0", "37.0.3") < 0)
        #expect(CarriedADB.compareRevision("37.0.3", "37.0.3") == 0)
        // A missing part counts as zero.
        #expect(CarriedADB.compareRevision("37", "37.0.0") == 0)
        // Parts are numbers, not strings: ten comes after nine.
        #expect(CarriedADB.compareRevision("37.0.10", "37.0.9") > 0)
        #expect(CarriedADB.compareRevision("", "0.0.1") < 0)
    }

    @Test func anAdbCommandIsNamedByThePropertiesBesideIt() throws {
        let folder = makeTemporaryDirectory()
        try Data("Pkg.Revision=37.0.3\n".utf8).write(to: folder.appendingPathComponent("source.properties"))
        let adb = folder.appendingPathComponent("adb")
        try Data("#!/bin/sh\n".utf8).write(to: adb)
        let shipped = Date(timeIntervalSince1970: 1_794_806_400) // 16 Nov 2026
        try FileManager.default.setAttributes([.modificationDate: shipped], ofItemAtPath: adb.path)

        let info = try #require(CarriedADB.info(atADB: adb.path))
        #expect(info.revision == "37.0.3")
        #expect(info.released == shipped)
        #expect(info.description == "37.0.3 (\(CarriedADB.dateText(shipped)))")
        // Nothing to name, nothing named.
        #expect(CarriedADB.info(atADB: folder.appendingPathComponent("nope").path) == nil)
        let speechless = makeTemporaryDirectory()
        try Data("#!/bin/sh\n".utf8).write(to: speechless.appendingPathComponent("adb"))
        #expect(CarriedADB.info(atADB: speechless.appendingPathComponent("adb").path) == nil)
    }

    @Test func macCopySOwnCopiesAreLookedAtFirst() {
        let candidates = StockADBScreen.findADBCandidates(downloadedRoot: "/dl", carriedRoot: "/carry")
        // A downloaded copy first, the carried one second, and the machine's own after:
        // the fallback never depends on what the machine happens to have.
        #expect(candidates.prefix(2) == ["/dl/adb", "/carry/adb"])
        #expect(candidates.contains("/opt/homebrew/bin/adb"))
        // Without anything carried, that place is simply absent, not empty.
        let withoutCarried = StockADBScreen.findADBCandidates(downloadedRoot: "/dl", carriedRoot: nil)
        #expect(withoutCarried.first == "/dl/adb")
        #expect(!withoutCarried.contains("/adb"))
    }

    @Test func aQuarantineOnMacCopySOwnCopyIsLifted() throws {
        let folder = makeTemporaryDirectory()
        let ours = folder.appendingPathComponent("adb")
        let theirs = folder.appendingPathComponent("other")
        for file in [ours, theirs] {
            try Data("#!/bin/sh\n".utf8).write(to: file)
            setxattr(file.path, "com.apple.quarantine", "0083", 4, 0, 0)
        }
        let prefixes = [folder.path]

        StockADBScreen.stripQuarantineIfOurs(ours.path, ourPrefixes: prefixes)

        func quarantined(_ path: String) -> Bool {
            getxattr(path, "com.apple.quarantine", nil, 0, 0, 0) >= 0
        }
        #expect(!quarantined(ours.path))
        // A file MacCopy didn't put there keeps whatever the system gave it.
        #expect(quarantined(theirs.path))
    }
}
