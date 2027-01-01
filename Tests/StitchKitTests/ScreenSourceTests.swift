import Foundation
import MTPKit
import Testing

import ADBKit
import StitchKit

/// Choosing between MacCopy's own stack and the adb command: what the settings say, what the
/// phone has made necessary, and how many Allow boxes it takes to say so.
@Suite struct ScreenSourceTests {
    private let log = DiagnosticsLog(echoToStderr: false)

    @Test func twoAsksInARowHandThePhoneToTheAdbCommand() async throws {
        let memory = HeadMemory()
        let asks = Tally()
        let adbRuns = Tally()
        let source = ScreenSource(
            log: log,
            memory: memory,
            builtin: { _, _ in
                _ = asks.next()
                throw ADBError.authorizationPending
            },
            adb: { _, _, _ in
                _ = adbRuns.next()
                return AnsweredScreen()
            }
        )

        // The first ask is a person who walked away; the second says the phone isn't going to
        // remember, so the adb command is remembered as the way to read it.
        await #expect(throws: ADBError.authorizationPending) { try await source.openScreen(progress: { _ in }) }
        #expect(!memory.engaged && adbRuns.value == 0)
        await #expect(throws: ADBError.authorizationPending) { try await source.openScreen(progress: { _ in }) }
        #expect(memory.engaged)
        #expect(log.snapshot().contains { $0.message.contains("keeps asking to be allowed") })

        let (opened, via) = try await source.openScreen(progress: { _ in })
        #expect(via == .adb(fellBack: true))
        #expect(adbRuns.value == 1 && asks.value == 2)
        await opened.close()
    }

    @Test func aPhoneThatAsksEveryTimeHandsThePhoneToTheAdbCommandEvenWhenItSaysYes() async throws {
        let memory = HeadMemory()
        let asks = Tally()
        let adbRuns = Tally()
        let source = ScreenSource(
            log: log,
            memory: memory,
            builtin: { progress, _ in
                _ = asks.next()
                // The box was shown and answered, every time: the capture works, but the
                // phone never remembers this Mac by itself.
                progress(.waitingForAuthorization)
                progress(.allowedAfterAsking)
                return AnsweredScreen()
            },
            adb: { _, _, _ in
                _ = adbRuns.next()
                return AnsweredScreen()
            }
        )

        // Two captures that each needed the Allow box: both work, and that's exactly the
        // trouble with a phone that keeps forgetting, so the adb command is remembered as
        // the way to read it.
        let first = try await source.openScreen(progress: { _ in })
        #expect(first.via == .builtIn(remembered: false))
        #expect(!memory.engaged)
        _ = try await source.openScreen(progress: { _ in })
        #expect(memory.engaged)
        #expect(log.snapshot().contains { $0.message.contains("keeps asking to be allowed") })

        let third = try await source.openScreen(progress: { _ in })
        #expect(third.via == .adb(fellBack: true))
        #expect(adbRuns.value == 1 && asks.value == 2)
        await third.opened.close()
        await first.opened.close()
    }

    @Test func aPhoneThatRemembersByItselfIsNotCountedAgainstIt() async throws {
        let memory = HeadMemory()
        let asks = Tally()
        let source = ScreenSource(
            log: log,
            memory: memory,
            builtin: { progress, _ in
                // Asks on odd turns, remembers on even ones.
                if asks.next() % 2 == 1 { progress(.allowedAfterAsking) }
                return AnsweredScreen()
            },
            adb: { _, _, _ in AnsweredScreen() }
        )

        for _ in 0..<4 {
            let opened = try await source.openScreen(progress: { _ in })
            await opened.opened.close()
        }

        // An ask followed by a remembered connection, twice over: never two asks in a row.
        #expect(!memory.engaged)
    }

    @Test func aCaptureThatWorksPutsTheCountBackToNothing() async throws {
        let memory = HeadMemory()
        let asks = Tally()
        let adbRuns = Tally()
        let source = ScreenSource(
            log: log,
            memory: memory,
            builtin: { _, _ in
                // Asks on odd turns, works on even ones.
                if asks.next() % 2 == 1 { throw ADBError.authorizationPending }
                return AnsweredScreen()
            },
            adb: { _, _, _ in
                _ = adbRuns.next()
                return AnsweredScreen()
            }
        )

        for _ in 0..<3 {
            _ = try? await source.openScreen(progress: { _ in })
            _ = try? await source.openScreen(progress: { _ in })
        }

        // One ask at a time, each followed by a capture that works: never two in a row.
        #expect(asks.value == 6)
        #expect(!memory.engaged && adbRuns.value == 0)
    }

    @Test func aPhoneThatSaysNoIsNotCountedAgainstIt() async throws {
        let memory = HeadMemory()
        let source = ScreenSource(
            log: log,
            memory: memory,
            builtin: { _, _ in throw ADBError.authorizationRefused },
            adb: { _, _, _ in AnsweredScreen() }
        )

        // A refused connection is a choice at the phone, not a phone that keeps forgetting.
        for _ in 0..<3 {
            await #expect(throws: ADBError.authorizationRefused) { try await source.openScreen(progress: { _ in }) }
        }
        #expect(!memory.engaged)
    }

    @Test func theBuiltInStackChosenStaysTheBuiltInStack() async throws {
        let memory = HeadMemory()
        let adbRuns = Tally()
        let source = ScreenSource(
            log: log,
            backend: { .builtIn },
            memory: memory,
            builtin: { _, _ in throw ADBError.authorizationPending },
            adb: { _, _, _ in
                _ = adbRuns.next()
                return AnsweredScreen()
            }
        )

        for _ in 0..<3 {
            await #expect(throws: ADBError.authorizationPending) { try await source.openScreen(progress: { _ in }) }
        }
        #expect(!memory.engaged && adbRuns.value == 0)
    }

    @Test func theAdbCommandChosenGoesStraightToIt() async throws {
        let asks = Tally()
        let source = ScreenSource(
            log: log,
            backend: { .adb },
            memory: HeadMemory(),
            builtin: { _, _ in
                _ = asks.next()
                return AnsweredScreen()
            },
            adb: { _, _, _ in AnsweredScreen() }
        )

        let (opened, via) = try await source.openScreen(progress: { _ in })

        #expect(via == .adb(fellBack: false))
        #expect(via.caption == "Read with the adb command")
        #expect(asks.value == 0)
        await opened.close()
    }

    @Test func anEngagedFallbackWithNoAdbToFallBackOnForgetsItself() async throws {
        let memory = HeadMemory()
        memory.engage()
        let asks = Tally()
        let source = ScreenSource(
            log: log,
            memory: memory,
            builtin: { _, _ in
                _ = asks.next()
                return AnsweredScreen()
            },
            adb: { _, _, _ in throw ScreenAccessError(headline: "MacCopy couldn't find the adb command.", advice: nil) }
        )

        let (opened, via) = try await source.openScreen(progress: { _ in })

        // The adb command was there once; now it isn't. The fallback is forgotten and MacCopy's
        // own stack does the reading rather than fail for want of a program.
        #expect(via == .builtIn(remembered: true))
        #expect(asks.value == 1 && !memory.engaged)
        await opened.close()
    }
}

/// An opened screen that stands for whichever stack the test wants to have answered.
private struct AnsweredScreen: OpenedScreen {
    var screen: any ScrollingScreen { BlankScreen() }
    var phoneDescription: String? { nil }
    func close() async {}
}

/// A fallback state kept in the test's head, where nothing outlives the test.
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
