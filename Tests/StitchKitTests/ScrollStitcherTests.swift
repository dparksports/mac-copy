import Foundation
import Testing
@testable import StitchKit

/// Placing frames by their content, leaving out what stays still, and keeping memory flat.
@Suite struct ScrollStitcherTests {
    /// Feeds the chat from its newest row to its oldest in steps of `step`, then one frame
    /// more of the same. Returns what each frame came to.
    @discardableResult
    private func scrollThrough(_ chat: SimulatedConversation, step: Int = 120, by stitcher: ScrollStitcher) -> [ScrollStitcher.Outcome] {
        var outcomes = [stitcher.add(chat.frame())]
        while chat.offset > 0 {
            chat.scrollTo(chat.offset - step)
            outcomes.append(stitcher.add(chat.frame()))
        }
        outcomes.append(stitcher.add(chat.frame()))
        return outcomes
    }

    /// Rows of `picture` that aren't the row of the chat's list they should be. The one thing
    /// allowed to differ is the floating button, which covers part of the newest rows in the
    /// first frame, the only frame that shows them.
    private func mismatchedRows(_ picture: ScreenFrame, in chat: SimulatedConversation, topLost: Int) -> [Int] {
        var bad: [Int] = []
        for row in 0..<picture.height {
            let listRow = row + topLost
            guard listRow < chat.content.height else {
                bad.append(row)
                continue
            }
            var expected = chat.content.row(listRow)
            var actual = picture.row(row)
            if chat.floatingButtonRows.contains(listRow) {
                for x in chat.floatingButtonColumns {
                    for channel in 0..<4 {
                        let at = x * 4 + channel
                        expected[at] = 0
                        actual[at] = 0
                    }
                }
            }
            if expected != actual { bad.append(row) }
        }
        return bad
    }

    @Test func framesOfAScrollingChatReassembleIntoTheList() throws {
        let chat = SimulatedConversation()
        let stitcher = ScrollStitcher(width: chat.width, height: chat.screenHeight)

        let outcomes = scrollThrough(chat, by: stitcher)

        var advanced = 0
        for outcome in outcomes.dropFirst().dropLast() {
            if case .advanced = outcome { advanced += 1 }
        }
        #expect(advanced == outcomes.count - 2)
        #expect(outcomes.last == .unchanged)

        let parts = try stitcher.finish()
        let picture = try ScreenFrame(png: try #require(parts.first).png)
        // The date pinned under the title costs a few rows at the very top, which no frame
        // shows uncovered. Nothing else is lost or altered.
        let topLost = stitcher.bandTop - chat.bandTop
        #expect(topLost >= 0 && topLost < 30)
        #expect(picture.height == chat.newest + stitcher.bandHeight)
        let bad = mismatchedRows(picture, in: chat, topLost: topLost)
        #expect(mismatchedRows(picture, in: chat, topLost: topLost).isEmpty)
    }

    @Test func theScrollingPartIsFoundFromTheFrames() {
        let chat = SimulatedConversation()
        let stitcher = ScrollStitcher(width: chat.width, height: chat.screenHeight)
        #expect(stitcher.bandTop == chat.screenHeight / 10)

        _ = scrollThrough(chat, by: stitcher)

        // Title and message box are out. A row counts as scrolling if any part of it
        // changed, so the strip under the pinned date counts: the date only covers its middle.
        #expect(stitcher.bandTop >= chat.bandTop)
        #expect(stitcher.bandTop < chat.bandTop + 40)
        #expect(stitcher.bandBottom <= chat.bandBottom)
        #expect(stitcher.bandBottom > chat.bandBottom - 40)
    }

    @Test func nothingFixedOnTheScreenReachesThePicture() throws {
        let chat = SimulatedConversation()
        let stitcher = ScrollStitcher(width: chat.width, height: chat.screenHeight)
        _ = scrollThrough(chat, by: stitcher)
        let parts = try stitcher.finish()
        let picture = try ScreenFrame(png: try #require(parts.first).png)

        // The title, the message box's field and the floating button are all colours the list
        // never uses. The button is allowed in the newest rows, where only the first frame
        // shows them.
        let buttonRows = chat.floatingButtonRows.count
        for row in 0..<(picture.height - buttonRows) {
            let pixels = picture.row(row)
            for x in 0..<chat.width {
                let r = Int(pixels[x * 4]), g = Int(pixels[x * 4 + 1]), b = Int(pixels[x * 4 + 2])
                let teal = r < 20 && (80...110).contains(g) && (70...100).contains(b)
                let field = r == 0xF0 && g == 0xF0 && b == 0xF4
                if teal || field {
                    Issue.record("a fixed part's colour at row \(row), column \(x)")
                    return
                }
            }
        }
    }

    @Test func anUnmovingFrameIsUnchanged() {
        let chat = SimulatedConversation()
        let stitcher = ScrollStitcher(width: chat.width, height: chat.screenHeight)
        _ = stitcher.add(chat.frame())
        #expect(stitcher.add(chat.frame()) == .unchanged)
    }

    @Test func aFrameTooFarToMatchIsRejected() {
        let chat = SimulatedConversation()
        let stitcher = ScrollStitcher(width: chat.width, height: chat.screenHeight)
        _ = stitcher.add(chat.frame())

        // Further than the scrolling part leaves room to match: a piece would be missing.
        let start = chat.offset
        chat.scrollTo(start - stitcher.longestSafeStep - 200)
        #expect(stitcher.add(chat.frame()) == .rejected(.tooFar))

        // The next frame that can be matched still is, against the last one placed.
        chat.scrollTo(start - 100)
        #expect(stitcher.add(chat.frame()) == .advanced(pixels: 100))
    }

    @Test func aBlankStretchGivesNoAnswerAndIsRejected() {
        let chat = SimulatedConversation()
        let stitcher = ScrollStitcher(width: chat.width, height: chat.screenHeight)
        let blank = ScreenFrame(width: chat.width, height: chat.screenHeight, rgba: (0xEE, 0xE8, 0xDF, 255))
        _ = stitcher.add(blank)
        #expect(stitcher.add(blank) == .rejected(.ambiguous))
    }

    @Test func aSpringBackAtTheTopIsFollowedWithoutPlacingAnything() throws {
        let chat = SimulatedConversation()
        let stitcher = ScrollStitcher(width: chat.width, height: chat.screenHeight)
        _ = scrollThrough(chat, by: stitcher)
        let rest = stitcher.position

        // Dragged past the top: older "content" (the blank above the list) comes into view,
        // then it springs back in two steps.
        chat.pull = 60
        #expect(stitcher.add(chat.frame()) == .advanced(pixels: 60))
        chat.pull = 20
        #expect(stitcher.add(chat.frame()) == .backward(pixels: 40))
        chat.pull = 0
        #expect(stitcher.add(chat.frame()) == .backward(pixels: 20))
        #expect(stitcher.position == rest)
        // Still matching afterwards.
        #expect(stitcher.add(chat.frame()) == .unchanged)

        let parts = try stitcher.finish()
        let picture = try ScreenFrame(png: try #require(parts.first).png)
        // The rows the drag brought into view went back with it: the picture starts where the
        // screen came to rest, and every row in it is the list's.
        #expect(picture.height == chat.newest + stitcher.bandHeight)
        #expect(mismatchedRows(picture, in: chat, topLost: stitcher.bandTop - chat.bandTop).isEmpty)
    }

    @Test func aSingleFrameIsItsOwnScrollingPart() throws {
        let chat = SimulatedConversation(bubbles: 3)
        let stitcher = ScrollStitcher(width: chat.width, height: chat.screenHeight)
        #expect(stitcher.add(chat.frame()) == .placed)
        let parts = try stitcher.finish()
        #expect(parts.count == 1)
        // Everything below an estimated status bar and title, above an estimated message box.
        #expect(try #require(parts.first).height == chat.screenHeight * 9 / 10 - chat.screenHeight / 10)
    }

    @Test func longCapturesAreCutIntoPartsViewersCanOpen() throws {
        let chat = SimulatedConversation(bubbles: 400)
        let stitcher = ScrollStitcher(width: chat.width, height: chat.screenHeight, maxPartHeight: 1500)
        _ = scrollThrough(chat, by: stitcher)
        let parts = try stitcher.finish()

        let whole = chat.newest + stitcher.bandHeight
        #expect(parts.count == (whole + 1499) / 1500)
        #expect(parts.allSatisfy { $0.height <= 1500 && $0.height > 0 })
        #expect(parts.reduce(0) { $0 + $1.height } == whole)
        // Oldest part first, and in order they're the whole list.
        var rows: [[UInt8]] = []
        for part in parts {
            let image = try ScreenFrame(png: part.png)
            #expect(image.width == chat.width)
            rows += (0..<image.height).map { image.row($0) }
        }
        let picture = ScreenFrame(width: chat.width, height: rows.count, pixels: rows.flatMap { $0 })
        #expect(mismatchedRows(picture, in: chat, topLost: stitcher.bandTop - chat.bandTop).isEmpty)
    }

    @Test func aPreviewIsAvailableWhileCapturing() throws {
        let chat = SimulatedConversation()
        let stitcher = ScrollStitcher(width: chat.width, height: chat.screenHeight)
        #expect(stitcher.preview(maxHeight: 200) == nil)
        _ = stitcher.add(chat.frame())
        chat.scrollTo(chat.offset - 120)
        _ = stitcher.add(chat.frame())

        let preview = try #require(stitcher.preview(maxHeight: 200))
        #expect(preview.height <= 200 && preview.height > 0)
        #expect(preview.width > 0 && preview.width <= chat.width)
    }

    @Test func phoneSizedFramesArePlacedInGoodTime() {
        // 960 by 2080, on the way to a phone's 1080 by 2400.
        let chat = SimulatedConversation(scale: 4, bubbles: 200)
        let stitcher = ScrollStitcher(width: chat.width, height: chat.screenHeight)
        let started = Date()
        _ = stitcher.add(chat.frame())
        chat.scrollTo(chat.offset - 800)
        #expect(stitcher.add(chat.frame()) == .advanced(pixels: 800))
        chat.scrollTo(chat.offset - 800)
        #expect(stitcher.add(chat.frame()) == .advanced(pixels: 800))
        #expect(Date().timeIntervalSince(started) < 20)
    }
}
