import AppKit
import Foundation
import ImageIO
import Testing

import ADBKit
import MTPKit
import StitchKit
@testable import MacCopyApp

/// Taking pictures of the phone's screen through the window's controller, against a simulated
/// phone on a simulated cable.
@Suite @MainActor struct ScreenCaptureControllerTests {
    private let log = DiagnosticsLog(echoToStderr: false)
    private let folder = makeTemporaryDirectory()

    /// A controller whose phone is `screen`. Each session gets a cable of its own, as it would
    /// over USB, and the cable keeps the phone alive for as long as it's open.
    private func controller(showing screen: SimulatedChatScreen) -> ScreenCaptureController {
        let keyFile = folder.appendingPathComponent("adbkey")
        let source = ScreenSource(log: log, memory: HeadMemory(), builtin: { _, _ in
            let keys = ADBKeyStore(fileURL: keyFile)
            let phone = SimulatedAdbd(display: screen, keys: keys)
            let session = try await ADBSession.open(transport: phone.makeTransport(), keys: keys)
            return ADBOpenedScreen(session: session)
        })
        return ScreenCaptureController(source: source, log: log)
    }

    /// A controller whose phone can't be reached, failing with `error`.
    private func controller(failing error: ADBError) -> ScreenCaptureController {
        ScreenCaptureController(source: ScreenSource(log: log, memory: HeadMemory(), builtin: { _, _ in throw error }), log: log)
    }

    @Test func aScreenshotEndsUpAsAPictureToSave() async {
        let controller = controller(showing: SimulatedChatScreen())

        await controller.takeScreenshot()

        #expect(controller.isPresented)
        #expect(controller.phase == .done)
        #expect(!controller.isScrolling && !controller.isBusy)
        #expect(controller.hasPicture)
        #expect(controller.images.count == 1)
        #expect(controller.sizeDescription == "240 × 520")
        #expect(controller.preview != nil)
        #expect(controller.savedTo.isEmpty)
        #expect(controller.via == .builtIn(remembered: true))
    }

    @Test func aScrollingCaptureWaitsForTheChatToBeReadyBeforeItsFirstSwipe() async {
        let screen = SimulatedChatScreen(SimulatedConversation(bubbles: 14))
        let controller = controller(showing: screen)
        let capture = Task { await controller.captureScrollingScreen() }

        #expect(await eventually(timeout: 60) { controller.phase == .positioning })
        // Getting the chat ready costs the phone nothing: not one screenshot, not one
        // swipe, until the person says Start — the first frame is what the swipes are
        // aimed from, so it waits to be of the chat itself.
        #expect(screen.captures == 0 && screen.swipeCount == 0)

        await controller.start()
        await capture.value

        #expect(controller.phase == .done)
        #expect(controller.images.count == 1 && controller.images[0].height > 800)
    }

    @Test func aScrollingCaptureRunsBackToTheStartAndStopsByItself() async {
        let controller = controller(showing: SimulatedChatScreen(SimulatedConversation(bubbles: 14)))
        let capture = Task { await controller.captureScrollingScreen() }
        #expect(await eventually(timeout: 60) { controller.phase == .positioning })
        await controller.start()
        await capture.value

        #expect(controller.phase == .done)
        #expect(controller.isScrolling)
        #expect(controller.ending == nil)
        #expect(!controller.wasStopped)
        // More than one screen's worth, and at least the two swipes at the end that move nothing.
        #expect(controller.swipes >= 3)
        #expect(controller.screens > 1.5)
        // Fourteen bubbles come to about 900 rows.
        #expect(controller.images.count == 1 && controller.images[0].height > 800)
        #expect(controller.preview != nil)
    }

    @Test func stoppingKeepsWhatWasCaptured() async {
        let screen = SimulatedChatScreen(SimulatedConversation(bubbles: 40))
        let controller = controller(showing: screen)
        let capture = Task { await controller.captureScrollingScreen() }
        #expect(await eventually(timeout: 60) { controller.phase == .positioning })
        await controller.start()
        #expect(await eventually(timeout: 60) { controller.swipes >= 2 })

        controller.stop()
        #expect(controller.isStopping)
        await capture.value

        #expect(controller.phase == .done)
        #expect(controller.wasStopped && controller.ending == nil)
        // Part of the way, not the whole way.
        #expect(controller.images.count == 1)
        #expect(controller.images[0].height > screen.chat.bandHeight)
        #expect(controller.images[0].height < screen.chat.newest + screen.chat.bandHeight)
    }

    @Test func aSecondAskWhileBusyIsIgnored() async {
        let controller = controller(showing: SimulatedChatScreen(SimulatedConversation(bubbles: 40)))
        let capture = Task { await controller.captureScrollingScreen() }
        #expect(await eventually(timeout: 60) { controller.phase == .positioning })
        await controller.start()
        #expect(await eventually(timeout: 60) { controller.phase == .scrolling })

        await controller.takeScreenshot()

        #expect(controller.isScrolling)
        #expect(controller.phase == .scrolling || controller.phase == .done)
        controller.stop()
        await capture.value
    }

    @Test func closingTheSheetWhileCapturingThrowsThePictureAway() async {
        let controller = controller(showing: SimulatedChatScreen(SimulatedConversation(bubbles: 40)))
        let capture = Task { await controller.captureScrollingScreen() }
        #expect(await eventually(timeout: 60) { controller.phase == .positioning })
        await controller.start()
        #expect(await eventually(timeout: 60) { controller.phase == .scrolling })

        controller.dismiss()
        #expect(!controller.isPresented)
        await capture.value
        #expect(await eventually { !controller.isBusy })

        #expect(controller.phase == .idle)
        #expect(controller.images.isEmpty)
        #expect(controller.preview == nil)
    }

    @Test func aPhoneWithDebuggingOffSaysSoAndWhatToDoAboutIt() async {
        let controller = controller(failing: .debuggingOff)

        await controller.takeScreenshot()

        #expect(controller.isPresented)
        #expect(controller.phase == .failed)
        #expect(controller.failure == ScreenCaptureController.Failure(ADBError.debuggingOff))
        #expect(controller.failure?.advice == .enableUSBDebugging)
        #expect(!controller.hasPicture)
    }

    @Test func aGuidedCaptureFollowsTheHandAndEndsByItself() async throws {
        let screen = SimulatedChatScreen(SimulatedConversation(bubbles: 14))
        let controller = controller(showing: screen)
        let capture = Task { await controller.captureScrollingScreenGuided() }
        #expect(await eventually(timeout: 60) { controller.phase == .scrolling })
        // The person scrolls by hand, then stops; the capture finishes a moment later by
        // itself. Paced like a thumb: a pull, then wait for the list to arrive.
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

        await capture.value
        scroller.cancel()

        #expect(controller.phase == .done)
        #expect(controller.isGuided)
        #expect(controller.hasPicture && controller.images.count == 1)
        #expect(controller.via == .builtIn(remembered: true))
    }

    @Test func aPhoneThatKeepsAskingIsReadWithTheAdbCommandAfterTwoTries() async {
        // The built-in stack is turned away twice — the phone keeps showing its Allow box and
        // never remembers the answer — and the third capture goes to the adb command, which
        // here answers with the same simulated phone.
        let screen = SimulatedChatScreen()
        let memory = HeadMemory()
        let asks = Tally()
        let source = ScreenSource(
            log: log,
            memory: memory,
            builtin: { _, _ in
                _ = asks.next()
                throw ADBError.authorizationPending
            },
            adb: { _, _, _ in
                let phone = SimulatedAdbd(display: screen, keys: ADBKeyStore(fileURL: folder.appendingPathComponent("adbkey")))
                let session = try await ADBSession.open(transport: phone.makeTransport(), keys: ADBKeyStore(fileURL: folder.appendingPathComponent("adbkey")))
                return ADBOpenedScreen(session: session)
            }
        )
        let controller = ScreenCaptureController(source: source, log: log)

        await controller.takeScreenshot()
        #expect(controller.phase == .failed && asks.value == 1 && !memory.engaged)

        await controller.takeScreenshot()
        // Two asks in a row: enough to say the phone isn't going to remember, so the adb
        // command is remembered as the way to read it.
        #expect(controller.phase == .failed && asks.value == 2)
        #expect(memory.engaged)
        #expect(log.snapshot().contains { $0.message.contains("keeps asking to be allowed") })

        await controller.takeScreenshot()
        #expect(controller.phase == .done)
        #expect(controller.via == .adb(fellBack: true))
        #expect(controller.via?.caption != nil)
        // The built-in stack wasn't asked a third time.
        #expect(asks.value == 2)
    }

    @Test func savingWritesThePictureUnderTheNameChosen() async throws {
        let controller = controller(showing: SimulatedChatScreen())
        await controller.takeScreenshot()
        let url = folder.appendingPathComponent("shot.png")

        try controller.save(as: url)

        #expect(controller.savedTo == [url])
        let data = try Data(contentsOf: url)
        let frame = try ScreenFrame(png: data)
        #expect(frame.width == 240 && frame.height == 520)
    }
}

/// A fallback state kept in the test's head, where nothing outlives the test and the user's
/// real defaults are never touched.
private final class HeadMemory: ScreenFallbackMemory, @unchecked Sendable {
    private let lock = NSLock()
    private var state = false

    var engaged: Bool {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    func engage() {
        lock.lock()
        state = true
        lock.unlock()
    }

    func clear() {
        lock.lock()
        state = false
        lock.unlock()
    }
}

/// A count kept across whatever thread asks, for a scripted opening that needs to know how
/// many times it has run.
private final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    @discardableResult
    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}
