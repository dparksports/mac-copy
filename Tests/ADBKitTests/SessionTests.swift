import CoreGraphics
import Foundation
import ImageIO
import MTPKit
import os
import Testing
@testable import ADBKit

/// The handshake and the two commands, against a phone that behaves the way adbd does.
@Suite struct SessionTests {
    private let log = DiagnosticsLog(echoToStderr: false)
    private static let screencap = "exec:screencap -p"

    private func temporaryKeys() -> (keys: ADBKeyStore, directory: URL) {
        let directory = makeTemporaryDirectory()
        return (ADBKeyStore(fileURL: directory.appendingPathComponent("adbkey")), directory)
    }

    // MARK: Handshake

    @Test func aPhoneThatKnowsThisMacIsAskedNothing() async throws {
        let (keys, directory) = temporaryKeys()
        defer { try? FileManager.default.removeItem(at: directory) }
        let phone = FakeAdbd(authorization: .knowsThisMac(keys))
        let stages = StageRecorder()

        let session = try await ADBSession.open(transport: phone.transport, keys: keys, log: log, progress: stages.record)

        // One challenge, one signature, connected: the signature was accepted as this Mac's.
        #expect(stages.stages == [.connecting])
        #expect(phone.tokensSent == 1)
        #expect(phone.publicKeys.isEmpty)
        // The log says the phone remembered: the proof a phone persists the "Always allow" tap.
        #expect(log.snapshot().contains { $0.message.contains("the phone remembered this Mac") })
        let ready = await session.isReady
        #expect(ready)
        await session.close()
    }

    @Test func aPhoneThatDoesnTKnowThisMacIsShownTheKeyAndThenSaysYes() async throws {
        let (keys, directory) = temporaryKeys()
        defer { try? FileManager.default.removeItem(at: directory) }
        let phone = FakeAdbd(authorization: .asks(allow: true))
        let stages = StageRecorder()

        let session = try await ADBSession.open(transport: phone.transport, keys: keys, log: log, progress: stages.record)

        #expect(stages.stages == [.connecting, .waitingForAuthorization, .allowedAfterAsking])
        #expect(phone.tokensSent == 2)
        #expect(phone.publicKeys.count == 1)
        #expect(phone.publicKeys.first?.hasSuffix(" MacCopy") == true)
        // The log offers the key with the fingerprint the phone's box shows, and says the box
        // was answered in the end.
        let lines = log.snapshot()
        let fingerprint = try keys.fingerprint()
        #expect(lines.contains { $0.message.contains("Offered this Mac's key") && $0.message.contains(fingerprint) })
        #expect(lines.contains { $0.message.contains("Allow box was answered") })
        await session.close()
    }

    @Test func aDeniedDialogIsSilenceWhichRunsOutAsAuthorizationPending() async throws {
        let (keys, directory) = temporaryKeys()
        defer { try? FileManager.default.removeItem(at: directory) }
        // Deny isn't a message: the phone just never answers, so all the Mac can do is wait.
        let phone = FakeAdbd(authorization: .asks(allow: false))

        await #expect(throws: ADBError.authorizationPending) {
            try await ADBSession.open(transport: phone.transport, keys: keys, log: log, authorizationTimeout: 2)
        }
        #expect(phone.publicKeys.count == 1)
    }

    @Test func aPhoneThatNeverAnswersTheHelloIsNotReady() async throws {
        let (keys, directory) = temporaryKeys()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cable = ScriptedTransport(quietDelay: 0.02)

        await #expect(throws: ADBError.notReady) {
            try await ADBSession.open(transport: cable, keys: keys, log: log, authorizationTimeout: 0.1)
        }
    }

    @Test func somethingThatIsntADBIsMalformed() async throws {
        let (keys, directory) = temporaryKeys()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cable = ScriptedTransport(Data("hello there, this is not adb".utf8))

        await #expect(throws: ADBError.malformedResponse("the phone sent something that isn't ADB")) {
            try await ADBSession.open(transport: cable, keys: keys, log: log, authorizationTimeout: 2)
        }
    }

    @Test func aDeviceWithoutTheDebugInterfaceIsRejectedBeforeAnythingIsOpened() async throws {
        let (keys, directory) = temporaryKeys()
        defer { try? FileManager.default.removeItem(at: directory) }
        let opened = OpenedFlag()
        let opening = ADBSession.Opening(transport: { _ in
            opened.set()
            throw ADBTransportError.busy
        })

        await #expect(throws: ADBError.debuggingOff) {
            try await ADBSession.open(device: .pretendKey(), opening: opening, keys: keys, log: log)
        }
        #expect(!opened.isSet)
    }

    @Test func aDebugInterfaceHeldByAnotherAppIsReportedAsBusy() async throws {
        let (keys, directory) = temporaryKeys()
        defer { try? FileManager.default.removeItem(at: directory) }
        let opening = ADBSession.Opening(transport: { _ in throw ADBTransportError.busy })

        await #expect(throws: ADBError.busy(who: nil)) {
            try await ADBSession.open(device: .pretendPhone(), opening: opening, keys: keys, log: log)
        }
    }

    // MARK: Commands

    @Test func screencapRunsTheOneFixedCommandAndReadsTheSize() async throws {
        let (keys, directory) = temporaryKeys()
        defer { try? FileManager.default.removeItem(at: directory) }
        let phone = FakeAdbd(authorization: .knowsThisMac(keys))
        let png = tinyPNG(width: 108, height: 240)
        // A real screenshot arrives as many messages; two will do to show they're joined.
        phone.replies(to: Self.screencap, with: [png.prefix(900), png.dropFirst(900)])
        let session = try await ADBSession.open(transport: phone.transport, keys: keys, log: log)

        let image = try await session.screencap()

        #expect(phone.opened == [Self.screencap])
        #expect(image.png == png)
        #expect(image.width == 108)
        #expect(image.height == 240)
        await session.close()
    }

    @Test func aCommandThatIsSlowToAnswerIsWaitedFor() async throws {
        let (keys, directory) = temporaryKeys()
        defer { try? FileManager.default.removeItem(at: directory) }
        // The phone's first three reads come back empty, as a screencap that takes a while
        // to start does. Before, one quiet second was the whole of the wait.
        let phone = FakeAdbd(authorization: .knowsThisMac(keys), quietReads: 0)
        phone.replies(to: Self.screencap, with: [tinyPNG(width: 8, height: 8)])
        let session = try await ADBSession.open(transport: phone.transport, keys: keys, log: log)
        phone.beQuiet(forReads: 3)

        _ = try await session.screencap()

        #expect(phone.opened == [Self.screencap])
        await session.close()
    }

    @Test func aRefusedCommandIsReportedAsRefusedNotAsAnEmptyAnswer() async throws {
        let (keys, directory) = temporaryKeys()
        defer { try? FileManager.default.removeItem(at: directory) }
        let phone = FakeAdbd(authorization: .knowsThisMac(keys))
        phone.refuses(Self.screencap)
        let session = try await ADBSession.open(transport: phone.transport, keys: keys, log: log)

        await #expect(throws: ADBError.serviceRefused("")) {
            try await session.screencap()
        }
        // The connection itself is still good afterwards.
        let ready = await session.isReady
        #expect(ready)
        await session.close()
    }

    @Test func outputThatIsntAnImageSaysWhatThePhoneSaid() async throws {
        let (keys, directory) = temporaryKeys()
        defer { try? FileManager.default.removeItem(at: directory) }
        let phone = FakeAdbd(authorization: .knowsThisMac(keys))
        phone.replies(to: Self.screencap, with: [Data("sh: screencap: not found\n".utf8)])
        let session = try await ADBSession.open(transport: phone.transport, keys: keys, log: log)

        await #expect(throws: ADBError.undecodableCapture("sh: screencap: not found")) {
            try await session.screencap()
        }
        await session.close()
    }

    @Test func aSwipeIsOnlyEverWholeNumbers() async throws {
        let (keys, directory) = temporaryKeys()
        defer { try? FileManager.default.removeItem(at: directory) }
        let phone = FakeAdbd(authorization: .knowsThisMac(keys))
        let session = try await ADBSession.open(transport: phone.transport, keys: keys, log: log)

        try await session.swipe(x1: 540, y1: 600, x2: 540, y2: 1800, millis: 900)
        try await session.swipe(x1: -5, y1: 600, x2: 540, y2: 1800, millis: 123_456)

        #expect(phone.opened == ["exec:input swipe 540 600 540 1800 900", "exec:input swipe 0 600 540 1800 99999"])
        await session.close()
    }

    @Test func closingWhileACommandIsWaitingDoesnTSitOutItsTimeout() async throws {
        let (keys, directory) = temporaryKeys()
        defer { try? FileManager.default.removeItem(at: directory) }
        let phone = FakeAdbd(authorization: .knowsThisMac(keys))
        phone.stalls(on: Self.screencap)
        let session = try await ADBSession.open(transport: phone.transport, keys: keys, log: log)
        let capture = Task { try await session.screencap() }
        _ = await waitUntil { phone.opened == [Self.screencap] }

        let closingTime = Date()
        await session.close()
        #expect(Date().timeIntervalSince(closingTime) < 1)

        await #expect(throws: (any Error).self) { try await capture.value }
        let ready = await session.isReady
        #expect(!ready)
    }

    @Test func cancellingTheTaskStopsTheCommand() async throws {
        let (keys, directory) = temporaryKeys()
        defer { try? FileManager.default.removeItem(at: directory) }
        let phone = FakeAdbd(authorization: .knowsThisMac(keys))
        phone.stalls(on: Self.screencap)
        let session = try await ADBSession.open(transport: phone.transport, keys: keys, log: log)
        let capture = Task { try await session.screencap() }
        _ = await waitUntil { phone.opened == [Self.screencap] }

        capture.cancel()
        await #expect(throws: ADBError.cancelled) { try await capture.value }
        await session.close()
    }

    @Test func aDroppedPhoneEndsTheSession() async throws {
        let (keys, directory) = temporaryKeys()
        defer { try? FileManager.default.removeItem(at: directory) }
        let phone = FakeAdbd(authorization: .knowsThisMac(keys))
        phone.dies(on: Self.screencap)
        let session = try await ADBSession.open(transport: phone.transport, keys: keys, log: log)

        await #expect(throws: ADBError.transport("The phone was disconnected.")) {
            try await session.screencap()
        }
        let ready = await session.isReady
        #expect(!ready)
    }

    @Test func afterACloseEveryCommandSaysTheConnectionIsGone() async throws {
        let (keys, directory) = temporaryKeys()
        defer { try? FileManager.default.removeItem(at: directory) }
        let phone = FakeAdbd(authorization: .knowsThisMac(keys))
        let session = try await ADBSession.open(transport: phone.transport, keys: keys, log: log)
        await session.close()

        await #expect(throws: ADBError.notConnected) { try await session.screencap() }
    }
}

/// Whether a test's opening closure was reached, from whatever thread it ran on.
final class OpenedFlag: @unchecked Sendable {
    private let flag = OSAllocatedUnfairLock(initialState: false)
    var isSet: Bool { flag.withLock { $0 } }
    func set() { flag.withLock { $0 = true } }
}

/// A PNG of the given size, with something in it so it isn't all one colour.
func tinyPNG(width: Int, height: Int) -> Data {
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    for offset in stride(from: 0, to: pixels.count, by: 4) {
        pixels[offset] = UInt8(offset % 251)
        pixels[offset + 1] = UInt8((offset / width) % 253)
        pixels[offset + 2] = UInt8((offset / 7) % 247)
    }
    let provider = CGDataProvider(data: Data(pixels) as CFData)!
    let image = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    )!
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}
