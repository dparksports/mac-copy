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
        let opening: ScreenCaptureController.Opening = { _ in
            let keys = ADBKeyStore(fileURL: keyFile)
            let phone = SimulatedAdbd(display: screen, keys: keys)
            return try await ADBSession.open(transport: phone.makeTransport(), keys: keys)
        }
        return ScreenCaptureController(opening: opening, log: log)
    }

    /// A controller whose phone can't be reached, failing with `error`.
    private func controller(failing error: ADBError) -> ScreenCaptureController {
        ScreenCaptureController(opening: { _ in throw error }, log: log)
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
    }

    @Test func aScrollingCaptureRunsBackToTheStartAndStopsByItself() async {
        let controller = controller(showing: SimulatedChatScreen(SimulatedConversation(bubbles: 14)))

        await controller.captureScrollingScreen()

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

