import CoreGraphics
import Foundation
import Testing
@testable import StitchKit

/// A screen that is all black, as one from an app that forbids screenshots comes back.
struct BlankScreen: ScrollingScreen {
    func capture() async throws -> ScreenFrame {
        ScreenFrame(width: 240, height: 520, rgba: (0, 0, 0, 255))
    }

    func swipe(x1: Int, y1: Int, x2: Int, y2: Int, millis: Int) async throws {}
}

extension ScreenFrame {
    /// The pixels of one row.
    func row(_ y: Int) -> [UInt8] {
        Array(pixels[(y * width * 4)..<((y + 1) * width * 4)])
    }

    /// The pixels of one row, only in `columns`.
    func row(_ y: Int, columns: Range<Int>) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(columns.count * 4)
        for x in columns {
            let at = (y * width + x) * 4
            out.append(contentsOf: pixels[at..<(at + 4)])
        }
        return out
    }
}

func picture(from images: [CapturedImage]) throws -> ScreenFrame {
    try ScreenFrame(png: try #require(images.first).png)
}

/// Which row of the conversation the picture starts at, and which of its rows aren't the
/// list's. The first row with something in it says where the picture starts, since few rows
/// of the list look alike. The floating button may cover the newest rows, and the first
/// `covered` rows, where a date pinned under the title sits when the capture stopped
/// partway down, are left out of the count — as are the last `coveredEnd`, the strip of
/// the screen that stays put below the list, which a picture carries with its newest rows
/// by the stitcher's own design.
func check(
    _ picture: ScreenFrame,
    against chat: SimulatedConversation,
    covered: Int = 0,
    coveredEnd: Int = 0
) -> (startsAt: Int, wrong: [Int]) {
    let list = chat.content
    let blank = list.row(0)
    // The pinned date, as the screen draws it right now: fixed UI the picture rightly
    // carries when the capture stopped partway down — the strip the screen came to rest
    // on — and no measure of the list's own rows.
    let screen = chat.frame()
    let pinned = (chat.bandTop..<(chat.bandTop + 24)).map { screen.row($0) }
    let rows = Array(stride(from: covered, to: max(covered, picture.height - coveredEnd), by: 7))
    var startsAt = 0
    for row in rows {
        let probe = picture.row(row)
        guard probe != blank else { continue }
        let alike = (0..<list.height).filter { !chat.floatingButtonRows.contains($0) && list.row($0) == probe }
        if alike.count == 1 {
            startsAt = alike[0] - row
            break
        }
    }
    var wrong: [Int] = []
    for row in rows {
        if pinned.contains(picture.row(row)) { continue }
        let listRow = row + startsAt
        if listRow < 0 {
            if picture.row(row) != blank { wrong.append(row) }
        } else if listRow >= list.height {
            wrong.append(row)
        } else if !chat.floatingButtonRows.contains(listRow), list.row(listRow) != picture.row(row) {
            wrong.append(row)
        }
    }
    return (startsAt, wrong)
}


/// A unique temporary directory; the caller removes it when done.
func makeTemporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("maccopy-stitch-tests-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// The simulated chat with a person's hand on it. The hand scrolls by dragging, the way a
/// thumb does — through the screen's own swipe mechanics, so the list moves as it moves for
/// real. What the wrapper counts is the other thing: `swipe`, which is what MacCopy would
/// send if it were doing the scrolling itself. Guided mode must never call it.
final class HandOnChat: ScrollingScreen, @unchecked Sendable {
    let screen: SimulatedChatScreen
    private let lock = NSLock()
    private var macCopySwipes = 0

    init(_ screen: SimulatedChatScreen) {
        self.screen = screen
    }

    var macCopySwipeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return macCopySwipes
    }

    func capture() async throws -> ScreenFrame {
        try await screen.capture()
    }

    func swipe(x1: Int, y1: Int, x2: Int, y2: Int, millis: Int) async throws {
        lock.lock()
        macCopySwipes += 1
        lock.unlock()
        try await screen.swipe(x1: x1, y1: y1, x2: x2, y2: y2, millis: millis)
    }

    /// Where the hand's last pull leaves the list: a pull sets the screen's own target, and
    /// the list gets there only as the capture looks at it — so waiting for it paces the
    /// hand to the capture, whatever speed the capture runs at.
    private var pendingTarget: Int?

    /// The hand pulls the list up by about `rows`, toward its older end.
    func handScroll(_ rows: Int) {
        screen.drag(x1: screen.chat.width / 2, y1: 400, x2: screen.chat.width / 2, y2: 400 + rows, millis: 150)
        // The screen's own arithmetic: a drag carries a fling a quarter of itself again.
        pendingTarget = max(0, screen.chat.offset - rows - rows / 4)
    }

    /// Waits until the list has arrived where the hand last left it. Waiting for the exact
    /// place, not for a quiet moment, matters: a fast capture can slip between two samples
    /// of a quiet list and mistake it for rest, piling pulls up faster than the capture
    /// consumes them.
    func waitForRest() async {
        guard let target = pendingTarget else { return }
        while !Task.isCancelled, screen.chat.offset != target {
            try? await Task.sleep(for: .milliseconds(5))
        }
        pendingTarget = nil
    }
}
