import Foundation
import Testing
@testable import StitchKit

/// What captured pictures are called, and how they're written.
@Suite struct CaptureFilesTests {
    private let folder = makeTemporaryDirectory()

    @Test func theDefaultNameIsWhatAndWhen() {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(CaptureFiles.defaultName(kind: "Screenshot", at: when) == "Screenshot \(formatter.string(from: when)).png")
    }

    @Test func onePictureKeepsTheNameChosenAndSeveralPartsSayWhichTheyAre() {
        let chosen = folder.appendingPathComponent("chat.png")
        #expect(CaptureFiles.partNames(count: 1, as: chosen) == ["chat.png"])
        #expect(CaptureFiles.partNames(count: 3, as: chosen) == ["chat (1 of 3).png", "chat (2 of 3).png", "chat (3 of 3).png"])
    }

    @Test func writingPutsEachPartNextToTheNameChosen() throws {
        let pictures = [plain(2, 3), plain(2, 5)].map { CapturedImage(png: $0.png(), width: $0.width, height: $0.height) }

        let written = try CaptureFiles.write(pictures, as: folder.appendingPathComponent("chat.png"), isTaken: { _ in false })

        #expect(written.map(\.lastPathComponent) == ["chat (1 of 2).png", "chat (2 of 2).png"])
        let heights = try written.map { try ScreenFrame(png: Data(contentsOf: $0)).height }
        #expect(heights == [3, 5])
    }

    @Test func aPartThatIsAlreadyThereIsNumberedRatherThanWrittenOver() throws {
        let first = folder.appendingPathComponent("chat (1 of 2).png")
        let second = folder.appendingPathComponent("chat (2 of 2).png")
        try Data("kept".utf8).write(to: second)
        let pictures = [plain(2, 3), plain(2, 5)].map { CapturedImage(png: $0.png(), width: $0.width, height: $0.height) }

        let written = try CaptureFiles.write(pictures, as: folder.appendingPathComponent("chat.png"))

        #expect(written.map(\.lastPathComponent) == ["chat (1 of 2).png", "chat (2 of 2) 2.png"])
        #expect(try Data(contentsOf: second) == Data("kept".utf8))
    }

    private func plain(_ width: Int, _ height: Int) -> ScreenFrame {
        ScreenFrame(width: width, height: height, rgba: (0xEE, 0xE8, 0xDF, 255))
    }
}
