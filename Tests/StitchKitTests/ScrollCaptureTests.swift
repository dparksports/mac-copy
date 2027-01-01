import Foundation
import Testing
@testable import StitchKit

/// Capturing a whole conversation by swiping until the screen stops moving, on a simulated
/// chat that moves the way a phone's would.
@Suite struct ScrollCaptureTests {
    @Test func aWholeConversationIsCapturedWithoutAnyoneTouchingThePhone() async throws {
        let screen = SimulatedChatScreen()
        let chat = screen.chat
        let whole = chat.newest + chat.bandHeight

        let capture = try await ScrollCapture.run(screen: screen)

        // It went on until two swipes in a row moved nothing, and nothing stopped it sooner.
        #expect(capture.ending == nil)
        try #require(capture.images.count == 1)
        let picture = try picture(from: capture.images)
        // The whole list, give or take the strip the title takes off the top of the last screen.
        #expect(abs(picture.height - whole) < 60)
        let match = check(picture, against: chat)
        #expect(match.wrong.isEmpty)
        // From the first message to the last, give or take a few rows of background at either end.
        #expect(match.startsAt >= 0 && match.startsAt < 16)
        #expect(match.startsAt + picture.height >= chat.content.height - 16)
        // Swiped until two in a row moved nothing, and looked more than once per swipe.
        #expect(screen.swipeCount > 4)
        #expect(screen.captures >= screen.swipeCount + 2)
    }

    @Test func aConversationThatFitsOnOneScreenIsOneScreen() async throws {
        let screen = SimulatedChatScreen(SimulatedConversation(bubbles: 3))
        let chat = screen.chat
        #expect(chat.newest == 0)

        let capture = try await ScrollCapture.run(screen: screen)

        #expect(capture.ending == nil)
        let picture = try picture(from: capture.images)
        #expect(capture.images.count == 1)
        // The whole conversation, and nothing like a second screen of it.
        #expect(picture.height >= chat.content.height - 16)
        #expect(picture.height < chat.bandHeight)
        let match = check(picture, against: chat)
        #expect(match.wrong.isEmpty)
        #expect(match.startsAt + picture.height >= chat.content.height - 16)
        // Two swipes that moved nothing, and no more.
        #expect(screen.swipeCount == 2)
    }

    @Test func stoppingGivesWhatWasCapturedSoFar() async throws {
        let screen = SimulatedChatScreen()
        let chat = screen.chat

        let capture = try await ScrollCapture.run(screen: screen, shouldStop: { screen.swipeCount >= 3 })

        // Stopping isn't being stopped: nothing went wrong, there's simply less.
        #expect(capture.ending == nil)
        let picture = try picture(from: capture.images)
        // More than was on the screen to begin with, less than the whole conversation.
        #expect(picture.height > chat.bandHeight + 100)
        #expect(picture.height < chat.newest + chat.bandHeight - 100)
        // Nothing was swiped after the person said stop.
        #expect(screen.swipeCount == 3)
        // It ends at the newest message, and every row but the few under the date pinned at
        // the top is the list's.
        let match = check(picture, against: chat, covered: 16)
        #expect(match.wrong.isEmpty)
        #expect(match.startsAt > 0)
        #expect(match.startsAt + picture.height >= chat.content.height - 16)
    }

    @Test func aBlankScreenIsReportedAsSuch() async throws {
        await #expect(throws: StitchError.blank) {
            try await ScrollCapture.run(screen: BlankScreen())
        }
    }

    @Test func aBlankScreenshotIsReportedAsSuch() async throws {
        await #expect(throws: StitchError.blank) {
            try await ScrollCapture.screenshot(of: BlankScreen())
        }
    }

    @Test func aScreenshotIsTheOneFrame() async throws {
        let screen = SimulatedChatScreen(SimulatedConversation(bubbles: 3))
        let image = try await ScrollCapture.screenshot(of: screen)
        let frame = try ScreenFrame(png: image.png)
        #expect(frame.width == screen.chat.width)
        #expect(frame.height == screen.chat.screenHeight)
    }

    @Test func somethingElseOnTheScreenStopsTheCaptureBeforeItSwipesAgain() async throws {
        let screen = SimulatedChatScreen()
        // A call comes in during the third swipe.
        screen.takeoverAfterSwipes = 3

        let capture = try await ScrollCapture.run(screen: screen)

        // The call screen was never swiped into: the capture stopped at the next look, and said why.
        #expect(capture.ending == .screenChanged)
        #expect(screen.swipeCount == 3)
        // What was captured before the call is still the list's, from partway down to the newest message.
        let picture = try picture(from: capture.images)
        let match = check(picture, against: screen.chat, covered: 16)
        #expect(match.wrong.isEmpty)
        #expect(match.startsAt > 0)
        #expect(match.startsAt + picture.height >= screen.chat.content.height - 16)
    }

    @Test func contentGoingByTooFastIsReportedNotGuessedAt() async throws {
        let screen = SimulatedChatScreen()
        // Four screens' worth per drag: more than any two frames could be matched across.
        screen.distanceMultiplier = 4
        let first = screen.chat.frame()

        let capture = try await ScrollCapture.run(screen: screen)

        #expect(capture.ending == .lostTrack)
        // Nothing beyond the first screen was placed, and it's exactly as it was, fixed parts
        // and all, since no second frame ever showed which rows scroll.
        try #require(capture.images.count == 1)
        let picture = try picture(from: capture.images)
        let guessed = screen.chat.screenHeight / 10
        #expect(picture.height == screen.chat.screenHeight * 9 / 10 - guessed)
        for row in 0..<picture.height {
            #expect(picture.row(row) == first.row(row + guessed))
        }
    }

    @Test func progressIsReportedAlongTheWay() async throws {
        let screen = SimulatedChatScreen()
        let reports = ProgressLog()
        _ = try await ScrollCapture.run(screen: screen, onProgress: reports.add)

        let seen = reports.entries
        #expect(seen.count >= screen.swipeCount)
        #expect(seen.last!.swipes == screen.swipeCount)
        #expect(seen.last!.screens > 3)
        #expect(seen.contains { $0.preview != nil })
        // It only ever grows.
        #expect(zip(seen, seen.dropFirst()).allSatisfy { $0.screens <= $1.screens + 0.0001 })
    }
}

/// Gathers progress reports, from whatever thread they arrive on.
private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ScrollCapture.Progress] = []

    var entries: [ScrollCapture.Progress] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func add(_ progress: ScrollCapture.Progress) {
        lock.lock()
        stored.append(progress)
        lock.unlock()
    }
}
