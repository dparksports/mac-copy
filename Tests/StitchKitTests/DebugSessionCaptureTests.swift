import Foundation
import Testing
@testable import ADBKit
@testable import StitchKit

/// A capture the way the app and the command line make one: over a debug session to a phone,
/// here a simulated one, with `screencap` for every frame and `input swipe` for every swipe.
@Suite struct DebugSessionCaptureTests {
    private func openSession(to screen: SimulatedChatScreen) async throws -> (session: ADBSession, phone: SimulatedAdbd, folder: URL) {
        let folder = makeTemporaryDirectory()
        let keys = ADBKeyStore(fileURL: folder.appendingPathComponent("adbkey"))
        let phone = SimulatedAdbd(display: screen, keys: keys)
        let session = try await ADBSession.open(transport: phone.makeTransport(), keys: keys, authorizationTimeout: 10)
        return (session, phone, folder)
    }

    @Test func aScreenshotComesBackAsTheScreenShowsIt() async throws {
        let screen = SimulatedChatScreen()
        let (session, _, folder) = try await openSession(to: screen)
        defer { try? FileManager.default.removeItem(at: folder) }

        let image = try await ScrollCapture.screenshot(of: ADBScrollingScreen(session: session))
        await session.close()

        let frame = try ScreenFrame(png: image.png)
        #expect(image.width == screen.chat.width && image.height == screen.chat.screenHeight)
        #expect(frame == screen.chat.frame())
    }

    @Test func aWholeConversationIsCapturedOverTheCable() async throws {
        let screen = SimulatedChatScreen()
        let (session, phone, folder) = try await openSession(to: screen)
        defer { try? FileManager.default.removeItem(at: folder) }

        let capture = try await ScrollCapture.run(screen: ADBScrollingScreen(session: session))
        await session.close()

        #expect(capture.ending == nil)
        try #require(capture.images.count == 1)
        let picture = try picture(from: capture.images)
        let match = check(picture, against: screen.chat)
        #expect(match.wrong.isEmpty)
        #expect(match.startsAt >= 0 && match.startsAt < 16)
        #expect(match.startsAt + picture.height >= screen.chat.content.height - 16)

        // The phone was asked for nothing but the screen, and for swipes down its middle.
        let commands = phone.commandsRun
        let swipes = commands.filter { $0.hasPrefix("exec:input swipe ") }
        #expect(commands.count - swipes.count == screen.captures)
        #expect(swipes.count == screen.swipeCount)
        for (index, swipe) in swipes.enumerated() {
            let words = swipe.split(separator: " ")
            #expect(words[0] == "exec:input" && words[1] == "swipe")
            let x1 = Int(words[2])!, y1 = Int(words[3])!, x2 = Int(words[4])!, y2 = Int(words[5])!
            #expect(x1 == x2 && x1 == screen.chat.width / 2)
            if index == 0 {
                #expect(y2 < y1)
            } else {
                #expect(y2 > y1)
            }
        }
    }

    @Test func aPhoneSizedConversationIsCapturedOverTheCable() async throws {
        // Twice the layout's size in each direction, 480 by 1040: towards what a phone sends.
        let screen = SimulatedChatScreen(SimulatedConversation(scale: 2, bubbles: 14))
        let (session, phone, folder) = try await openSession(to: screen)
        defer { try? FileManager.default.removeItem(at: folder) }

        // Frames this size are slow to match in a debug build, so the watch for each swipe is
        // given time; what's being tested isn't the clock.
        var options = ScrollCapture.Options()
        options.maxSeconds = 900
        let capture = try await ScrollCapture.run(screen: ADBScrollingScreen(session: session), options: options)
        await session.close()

        #expect(capture.ending == nil)
        try #require(capture.images.count == 1)
        let picture = try picture(from: capture.images)
        #expect(picture.width == 480 && picture.height > 1_500)
        let match = check(picture, against: screen.chat)
        #expect(match.wrong.isEmpty)
        #expect(match.startsAt >= 0 && match.startsAt < 32)
        #expect(match.startsAt + picture.height >= screen.chat.content.height - 32)
        #expect(phone.commandsRun.filter { $0.hasPrefix("exec:input swipe") }.count == screen.swipeCount)
    }

    @Test func aGuidedCaptureAsksThePhoneForNothingButTheScreen() async throws {
        let screen = SimulatedChatScreen(SimulatedConversation(bubbles: 14))
        let (session, phone, folder) = try await openSession(to: screen)
        defer { try? FileManager.default.removeItem(at: folder) }
        var options = ScrollCapture.Options()
        options.stillSeconds = 0.3
        // The person scrolls by hand — on the phone, never through the cable — a pull at a
        // time, waiting for the list to arrive before pulling again.
        let scroller = Task.detached {
            while screen.chat.offset > 104, !Task.isCancelled {
                screen.drag(x1: screen.chat.width / 2, y1: 400, x2: screen.chat.width / 2, y2: 500, millis: 150)
                // A drag of 100 carries a fling a quarter of itself again; the list gets
                // there only as the capture looks, so waiting for the exact place paces
                // the hand to the capture, whatever speed it runs at.
                let target = max(0, screen.chat.offset - 125)
                while !Task.isCancelled, screen.chat.offset != target {
                    try? await Task.sleep(for: .milliseconds(5))
                }
            }
        }

        let capture = try await ScrollCapture.watchOnly(screen: ADBScrollingScreen(session: session), options: options)
        scroller.cancel()
        await session.close()

        #expect(capture.ending == nil)
        // Every command over the cable was a screencap: not one swipe crossed it — the hand
        // on the phone never travels as a command.
        #expect(phone.commandsRun.allSatisfy { $0.hasPrefix("exec:screencap") })
        #expect(phone.commandsRun.count == screen.captures)
    }

    @Test func aPhoneWithNothingToSayAboutTheScreenIsReportedNotHungOn() async throws {
        // A phone whose screencap fails: the capture ends with what it has, which here is nothing.
        let screen = SimulatedChatScreen()
        let (session, _, folder) = try await openSession(to: screen)
        defer { try? FileManager.default.removeItem(at: folder) }
        await session.close()

        await #expect(throws: ADBError.notConnected) {
            _ = try await ScrollCapture.screenshot(of: ADBScrollingScreen(session: session))
        }
    }
}
