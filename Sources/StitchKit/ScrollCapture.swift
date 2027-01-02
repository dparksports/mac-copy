import CoreGraphics
import Foundation

/// What a scrolling capture asks of a screen: a picture of it now, and a finger dragged
/// across it. The phone is one; a simulated conversation is another.
public protocol ScrollingScreen: Sendable {
    func capture() async throws -> ScreenFrame
    func swipe(x1: Int, y1: Int, x2: Int, y2: Int, millis: Int) async throws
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
        /// How long one drag takes. Slow enough that the screen doesn't fly past.
        public var swipeMillis = 800
        /// How long to watch the screen after a swipe before giving up on its frames coming
        /// to look alike. Only for screens that never stop changing, such as one with a video
        /// playing in it: normally two frames the same end the watch long before.
        public var settleSeconds: TimeInterval = 20
        /// Guided mode only: how long the screen may sit still before the capture decides
        /// the person has stopped scrolling and is done.
        public var stillSeconds: TimeInterval = 2.5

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
    public static func run(
        screen: any ScrollingScreen,
        options: Options = Options(),
        shouldStop: @Sendable () -> Bool = { false },
        onProgress: @Sendable (Progress) -> Void = { _ in }
    ) async throws -> Capture {
        let started = Date()
        let first = try await screen.capture()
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
        stitcher.adopt(lowest.top..<lowest.bottom)
        _ = stitcher.add(first)
        let fixedParts = FixedParts(baseline: first, ignoringTop: layout.topBarRows, ignoringBottom: layout.bottomBarRows)
        // The scrolling part gets narrower as the frames show which rows move, which would take
        // rows back off the count, so only the furthest count yet goes out.
        let furthest = Furthest()
        let report: @Sendable (Progress) -> Void = { progress in
            onProgress(Progress(swipes: progress.swipes, screens: furthest.atLeast(progress.screens), preview: progress.preview))
        }
        var swipes = 0
        var stillSwipes = 0
        var ending: CaptureEnding?
        var hint: String?
        // Discovery: the stretches of the first frame that could be scrolling, the lowest
        // first — the part of a screen a thumb actually scrolls is usually the lowest pane,
        // and a drag kept inside one is never cancelled at a window's edge.
        var nextRegion = layout.regions.count - 1
        var triedTheBand = false
        var moved = false

        while !shouldStop() {
            if swipes >= options.maxSwipes || Date().timeIntervalSince(started) >= options.maxSeconds {
                // Some screens never run out: a feed, or a list that keeps loading more.
                ending = .limitReached
                break
            }
            let position = stitcher.position
            let drag: (x: Int, start: Int, end: Int)
            if moved {
                drag = bandDrag(for: stitcher)
            } else if nextRegion >= 0 {
                let region = layout.regions[nextRegion]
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
                drag = bandDrag(for: stitcher)
            } else {
                // Every guess has been swiped and none moved the screen: either it is at
                // rest — the whole conversation fits what was captured — or the swiping
                // can't reach the part that scrolls. Either way the picture stands; the
                // difference is only worth saying, not guessing at.
                stitcher.settle()
                hint = Self.neverMovedHint
                break
            }
            try await screen.swipe(x1: drag.x, y1: drag.start, x2: drag.x, y2: drag.end, millis: options.swipeMillis)
            swipes += 1
            // Takeovers are watched for only once the frames have shown which rows scroll,
            // and only outside the band with its own margins added: the strips where apps
            // pin things — a date under the title, a floating button — sit just inside the
            // scrolling part and flip as the screen goes past an end, and none of that is
            // the screen being taken over.
            ending = try await watch(
                screen, stitcher: stitcher, fixedParts: fixedParts, swipes: swipes,
                fixed: moved ? (stitcher.bandTop - stitcher.topMargin)..<(stitcher.bandBottom + stitcher.bottomMargin) : nil,
                options: options, shouldStop: shouldStop, onProgress: report
            )
            if ending != nil || shouldStop() { break }
            if stitcher.position != position {
                // Something scrolled: from here the measured band is what every swipe follows.
                moved = true
                stillSwipes = 0
            } else {
                // A swipe that moved nothing: the top, or the earlier messages are still
                // loading, or a pane that doesn't scroll. In doubt, give them a moment
                // before deciding with a second swipe.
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
        if let hint {
            onProgress(Progress(swipes: swipes, screens: furthest.atLeast(stitcher.screens), preview: stitcher.preview(maxHeight: 320), hint: hint))
        }
        return Capture(images: stitcher.finish(), ending: ending, hint: hint)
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

    /// The finger's path once the scrolling part is known: down the middle of it, from a
    /// tenth of the way in to a third of the screen further down, dragging the content
    /// toward its older end.
    private static func bandDrag(for stitcher: ScrollStitcher) -> (x: Int, start: Int, end: Int) {
        let start = stitcher.bandTop + stitcher.bandHeight / 10
        // The fling after the finger lifts carries the screen on by about a quarter again, and
        // frames arrive a few times a second, so the drag is kept within two thirds of what
        // the stitcher can follow.
        let reach = stitcher.longestSafeStep * 2 / 3
        let room = stitcher.bandBottom - start - stitcher.bandHeight / 10
        let distance = max(40, min(stitcher.height * 35 / 100, reach, room))
        return (stitcher.width / 2, start, start + distance)
    }

    /// The finger's path while the scrolling part is still being guessed: low inside one of
    /// the first frame's stretches, a short drag that ends well clear of its bottom. That's
    /// where a thumb scrolls a chat — and a drag kept inside one pane is never cancelled at
    /// a window's edge, the way a longer one through half a screen's windows would be.
    private static func discoveryDrag(width: Int, region: ScreenLayout.Region) -> (x: Int, start: Int, end: Int) {
        let margin = max(12, region.height / 6)
        let end = region.bottom - margin
        let distance = max(40, region.height / 4)
        return (width / 2, end - distance, end)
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
