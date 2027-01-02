import Foundation
import Testing

@testable import ADBKit
import StitchKit
@testable import maccopy_cli

/// What the screenshot commands call their files, and how they say what went wrong.
@Suite struct ScreenshotNamingTests {
    /// A moment to say the pictures were taken at.
    private let when = Date(timeIntervalSince1970: 1_800_000_000)

    /// How the commands spell that moment, the way macOS spells it.
    private let moment: String = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return formatter.string(from: Date(timeIntervalSince1970: 1_800_000_000))
    }()

    private func arguments(_ tokens: [String]) -> Arguments {
        Arguments.parse(["screenshot"] + tokens)
    }

    /// The names `count` pictures get, in a folder of their own, where the names in `taken` are
    /// already files.
    private func names(_ count: Int, kind: String = "Screenshot", _ tokens: [String] = [], taken: Set<String> = []) throws -> [String] {
        let folder = try temporaryDirectory()
        return try MacCopyCLI.destinations(
            for: count, kind: kind, arguments: arguments(tokens), in: folder, at: when,
            isTaken: { taken.contains($0.lastPathComponent) }
        ).map(\.lastPathComponent)
    }

    @Test func aScreenshotIsNamedAfterTheMomentItWasTaken() throws {
        let given = try names(1)
        #expect(given == ["Screenshot \(moment).png"])
    }

    @Test func toNamesTheFile() throws {
        let folder = try temporaryDirectory()
        let urls = try MacCopyCLI.destinations(
            for: 1, kind: "Screenshot", arguments: arguments(["--to", folder.path + "/chat.jpg"]), in: folder, at: when, isTaken: { _ in false }
        )
        // It's a PNG whatever the name ends in.
        #expect(urls.map(\.lastPathComponent) == ["chat.png"])
    }

    @Test func toAFolderHasThePictureNamedInIt() throws {
        let folder = try temporaryDirectory()
        let urls = try MacCopyCLI.destinations(
            for: 1, kind: "Screenshot", arguments: arguments(["--to", folder.path]), in: URL(fileURLWithPath: "/"), at: when, isTaken: { _ in false }
        )
        #expect(urls.count == 1)
        #expect(urls[0].deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL)
        #expect(urls[0].lastPathComponent == "Screenshot \(moment).png")
    }

    @Test func aFolderThatIsntThereIsSaidSo() throws {
        #expect(throws: MacCopyCLI.Failure.self) {
            try names(1, ["--to", "/no/such/folder/"])
        }
    }

    @Test func severalPartsEachSayWhichTheyAre() throws {
        #expect(try names(3, kind: "Scrolling capture") == [
            "Scrolling capture \(moment) (1 of 3).png",
            "Scrolling capture \(moment) (2 of 3).png",
            "Scrolling capture \(moment) (3 of 3).png",
        ])
    }

    @Test func aTakenNameGetsANumberAsFinderGivesIt() throws {
        #expect(try names(1, taken: ["Screenshot \(moment).png"]) == ["Screenshot \(moment) 2.png"])
    }

    @Test func aFailureFromTheDebugInterfaceComesWithWhatToDoAboutIt() {
        let text = MacCopyCLI.Failure(ADBError.debuggingOff).description
        #expect(text.hasPrefix("USB debugging is switched off on the phone."))
        // The advice, with its steps, the way any other issue is shown.
        #expect(text.contains("\n\nUSB debugging is off.\n  "))
        #expect(text.contains("\n  1. Open Settings on the phone, then About phone."))
    }

    @Test func optionsMayBeWrittenWithAnEqualsSign() {
        let parsed = arguments(["--to=chat.png"])
        #expect(parsed.option("to") == "chat.png")
        #expect(parsed.positional.isEmpty)
    }

    @Test func theAdbFlagNamesTheCommandToReadWith() {
        // `--adb /path` says where the adb command is; a bare `--adb` leaves the path to be
        // looked up in the usual places.
        #expect(arguments(["--adb", "/opt/homebrew/bin/adb"]).option("adb") == "/opt/homebrew/bin/adb")
        #expect(arguments(["--adb=/usr/local/bin/adb"]).option("adb") == "/usr/local/bin/adb")
        #expect(arguments(["--adb"]).flag("adb"))
        #expect(arguments(["--adb"]).option("adb") == nil)
        // Without it, neither is set: MacCopy's own stack goes first, and the adb command is
        // its own fallback.
        #expect(arguments([]).option("adb") == nil && !arguments([]).flag("adb"))
    }

    @Test func theWatchFlagChoosesGuidedCapture() {
        #expect(arguments(["--watch"]).flag("watch"))
        #expect(!arguments([]).flag("watch"))
    }

    @Test func theNowFlagSkipsTheChatReadyPause() {
        #expect(arguments(["--now"]).flag("now"))
        #expect(!arguments([]).flag("now"))
    }

    @Test func theAdbHintIsSaidWhenTheAllowBoxProbablyCameUpAgain() {
        // Something came up, and this connection had needed the Allow box: quite probably
        // the box again, and that's worth saying.
        let hint = MacCopyCLI.adbHint(after: .screenChanged, via: .builtIn(remembered: false))
        #expect(hint != nil && hint?.contains("capture-scroll --adb") == true)
        // A phone that remembered by itself can't have been the one showing the box.
        #expect(MacCopyCLI.adbHint(after: .screenChanged, via: .builtIn(remembered: true)) == nil)
        // Something else ended the capture, or nothing did: nothing to say.
        #expect(MacCopyCLI.adbHint(after: .lostTrack, via: .builtIn(remembered: false)) == nil)
        #expect(MacCopyCLI.adbHint(after: nil, via: .builtIn(remembered: false)) == nil)
        // Reading through the adb command already leaves the box out of it.
        #expect(MacCopyCLI.adbHint(after: .screenChanged, via: .adb(fellBack: true)) == nil)
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("maccopy-cliTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
