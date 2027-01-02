import CoreGraphics
import Foundation

/// What a scrolling capture asks of a screen: a picture of it now, and a finger dragged
/// across it. The phone is one; a simulated conversation is another.
public protocol ScrollingScreen: Sendable {
    func capture() async throws -> ScreenFrame
    func swipe(x1: Int, y1: Int, x2: Int, y2: Int, millis: Int) async throws
    /// Optional Android keyevent (`KEYCODE_MOVE_HOME` = 122, `KEYCODE_PAGE_UP` = 92).
    /// Returns `true` when the screen supports keyevents.
    func pressKey(_ code: Int) async throws -> Bool
    /// Optional pointer-based mouse wheel scroll at `(x, y)` along `AXIS_VSCROLL`.
    /// Positive `vscroll` scrolls up toward the beginning; negative scrolls down toward the end.
    /// Returns `true` when the screen supports mouse wheel scrolling.
    func mouseScroll(x: Int, y: Int, vscroll: Int) async throws -> Bool
}

public extension ScrollingScreen {
    func pressKey(_ code: Int) async throws -> Bool { false }
    func mouseScroll(x: Int, y: Int, vscroll: Int) async throws -> Bool { false }
}

/// Why a capture ended before the screen's start. What was captured to that point is kept: a
/// `ScrollCapture.Capture` comes with this and its picture both.
public enum CaptureEnding: Error, LocalizedError, Sendable, Equatable {
    /// Something else took over the phone's screen: a call, a message, another app. It was
    /// left alone from then on.
    case screenChanged
    /// The app on the screen stopped allowing screenshots partway through.
    case screenWentBlack
    /// The screen moved further between two looks than could be followed, so anything from
    /// there on would have a piece missing.
    case lostTrack
    /// More swipes or more time than a capture is allowed: the screen never stopped having
    /// more to show.
    case limitReached

    /// Why, as one sentence.
    public var message: String {
        switch self {
        case .screenChanged:
            return "Something else came up on the phone's screen, so capturing stopped before it swiped anything else."
        case .screenWentBlack:
            return "The app on the phone stopped allowing screenshots partway through, so capturing stopped there."
        case .lostTrack:
            return "The screen moved too fast to follow, so capturing stopped rather than leave a piece out."
        case .limitReached:
            return "The screen kept having more to show for longer than a capture goes on for, so it stopped there."
        }
    }

    public var errorDescription: String? { message }
}

/// Captures a whole scrolling conversation without anyone touching the phone: it swipes
/// toward the older messages, watches until the screen has stopped moving, and swipes again,
/// until two swipes in a row move nothing.
///
/// Swiping is the one thing MacCopy ever does to a phone beyond reading the screen, so it's
/// kept on a short lead: a drag starts in the middle of the screen, well clear of the edges
/// that trigger system gestures; nothing is swiped once anything else has taken the screen
/// over, such as a call or a notification; and it stops the moment the person says so.
public enum ScrollCapture {
    public struct Options: Sendable {
        /// Give up after this many swipes, or this long, whichever comes first.
        public var maxSwipes = 400
        public var maxSeconds: TimeInterval = 600
        /// How long one drag takes. Slow enough that Android doesn't fling past the stitcher's
        /// safe overlap window.
        public var swipeMillis = 1100
        /// How long to watch the screen after a swipe before giving up on its frames coming
        /// to look alike. Only for screens that never stop changing, such as one with a video
        /// playing in it: normally two frames the same end the watch long before.
        public var settleSeconds: TimeInterval = 20
        /// Guided mode only: how long the screen may sit still before the capture decides
        /// the person has stopped scrolling and is done.
        public var stillSeconds: TimeInterval = 2.5
        /// When true, rewinds to the top (beginning) of the conversation inside the safe
        /// middle zone before capturing top-to-bottom via upward pushes, so chats opened
        /// in the middle or at the bottom still capture every bubble from the start.
        public var startFromBeginning = false
        /// Safety cap on downward rewind swipes when `startFromBeginning` is enabled.
        public var maxRewindSwipes = 25

        public init() {}
    }

    /// How far along a capture is. `preview` is the part of the picture still being worked on.
    /// In guided mode, `hint` says what the person scrolling could do differently.
    public struct Progress: @unchecked Sendable {
        public let swipes: Int
        public let screens: Double
        public let preview: CGImage?
        public let hint: String?

        public init(swipes: Int, screens: Double, preview: CGImage?, hint: String? = nil) {
            self.swipes = swipes
            self.screens = screens
            self.preview = preview
            self.hint = hint
        }
    }

    /// What a capture came to: the picture, oldest part first, why it ended before the
    /// screen's start if it did, and what the person could do differently where there's
    /// something to say.
    public struct Capture: Sendable {
        public let images: [CapturedImage]
        public let ending: CaptureEnding?
        public let hint: String?

        public init(images: [CapturedImage], ending: CaptureEnding? = nil, hint: String? = nil) {
            self.images = images
            self.ending = ending
            self.hint = hint
        }
    }

    /// One screenshot. The all-black picture an app that forbids screenshots produces is
    /// reported as that, not handed over as an image.
    public static func screenshot(of screen: any ScrollingScreen) async throws -> CapturedImage {
        let frame = try await screen.capture()
        if frame.isBlank { throw StitchError.blank }
        return CapturedImage(png: frame.png(), width: frame.width, height: frame.height)
    }

    /// What the result says when no swipe moved the screen at all. Both things that can
    /// mean are true at once — a conversation that fits one screen, or a layout MacCopy's
    /// swiping can't reach — so it's said as the one that's worth doing something about,
    /// if there was anything more to have.
    public static let neverMovedHint = "If there was more to scroll, the screen never moved with MacCopy's swiping: some layouts, like a chat in a half-screen window, don't answer them. Open the chat full-screen, or use the guided capture and scroll it yourself."

    /// Captures from what's on the screen now back to its start, swiping and watching until
    /// two swipes in a row move nothing. Throws only when there's nothing to show for it; from
    /// then on, whatever stopped the capture comes back with what it had captured.
    ///
    /// Before the capture believes a screen has nothing that scrolls, the first frame's own
    /// layout — its bars, its seams between panes — is what the first swipes follow: each
    /// stretch that could be the scrolling part gets one, low inside it, bottom one first.
    /// The moment one of them moves something, the measured band of the rows that moved is
    /// what every swipe after that follows, and the guesses are done with.
    ///
    /// Most chats scroll toward their start with a downward pull. Some windows — a chat in
    /// a half-screen window over a page, say — scroll the other way, pushed up. If nothing
    /// anywhere moved under the downward swipes, or the screen kept moving the wrong way,
    /// the capture starts over mirrored: every frame it reads and every drag it sends is
    /// flipped top-to-bottom, so a window that rolls up is an ordinary chat to the stitcher,
    /// and the finished picture comes back flipped oldest-first.
    public static func run(
        screen: any ScrollingScreen,
        options: Options = Options(),
        shouldStop: @Sendable () -> Bool = { false },
        onProgress: @Sendable (Progress) -> Void = { _ in }
    ) async throws -> Capture {
        var swipes = 0
        if options.startFromBeginning {
            let rewind = try await rewindToBeginning(screen, options: options, shouldStop: shouldStop)
            swipes = rewind.swipes
            if shouldStop() {
                return Capture(images: [CapturedImage(png: rewind.topFrame.png(), width: rewind.topFrame.width, height: rewind.topFrame.height)])
            }
            if let vscrollCapture = try await captureDownWithVScroll(
                screen, topFrame: rewind.topFrame, region: rewind.region,
                swipesSoFar: swipes, options: options, shouldStop: shouldStop, onProgress: onProgress
            ) {
                return vscrollCapture
            }
            let mirror = MirroredScreen(wrapped: screen, height: rewind.topFrame.height)
            let flippedBand = (rewind.topFrame.height - rewind.region.bottom)..<(rewind.topFrame.height - rewind.region.top)
            let down = try await attempt(
                mirror, mirrored: true,
                initialBand: flippedBand,
                swipesSoFar: swipes, options: options, shouldStop: shouldStop, onProgress: onProgress
            )
            var flipped: [CapturedImage] = []
            for image in down.capture.images {
                let frame = try ScreenFrame(png: image.png)
                flipped.append(CapturedImage(png: frame.flipped().png(), width: frame.width, height: frame.height))
            }
            let hint: String? = down.outcome == .captured ? down.capture.hint : Self.neverMovedHint
            return Capture(images: flipped, ending: down.capture.ending, hint: hint)
        }
        let first = try await attempt(screen, mirrored: false, swipesSoFar: 0, options: options, shouldStop: shouldStop, onProgress: onProgress)
        swipes = first.swipesUsed
        switch first.outcome {
        case .captured:
            return first.capture
        case .neverMoved, .inverted:
            let seed = first.probedFrames.map { $0.flipped() }
            let seedBand = first.probedBand.map { (first.frameHeight - $0.upperBound)..<(first.frameHeight - $0.lowerBound) }
            let second = try await attempt(
                MirroredScreen(wrapped: screen, height: first.frameHeight), mirrored: true,
                initialFrames: seed, initialBand: seedBand, initialCalibration: first.calibration,
                swipesSoFar: swipes, options: options, shouldStop: shouldStop, onProgress: onProgress
            )
            switch second.outcome {
            case .captured:
                var flipped: [CapturedImage] = []
                for image in second.capture.images {
                    let frame = try ScreenFrame(png: image.png)
                    flipped.append(CapturedImage(png: frame.flipped().png(), width: frame.width, height: frame.height))
                }
                return Capture(images: flipped, ending: second.capture.ending, hint: second.capture.hint)
            case .neverMoved, .inverted:
                // Nothing moved either way. The picture stands; the one thing worth saying
                // is that there may have been more that MacCopy's swiping couldn't reach.
                // A mirrored picture comes back flipped oldest-first, like any other.
                let keptIsMirrored = second.capture.images.count > first.capture.images.count
                var images = (keptIsMirrored ? second : first).capture.images
                if keptIsMirrored {
                    images = try images.map { image in
                        let frame = try ScreenFrame(png: image.png)
                        return CapturedImage(png: frame.flipped().png(), width: frame.width, height: frame.height)
                    }
                }
                let hint = Self.neverMovedHint
                return Capture(images: images, ending: nil, hint: hint)
            }
        }
    }

    /// One capture attempt, in one direction. `mirrored` says the screen given here is
    /// already the flipped view of the real one, so the pictures it builds come back that
    /// way too.
    private static func attempt(
        _ screen: any ScrollingScreen,
        mirrored: Bool,
        initialFrames: [ScreenFrame] = [],
        initialBand: Range<Int>? = nil,
        initialCalibration: ScrollCalibration = ScrollCalibration(),
        swipesSoFar: Int,
        options: Options,
        shouldStop: @Sendable () -> Bool,
        onProgress: @Sendable (Progress) -> Void
    ) async throws -> (capture: Capture, outcome: AttemptOutcome, swipesUsed: Int, screens: Double, frameHeight: Int, probedFrames: [ScreenFrame], probedBand: Range<Int>?, calibration: ScrollCalibration) {
        let started = Date()
        let first: ScreenFrame = if let seedFirst = initialFrames.first {
            seedFirst
        } else {
            try await screen.capture()
        }
        if first.isBlank { throw StitchError.blank }
        // Where the scrolling part probably is, as the one frame there is so far says: rows
        // that look like bars left out, panes split at their seams. Motion proves it; the
        // layout only aims, and after the first thing that moves, the stitcher's own
        // measurement is what the swipes follow instead.
        let layout = ScreenLayout(frame: first)
        let stitcher = ScrollStitcher(width: first.width, height: first.height)
        // The lowest stretch is where both the swiping and the comparing start: a pane
        // that shares the screen with the scrolling part must not out-weigh it row for
        // row, and the frames say better with the first pair that matches. (The layout
        // always offers at least one stretch — a frame with nothing to say still offers
        // itself whole.)
        let lowest = layout.regions.last!
        let activeRegion = initialBand.map { ScreenLayout.Region(top: $0.lowerBound, bottom: $0.upperBound) } ?? lowest
        stitcher.adopt(activeRegion.top..<activeRegion.bottom)
        _ = stitcher.add(first)
        for extra in initialFrames.dropFirst() {
            _ = stitcher.add(extra)
        }
        let fixedParts = FixedParts(baseline: first, ignoringTop: layout.topBarRows, ignoringBottom: layout.bottomBarRows)
        // The scrolling part gets narrower as the frames show which rows move, which would take
        // rows back off the count, so only the furthest count yet goes out.
        let furthest = Furthest()
        let report: @Sendable (Progress) -> Void = { progress in
            onProgress(Progress(swipes: swipesSoFar + progress.swipes, screens: furthest.atLeast(progress.screens), preview: progress.preview.flatMap { mirrored ? Self.flipped($0) ?? $0 : $0 }))
        }
        var swipes = 0
        var stillSwipes = 0
        var backward = 0
        var ending: CaptureEnding?
        // Discovery: the stretches of the first frame that could be scrolling, the lowest
        // first — the part of a screen a thumb actually scrolls is usually the lowest pane,
        // and a drag kept inside one is never cancelled at a window's edge.
        let candidateRegions = initialBand != nil ? [activeRegion] : layout.regions
        var nextRegion = candidateRegions.count - 1
        var triedTheBand = initialBand != nil || layout.regions.count > 1
        var moved = initialFrames.count > 1 && stitcher.position < 0
        var probedUpwardOffset: Int?
        var probedFrames: [ScreenFrame] = []
        var probedBand: Range<Int>?
        var calibration = initialCalibration

        // Start with a small upward push inside the lowest region: safe for half-opened chat
        // sheets (never pulls them closed) while measuring direction and offset when it moves.
        if !mirrored, initialFrames.isEmpty, !shouldStop(), swipes < options.maxSwipes {
            let probe = upwardProbeDrag(width: first.width, region: lowest)
            let probeDistance = abs(probe.start - probe.end)
            try await screen.swipe(x1: probe.x, y1: probe.start, x2: probe.x, y2: probe.end, millis: options.swipeMillis)
            swipes += 1
            ending = try await watch(
                screen, stitcher: stitcher, fixedParts: fixedParts, swipes: swipesSoFar + swipes,
                fixed: nil, options: options, shouldStop: shouldStop, onProgress: report
            )
            if ending == nil && !shouldStop() {
                if stitcher.position < 0 {
                    let settled = try await screen.capture()
                    if let trimmed = movingBand(between: first, and: settled, within: lowest.top..<lowest.bottom) {
                        stitcher.adopt(trimmed)
                    }
                    calibration.record(dragDistance: probeDistance, actualPixels: -stitcher.position)
                    moved = true
                } else if stitcher.position > 0 {
                    let settled = try await screen.capture()
                    let measured = movingBand(between: first, and: settled, within: lowest.top..<lowest.bottom)
                        ?? (stitcher.bandTop..<stitcher.bandBottom)
                    stitcher.adopt(measured)
                    calibration.record(dragDistance: probeDistance, actualPixels: stitcher.position)
                    probedUpwardOffset = stitcher.position
                    probedFrames = [first, settled]
                    probedBand = measured
                    // We already measured the scrolling band from the upward nudge; try one
                    // downward bandDrag strictly inside it rather than probing other regions.
                    nextRegion = -1
                    triedTheBand = true
                }
            }
        }

        while ending == nil && !shouldStop() {
            if swipes >= options.maxSwipes || Date().timeIntervalSince(started) >= options.maxSeconds {
                // Some screens never run out: a feed, or a list that keeps loading more.
                ending = .limitReached
                break
            }
            let position = stitcher.position
            let drag: (x: Int, start: Int, end: Int)
            if moved || probedUpwardOffset != nil {
                drag = bandDrag(for: stitcher, calibration: calibration)
            } else if nextRegion >= 0 {
                let region = candidateRegions[nextRegion]
                nextRegion -= 1
                // The stretch being tried is also where the frames are compared, until
                // they say which rows really scroll.
                stitcher.adopt(region.top..<region.bottom)
                drag = discoveryDrag(width: first.width, region: region)
            } else if !triedTheBand {
                // Nothing the first frame offered would scroll. The whole of the screen's
                // middle, where a chat with no seams to find is, gets its chance before
                // the capture believes the screen is at rest.
                triedTheBand = true
                stitcher.adopt(first.height / 10 ..< first.height * 9 / 10)
                drag = bandDrag(for: stitcher, calibration: calibration)
            } else {
                // Every guess has been swiped and none moved the screen: either the whole
                // conversation fits what was captured, or the swiping can't reach the part
                // that scrolls — or the window scrolls the other way, which whoever called
                // this tries next. The picture so far stands.
                stitcher.settle()
                return (Capture(images: stitcher.finish(), ending: nil), .neverMoved, swipesSoFar + swipes, furthest.atLeast(stitcher.screens), first.height, probedFrames, probedBand, calibration)
            }
            let dragDistance = abs(drag.end - drag.start)
            try await screen.swipe(x1: drag.x, y1: drag.start, x2: drag.x, y2: drag.end, millis: options.swipeMillis)
            swipes += 1
            // Takeovers are watched for only once the frames have shown which rows scroll,
            // and only outside the band with its own margins added: the strips where apps
            // pin things — a date under the title, a floating button — sit just inside the
            // scrolling part and flip as the screen goes past an end, and none of that is
            // the screen being taken over.
            ending = try await watch(
                screen, stitcher: stitcher, fixedParts: fixedParts, swipes: swipesSoFar + swipes,
                fixed: moved ? (stitcher.bandTop - stitcher.topMargin)..<(stitcher.bandBottom + stitcher.bottomMargin) : nil,
                options: options, shouldStop: shouldStop, onProgress: report
            )
            if ending != nil || shouldStop() { break }
            if stitcher.position < position && (probedUpwardOffset == nil || stitcher.position < 0) {
                // Something scrolled, toward the start: from here the measured band is what
                // every swipe follows, and its actual displacement calibrates the next drag.
                if !moved {
                    let settled = try await screen.capture()
                    if let trimmed = movingBand(between: first, and: settled, within: stitcher.bandTop..<stitcher.bandBottom) {
                        stitcher.adopt(trimmed)
                    }
                }
                calibration.record(dragDistance: dragDistance, actualPixels: position - stitcher.position)
                moved = true
                stillSwipes = 0
                backward = 0
            } else if stitcher.position > position, !moved {
                // The screen moved, but the wrong way: newer content came into view. Once
                // is a spring-back; without anything having advanced yet, a window that
                // rolls toward its start the other way — whoever called this tries the
                // mirror next.
                calibration.record(dragDistance: dragDistance, actualPixels: stitcher.position - position)
                backward += 1
                stillSwipes = 0
                if backward >= 2 || probedUpwardOffset != nil {
                    return (Capture(images: stitcher.finish(), ending: nil), .inverted, swipesSoFar + swipes, furthest.atLeast(stitcher.screens), first.height, probedFrames, probedBand, calibration)
                }
            } else {
                // A swipe that moved nothing: the top, or the earlier messages are still
                // loading, or a pane that doesn't scroll. In doubt, give them a moment
                // before deciding with a second swipe.
                if probedUpwardOffset != nil {
                    return (Capture(images: stitcher.finish(), ending: nil), .inverted, swipesSoFar + swipes, furthest.atLeast(stitcher.screens), first.height, probedFrames, probedBand, calibration)
                }
                stillSwipes += 1
                if moved, stillSwipes >= 2 {
                    // Nothing moved in two swipes of the measured part, so whatever is on
                    // the screen is at rest, whether its frames look alike or not.
                    stitcher.settle()
                    break
                }
                try await Task.sleep(for: .milliseconds(1500))
            }
        }
        // Here only endings and stillness break the loop: whatever stopped it said its last
        // word, and the capture is final either way.
        let capture = Capture(images: stitcher.finish(), ending: ending, hint: nil)
        return (capture, .captured, swipesSoFar + swipes, furthest.atLeast(stitcher.screens), first.height, probedFrames, probedBand, calibration)
    }

    private enum AttemptOutcome {
        case captured
        case neverMoved
        case inverted
    }

    /// A screen seen through a mirror: frames come back flipped top-to-bottom, and a drag
    /// sent down the mirror goes up the real screen. A window that rolls toward its start
    /// when pushed up is then an ordinary chat to the stitcher.
    private struct MirroredScreen: ScrollingScreen {
        let wrapped: any ScrollingScreen
        let height: Int

        func capture() async throws -> ScreenFrame {
            try await wrapped.capture().flipped()
        }

        func swipe(x1: Int, y1: Int, x2: Int, y2: Int, millis: Int) async throws {
            try await wrapped.swipe(x1: x1, y1: height - y1, x2: x2, y2: height - y2, millis: millis)
        }
    }

    /// A picture small enough to report, flipped top-to-bottom, as the mirrored attempt's
    /// live preview.
    private static func flipped(_ image: CGImage) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.translateBy(x: 0, y: CGFloat(image.height))
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    /// The person scrolls; MacCopy only watches. Nothing is ever sent to the phone but the
    /// screencap itself — no swipe, nothing tapped. Whoever is holding the phone scrolls
    /// their chat upward as they would anyway, and the capture finishes when they have
    /// scrolled somewhere and then left the screen alone for `stillSeconds`. Returns why
    /// the capture ended early, as `run` does, with what was captured kept either way.
    public static func watchOnly(
        screen: any ScrollingScreen,
        options: Options = Options(),
        shouldStop: @Sendable () -> Bool = { false },
        onProgress: @Sendable (Progress) -> Void = { _ in }
    ) async throws -> Capture {
        let started = Date()
        let first = try await screen.capture()
        if first.isBlank { throw StitchError.blank }
        // The first frame's bars are left out of what counts as the screen being taken
        // over: whatever a person is scrolling, a clock ticking or a notification landing
        // in a corner strip is never that.
        let layout = ScreenLayout(frame: first)
        let stitcher = ScrollStitcher(width: first.width, height: first.height)
        // The lowest stretch of the first frame is where the comparing starts, the way
        // the swiping sweep starts there: the frames say better with the first pair that
        // matches, and a pane sharing the screen must not out-weigh what scrolls.
        let lowest = layout.regions.last!
        stitcher.adopt(lowest.top..<lowest.bottom)
        _ = stitcher.add(first)
        let fixedParts = FixedParts(baseline: first, ignoringTop: layout.topBarRows, ignoringBottom: layout.bottomBarRows)
        let furthest = Furthest()
        // While frames are refused, the screen is moving faster than the capture can follow.
        // Said, not abandoned: the person can slow down, and scrolling back a little gives
        // the stitcher its bearings again, which clears the hint. A long stretch of refusal
        // without a single frame placed, though, is a conversation the capture can't join.
        var refusedInARow = 0
        // Which of the first frame's stretches the comparing is aimed at: a stretch that
        // never places isn't where the scrolling is, and no one has swiped anything to
        // have made it so.
        var nextRegion = layout.regions.count - 1
        var ending: CaptureEnding?
        // Whether anything has moved, which is when the frames have measured which rows
        // scroll and the rows around them can be watched for a takeover.
        var measured = false
        // The capture is over when the person has scrolled somewhere and then left the
        // screen alone. Before any scrolling, stillness only means they are just looking,
        // so it waits for the stop button or the limit instead.
        var hasMoved = false
        var lastChange = Date()
        var previous: ScreenFrame?

        while !shouldStop() {
            if Date().timeIntervalSince(started) >= options.maxSeconds {
                // Some screens never run out, however fast someone scrolls.
                ending = .limitReached
                break
            }
            let wasAt = stitcher.position
            let frame = try await screen.capture()
            if frame.isBlank { ending = .screenWentBlack; break }
            // Takeovers are watched for only once the frames have shown which rows scroll,
            // and only outside the band with its own margins added: the strips where apps
            // pin things — a date under the title, a floating button — flip as the screen
            // goes past an end, and none of that is the screen being taken over.
            if measured,
               fixedParts.changed(in: frame, band: (stitcher.bandTop - stitcher.topMargin)..<(stitcher.bandBottom + stitcher.bottomMargin)) {
                ending = .screenChanged
                break
            }
            let outcome = stitcher.add(frame)
            switch outcome {
            case .rejected:
                refusedInARow += 1
                if refusedInARow >= Self.framesBeforeLostTrack { ending = .lostTrack }
                // A stretch that keeps refusing to match isn't where the scrolling is.
                // The next of the first frame's stretches is aimed at instead, a few
                // refusals apart, the way the swiping sweep walks them.
                if refusedInARow == Self.framesBeforeHint
                    || (refusedInARow > Self.framesBeforeHint && refusedInARow % (4 * Self.framesBeforeHint) == 0) {
                    if layout.regions.count > 1 {
                        nextRegion = (nextRegion - 1 + layout.regions.count) % layout.regions.count
                        let region = layout.regions[nextRegion]
                        stitcher.adopt(region.top..<region.bottom)
                    }
                }
            case .advanced:
                refusedInARow = 0
                measured = true
            case .placed, .backward, .unchanged:
                refusedInARow = 0
            }
            if stitcher.position != wasAt || !samePicture(previous ?? frame, frame, band: stitcher.bandTop..<stitcher.bandBottom) {
                hasMoved = hasMoved || stitcher.position != wasAt
                lastChange = Date()
            }
            previous = frame
            let hint: String? = refusedInARow >= Self.framesBeforeHint ? Self.tooFastHint : nil
            onProgress(Progress(swipes: 0, screens: furthest.atLeast(stitcher.screens), preview: stitcher.preview(maxHeight: 320), hint: hint))
            if ending != nil { break }
            if hasMoved, Date().timeIntervalSince(lastChange) >= options.stillSeconds {
                // The person has stopped: whatever is on the screen is at rest.
                stitcher.settle()
                break
            }
        }
        return Capture(images: stitcher.finish(), ending: ending)
    }

    // MARK: Guided mode

    /// How many refused frames before the person scrolling is told they're going too fast.
    private static let framesBeforeHint = 3
    /// How many refused frames in a row before the capture gives up following: long enough
    /// that scrolling back a little — which re-syncs the stitcher and clears the count —
    /// has had its chance first.
    private static let framesBeforeLostTrack = 20
    /// What the progress says while frames are being refused.
    public static let tooFastHint = "The screen is moving faster than the capture can follow. Scroll a little slower, or scroll back a little."

    /// Tracks this session's measured scroll gain (`actualPixelsMoved / dragPixelsSent`)
    /// so `bandDrag` adapts to each phone and app's fling physics instead of overshooting
    /// `longestSafeStep`.
    private struct ScrollCalibration {
        var gain: Double = 1.25
        var hasMeasured = false

        mutating func record(dragDistance: Int, actualPixels: Int) {
            guard dragDistance > 0, actualPixels >= 16 else { return }
            let observed = max(0.5, min(6.0, Double(actualPixels) / Double(dragDistance)))
            if hasMeasured {
                gain = gain * 0.7 + observed * 0.3
            } else {
                gain = observed
                hasMeasured = true
            }
        }

        func dragDistance(longestSafeStep: Int, room: Int) -> Int {
            let targetDelta = Double(longestSafeStep) * 0.65
            let calibrated = Int((targetDelta / gain).rounded())
            // Stay above Android's touchSlop so a short calibrated drag never registers as a tap.
            let minimum = min(room, 48)
            return max(minimum, min(calibrated, room))
        }
    }

    /// The finger's path once the scrolling part is known: a calibrated drag down the
    /// scrolling band targeting ~65% of `longestSafeStep` using this session's measured
    /// scroll gain, inset from both ends so sticky headers and bottom composer bars are
    /// never touched.
    private static func bandDrag(for stitcher: ScrollStitcher, calibration: ScrollCalibration) -> (x: Int, start: Int, end: Int) {
        let inset = max(20, stitcher.bandHeight / 8)
        let start = stitcher.bandTop + inset
        let room = max(40, stitcher.bandBottom - start - inset)
        let distance = calibration.dragDistance(longestSafeStep: stitcher.longestSafeStep, room: room)
        return (stitcher.width / 2, start, start + distance)
    }

    /// A gentle upward push inside the middle 60% safe zone of the lowest region before any
    /// downward pull: avoids top close-headers and bottom composer bars on half-opened chat
    /// sheets while measuring direction, scrolling band, and pixel offset.
    private static func upwardProbeDrag(width: Int, region: ScreenLayout.Region) -> (x: Int, start: Int, end: Int) {
        let inset = max(16, region.height / 5)
        let safeTop = region.top + inset
        let safeBottom = region.bottom - inset
        let safeHeight = max(48, safeBottom - safeTop)
        let distance = max(48, min(safeHeight / 2, 84))
        return (width / 2, safeBottom, max(safeTop, safeBottom - distance))
    }

    /// The finger's path while the scrolling part is still being guessed: strictly inside the
    /// middle 60% safe zone of one of the first frame's stretches, clear of same-background
    /// sheet headers and bottom composer bars.
    private static func discoveryDrag(width: Int, region: ScreenLayout.Region) -> (x: Int, start: Int, end: Int) {
        let inset = max(16, region.height / 5)
        let safeTop = region.top + inset
        let safeBottom = region.bottom - inset
        let safeHeight = max(48, safeBottom - safeTop)
        let distance = max(48, min(safeHeight * 2 / 3, region.height / 4))
        return (width / 2, max(safeTop, safeBottom - distance), safeBottom)
    }

    /// Rewinds a conversation to its top (beginning). Prefers Android keyevents
    /// (`KEYCODE_MOVE_HOME` = 122, then `KEYCODE_PAGE_UP` = 92) so `BottomSheetBehavior`
    /// never receives a downward touch drag on the top page and closes the sheet; falls back
    /// to safe-zone downward pulls only when keyevents do not scroll the screen.
    private static func rewindToBeginning(
        _ screen: any ScrollingScreen,
        options: Options,
        shouldStop: @Sendable () -> Bool
    ) async throws -> (topFrame: ScreenFrame, region: ScreenLayout.Region, swipes: Int) {
        var current = try await screen.capture()
        if current.isBlank { throw StitchError.blank }
        let layout = ScreenLayout(frame: current)
        let lowest = layout.regions.last!
        let inset = max(16, lowest.height / 5)
        let safeTop = lowest.top + inset
        let safeBottom = lowest.bottom - inset
        let safeBand = safeTop..<safeBottom
        let x = current.width / 2
        var swipes = 0

        func settle() async throws -> ScreenFrame {
            var previous = try await screen.capture()
            if previous.isBlank { throw StitchError.blank }
            let deadline = Date().addingTimeInterval(min(options.settleSeconds, 5))
            var sameInARow = 0
            while sameInARow < 2 && Date() < deadline && !shouldStop() {
                let next = try await screen.capture()
                if next.isBlank { throw StitchError.blank }
                sameInARow = samePicture(previous, next, band: safeBand) ? sameInARow + 1 : 0
                previous = next
            }
            return previous
        }

        // 1. Try pointer-based mouse wheel VSCROLL (+50 = scroll UP toward beginning):
        //    no keyboard focus required and no touch drag, so BottomSheetBehavior never closes.
        var scrolledUp = false
        let safeMidY = (safeTop + safeBottom) / 2
        while swipes < options.maxRewindSwipes && !shouldStop() {
            guard try await screen.mouseScroll(x: x, y: safeMidY, vscroll: 50) else { break }
            let afterScroll = try await settle()
            if samePicture(current, afterScroll, band: safeBand) {
                if scrolledUp {
                    return (afterScroll, lowest, swipes)
                }
                break
            }
            scrolledUp = true
            current = afterScroll
            swipes += 1
        }
        if scrolledUp {
            return (current, lowest, swipes)
        }

        // 2. Try KEYCODE_MOVE_HOME (122): jumps straight to the top of RecyclerView/ScrollView
        //    with zero touch gesture.
        if !shouldStop(), try await screen.pressKey(122) {
            let afterHome = try await settle()
            if !samePicture(current, afterHome, band: safeBand) {
                return (afterHome, lowest, swipes)
            }
        }

        // 3. Try KEYCODE_PAGE_UP (92): walks up one page at a time without touching the sheet.
        var pagedUp = false
        while swipes < options.maxRewindSwipes && !shouldStop() {
            guard try await screen.pressKey(92) else { break }
            let afterPage = try await settle()
            if samePicture(current, afterPage, band: safeBand) {
                if pagedUp {
                    return (afterPage, lowest, swipes)
                }
                break
            }
            pagedUp = true
            current = afterPage
            swipes += 1
        }
        if pagedUp {
            return (current, lowest, swipes)
        }

        // 4. Fallback to safe-zone downward pulls when keyevents aren't supported or ignored.
        while swipes < options.maxRewindSwipes && !shouldStop() {
            try await screen.swipe(x1: x, y1: safeTop, x2: x, y2: safeBottom, millis: 350)
            swipes += 1
            let settled = try await settle()
            if samePicture(current, settled, band: safeBand) {
                return (settled, lowest, swipes)
            }
            current = settled
        }
        return (current, lowest, swipes)
    }

    /// Captures from the top of the conversation down to the very end using calibrated
    /// pointer-based `VSCROLL` steps (`vscroll < 0` scrolls down). Returns `nil` if the
    /// screen does not support `mouseScroll` so the caller can fall back to `MirroredScreen`.
    private static func captureDownWithVScroll(
        _ screen: any ScrollingScreen,
        topFrame: ScreenFrame,
        region: ScreenLayout.Region,
        swipesSoFar: Int,
        options: Options,
        shouldStop: @Sendable () -> Bool,
        onProgress: @Sendable (Progress) -> Void
    ) async throws -> Capture? {
        let inset = max(16, region.height / 5)
        let safeMidY = (region.top + inset + region.bottom - inset) / 2
        let x = topFrame.width / 2
        let mirror = MirroredScreen(wrapped: screen, height: topFrame.height)
        let flippedRegion = (topFrame.height - region.bottom)..<(topFrame.height - region.top)

        // Probe with a small downward VSCROLL (-3 units) to measure pixels-per-unit and
        // trim stationary header/footer bars before stepping full pages.
        let probeUnits = 3
        guard try await screen.mouseScroll(x: x, y: safeMidY, vscroll: -probeUnits) else {
            return nil
        }
        let flippedFirst = topFrame.flipped()
        let layout = ScreenLayout(frame: flippedFirst)
        let stitcher = ScrollStitcher(width: flippedFirst.width, height: flippedFirst.height)
        stitcher.adopt(flippedRegion)
        _ = stitcher.add(flippedFirst)
        let fixedParts = FixedParts(baseline: flippedFirst, ignoringTop: layout.topBarRows, ignoringBottom: layout.bottomBarRows)

        var stepCount = 1
        let probeEnding = try await watch(
            mirror, stitcher: stitcher, fixedParts: fixedParts, swipes: swipesSoFar + stepCount,
            fixed: nil, options: options, shouldStop: shouldStop, onProgress: { progress in
                onProgress(Progress(swipes: progress.swipes, screens: progress.screens, preview: progress.preview.flatMap { Self.flipped($0) ?? $0 }))
            }
        )
        if probeEnding != nil || shouldStop() {
            let flipped = try stitcher.finish().map { image -> CapturedImage in
                let frame = try ScreenFrame(png: image.png)
                return CapturedImage(png: frame.flipped().png(), width: frame.width, height: frame.height)
            }
            return Capture(images: flipped, ending: probeEnding)
        }

        // If VSCROLL,-3 moved nothing, fall back to MirroredScreen (swipe) rather than
        // assuming a 1-screen chat when the display ignores mouseScroll.
        guard stitcher.position < 0 else {
            return nil
        }

        let afterProbe = try await screen.capture()
        if let trimmed = movingBand(between: topFrame, and: afterProbe, within: region.top..<region.bottom) {
            let flippedTrimmed = (topFrame.height - trimmed.upperBound)..<(topFrame.height - trimmed.lowerBound)
            stitcher.adopt(flippedTrimmed)
        }

        // Calibrate pixels per VSCROLL unit from the probe, targeting ~70% of longestSafeStep
        // per page so every frame keeps a ~30% overlap strip.
        var pxPerUnit = max(8.0, Double(-stitcher.position) / Double(probeUnits))
        var stillSteps = 0

        while !shouldStop() {
            if swipesSoFar + stepCount >= options.maxSwipes {
                let flipped = try stitcher.finish().map { image -> CapturedImage in
                    let frame = try ScreenFrame(png: image.png)
                    return CapturedImage(png: frame.flipped().png(), width: frame.width, height: frame.height)
                }
                return Capture(images: flipped, ending: .limitReached)
            }
            let targetPixels = Double(stitcher.longestSafeStep) * 0.70
            let units = max(1, Int((targetPixels / pxPerUnit).rounded()))
            let beforePos = stitcher.position
            _ = try await screen.mouseScroll(x: x, y: safeMidY, vscroll: -units)
            stepCount += 1

            let ending = try await watch(
                mirror, stitcher: stitcher, fixedParts: fixedParts, swipes: swipesSoFar + stepCount,
                fixed: (stitcher.bandTop - stitcher.topMargin)..<(stitcher.bandBottom + stitcher.bottomMargin),
                options: options, shouldStop: shouldStop, onProgress: { progress in
                    onProgress(Progress(swipes: progress.swipes, screens: progress.screens, preview: progress.preview.flatMap { Self.flipped($0) ?? $0 }))
                }
            )
            if ending != nil || shouldStop() {
                let flipped = try stitcher.finish().map { image -> CapturedImage in
                    let frame = try ScreenFrame(png: image.png)
                    return CapturedImage(png: frame.flipped().png(), width: frame.width, height: frame.height)
                }
                return Capture(images: flipped, ending: ending)
            }
            let movedPx = beforePos - stitcher.position
            if movedPx > 0 {
                stillSteps = 0
                let observed = max(8.0, Double(movedPx) / Double(units))
                pxPerUnit = pxPerUnit * 0.7 + observed * 0.3
            } else {
                stillSteps += 1
                // Verify we truly reached the end of the chat with one confirmation step.
                if stillSteps >= 2 {
                    stitcher.settle()
                    break
                }
            }
        }

        let flipped = try stitcher.finish().map { image -> CapturedImage in
            let frame = try ScreenFrame(png: image.png)
            return CapturedImage(png: frame.flipped().png(), width: frame.width, height: frame.height)
        }
        return Capture(images: flipped, ending: nil)
    }

    /// Estimates the exact scrolling rows within `region` by trimming unchanged top header
    /// and bottom footer rows between two frames captured before and after a scroll.
    private static func movingBand(between a: ScreenFrame, and b: ScreenFrame, within region: Range<Int>) -> Range<Int>? {
        guard a.width == b.width, a.height == b.height else { return nil }
        let top = max(0, region.lowerBound)
        let bottom = min(a.height, region.upperBound)
        guard bottom - top >= 64 else { return nil }

        let sigA = Signature(a)
        let sigB = Signature(b)
        let cols = sigA.columns

        func rowChanged(_ y: Int) -> Bool {
            let base = y * cols
            var diff = 0
            for c in 0..<cols {
                diff += abs(Int(sigA.values[base + c]) - Int(sigB.values[base + c]))
            }
            return diff > cols * 3
        }

        var firstChanged = top
        while firstChanged < bottom && !rowChanged(firstChanged) { firstChanged += 1 }
        var lastChanged = bottom - 1
        while lastChanged > firstChanged && !rowChanged(lastChanged) { lastChanged -= 1 }

        let span = lastChanged - firstChanged + 1
        guard span >= max(64, (bottom - top) / 3) else { return nil }
        return firstChanged..<(lastChanged + 1)
    }

    /// Captures until the screen has stopped moving, placing each frame as it comes. Returns
    /// why the capture has to end if something else has taken the screen over, or the screen
    /// moved further than could be followed. `fixed` is the measured scrolling band whose
    /// surroundings are watched for a takeover — nil while nothing has moved yet, when there
    /// is nothing measured to watch around.
    private static func watch(
        _ screen: any ScrollingScreen,
        stitcher: ScrollStitcher,
        fixedParts: FixedParts,
        swipes: Int,
        fixed: Range<Int>?,
        options: Options,
        shouldStop: @Sendable () -> Bool,
        onProgress: @Sendable (Progress) -> Void
    ) async throws -> CaptureEnding? {
        let deadline = Date().addingTimeInterval(options.settleSeconds)
        var previous: ScreenFrame?
        var sameInARow = 0
        var lost = false
        while true {
            if shouldStop() { return nil }
            let frame = try await screen.capture()
            // An app that forbids screenshots, such as a banking one, coming to the front.
            if frame.isBlank { return .screenWentBlack }
            // Anything else on the screen, and it's left alone from here on.
            if fixedParts.changed(in: frame, band: fixed) {
                return .screenChanged
            }
            switch stitcher.add(frame) {
            case .rejected:
                // Could be on its way somewhere, or could be lost. Which, the next frames say.
                lost = true
            case .placed, .advanced, .backward, .unchanged:
                lost = false
            }
            if let previous {
                sameInARow = samePicture(previous, frame, band: stitcher.bandTop..<stitcher.bandBottom) ? sameInARow + 1 : 0
            }
            previous = frame
            onProgress(Progress(swipes: swipes, screens: stitcher.screens, preview: stitcher.preview(maxHeight: 320)))
            // Two frames the same means it has stopped.
            if sameInARow >= 2 || Date() > deadline {
                return lost ? .lostTrack : nil
            }
        }
    }

    /// Whether two frames show the same thing in the same place, by the rows that scroll.
    private static func samePicture(_ a: ScreenFrame, _ b: ScreenFrame, band: Range<Int>) -> Bool {
        guard a.width == b.width, a.height == b.height else { return false }
        let first = Signature(a)
        let second = Signature(b)
        var difference = 0
        var compared = 0
        for row in band {
            for column in 0..<first.columns {
                let pa = Int(first.values[row * first.columns + column])
                let pb = Int(second.values[row * second.columns + column])
                difference += pa > pb ? pa - pb : pb - pa
                compared += 1
            }
        }
        return compared > 0 && Double(difference) / Double(compared) < 1.5
    }
}

/// The most yet seen of a count, from whatever thread it's reported on.
private final class Furthest: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0.0

    func atLeast(_ other: Double) -> Double {
        lock.lock()
        defer { lock.unlock() }
        value = max(value, other)
        return value
    }
}

/// Notices when what's around the scrolling part of the screen changes: a call coming in, a
/// message banner, another app coming to the front. An app keeps those rows still, so a
/// change there means the screen isn't the one the capture started on.
struct FixedParts {
    private let baseline: Signature
    private let height: Int
    /// Rows at the screen's edges that look like bars, left out here as they are out of the
    /// swipes: they change on their own — a clock ticking, a notification landing in the
    /// corner — and none of that is the screen being taken over.
    private let ignoringTop: Int
    private let ignoringBottom: Int

    init(baseline: ScreenFrame, ignoringTop: Int = 0, ignoringBottom: Int = 0) {
        self.baseline = Signature(baseline)
        height = baseline.height
        self.ignoringTop = ignoringTop
        self.ignoringBottom = ignoringBottom
    }

    func changed(in frame: ScreenFrame, band: Range<Int>?) -> Bool {
        // While no movement has shown which rows scroll, there are no rows "around the
        // scrolling part" to watch: anything can be scrolling, so nothing that changes can
        // be pinned on a takeover. The moment something has moved, the measured rows are
        // what the band says, and this is worth asking again.
        guard let band else { return false }
        let other = Signature(frame)
        guard other.columns == baseline.columns, other.values.count == baseline.values.count else { return true }
        var difference = 0
        var compared = 0
        for row in ignoringTop..<(height - ignoringBottom) where !band.contains(row) {
            for column in 0..<baseline.columns {
                let pa = Int(baseline.values[row * baseline.columns + column])
                let pb = Int(other.values[row * baseline.columns + column])
                difference += pa > pb ? pa - pb : pb - pa
                compared += 1
            }
        }
        // A clock ticking or a battery icon changing moves a mean like this very little;
        // anything taking the screen over moves it a great deal.
        return compared == 0 || Double(difference) / Double(compared) > 12
    }
}
