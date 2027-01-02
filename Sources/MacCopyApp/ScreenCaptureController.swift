import AppKit
import ImageIO
import Observation

import ADBKit
import MTPKit
import StitchKit

/// Taking pictures of the phone's screen: one, as it is, or a whole conversation by swiping
/// back to where it starts, without anyone touching the phone.
///
/// Reading the screen and swiping down its middle are the only things this does to a phone,
/// and the swiping stops the moment the person says so or anything else comes up on the
/// screen. The window shows it through `isPresented` and `ScreenCaptureSheet`.
@MainActor
@Observable
public final class ScreenCaptureController {
    public enum Phase: Equatable {
        case idle
        /// Talking to the phone's debug service.
        case opening
        /// The phone is asking whether this Mac may connect: the person has to tap Allow.
        case waitingForAuthorization
        /// Taking one picture of the screen.
        case photographing
        /// The phone is connected; the person is getting the chat on it ready. The capture
        /// begins when they say so — its first frame is where the screen's own layout is
        /// read from, so it's taken of the chat, not of whatever was on it a moment ago.
        case positioning
        /// Swiping back toward the start of what's on the screen.
        case scrolling
        /// There's a picture to save.
        case done
        /// Nothing was captured; `failure` says why and what to do.
        case failed
    }

    /// What went wrong, and what to do about it where there's something to do.
    public struct Failure: Equatable {
        public let message: String
        public let advice: ADBAdvice?

        init(_ message: String, advice: ADBAdvice?) {
            self.message = message
            self.advice = advice
        }

        init(_ error: ADBError) {
            self.init(error.errorDescription ?? "The phone's debug service failed.", advice: error.advice)
        }
    }

    public private(set) var phase = Phase.idle
    /// Whether the sheet is on screen.
    public var isPresented = false
    /// Whether what's under way, or what's done, is a scrolling capture rather than one picture.
    public private(set) var isScrolling = false
    public private(set) var swipes = 0
    public private(set) var screens: Double = 0
    /// The picture as far as it goes: while it grows, and once it's done.
    public private(set) var preview: NSImage?
    /// What was captured, oldest part first.
    public private(set) var images: [CapturedImage] = []
    /// Why a scrolling capture ended before the start of the screen, if it did.
    public private(set) var ending: CaptureEnding?
    /// Set once the person has asked for a scrolling capture to stop, until it has.
    public private(set) var isStopping = false
    /// Set when a scrolling capture was stopped by the person, which leaves what it had captured.
    public private(set) var wasStopped = false
    public private(set) var failure: Failure?
    public private(set) var savedTo: [URL] = []
    /// What the phone's screen was opened through, for the capture sheet to say.
    public private(set) var via: OpenedVia?
    /// Whether the capture under way is a guided one: the person scrolls, MacCopy watches.
    public private(set) var isGuided = false
    /// What the person scrolling could do differently, from the guided capture.
    public private(set) var hint: String?

    private let source: ScreenSource
    private let log: DiagnosticsLog
    /// Set by `stop`, read from the capture as it runs off the main actor.
    private let stopAsked = Flag()
    /// Set by `start`, read from the wait before the capture proper begins.
    private let startAsked = Flag()
    /// Set when the sheet is closed while something is under way, so nothing is shown for it.
    private var givenUp = false
    /// Bumped whenever a new capture starts, so progress from the last one is dropped.
    private var generation = 0

    public init(source: ScreenSource = ScreenSource(), log: DiagnosticsLog = .shared) {
        self.source = source
        self.log = log
    }

    /// Whether a picture is being taken, so commands can be greyed out until it's done.
    public var isBusy: Bool {
        phase == .opening || phase == .waitingForAuthorization || phase == .photographing || phase == .positioning || phase == .scrolling
    }

    /// What there is to save.
    public var hasPicture: Bool { phase == .done && !images.isEmpty }

    /// The picture's size for the sheet: "1080 × 2340", or "3 parts, 1080 wide".
    public var sizeDescription: String {
        guard let first = images.first else { return "" }
        return images.count == 1 ? "\(first.width) × \(first.height)" : "\(images.count) parts, \(first.width) wide"
    }

    /// One picture of the screen as it is now.
    public func takeScreenshot() async {
        await run(scrolling: false, guided: false) { screen, _ in
            let image = try await ScrollCapture.screenshot(of: screen)
            return ([image], nil, nil)
        }
    }

    /// The whole of what's on the screen, back to its start: it swipes toward the older
    /// messages and watches, until two swipes in a row move nothing or `stop` is called.
    /// The person gets the chat ready on the phone first and says `start`: the capture's
    /// first frame — the one its swipes are aimed from — is of the chat as they read it.
    public func captureScrollingScreen() async {
        let stopAsked = self.stopAsked
        await run(scrolling: true, guided: false, positioning: true) { screen, report in
            var options = ScrollCapture.Options()
            options.startFromBeginning = true
            let capture = try await ScrollCapture.run(screen: screen, options: options, shouldStop: { stopAsked.isSet }, onProgress: report)
            return (capture.images, capture.ending, capture.hint)
        }
    }

    /// The same picture, gathered the other way: the person scrolls the chat on the phone
    /// themselves, and MacCopy only watches. Nothing is tapped on the phone in this mode —
    /// the only thing sent to it is the screencap.
    public func captureScrollingScreenGuided() async {
        let stopAsked = self.stopAsked
        await run(scrolling: true, guided: true) { screen, report in
            let capture = try await ScrollCapture.watchOnly(screen: screen, shouldStop: { stopAsked.isSet }, onProgress: report)
            return (capture.images, capture.ending, capture.hint)
        }
    }

    /// The chat is on the phone, positioned the way the person reads it: begin capturing.
    public func start() {
        startAsked.set()
    }

    /// Ends a scrolling capture at the next look at the screen. What was captured is kept.
    public func stop() {
        isStopping = true
        stopAsked.set()
    }

    /// Closes the sheet. A capture under way is stopped and its picture thrown away.
    public func dismiss() {
        isPresented = false
        guard isBusy else {
            reset()
            return
        }
        givenUp = true
        stopAsked.set()
    }

    /// Asks where to save the picture, and writes it there. Returns once it's saved or the
    /// person has changed their mind.
    public func saveViaPanel() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = CaptureFiles.defaultName(kind: isScrolling ? "Scrolling capture" : "Screenshot")
        panel.allowedContentTypes = [.png]
        panel.message = isScrolling && images.count > 1 ? "\(images.count) files will be written, one per part." : ""
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try save(as: url)
        } catch {
            failure = Failure("The picture couldn't be written: \(error.localizedDescription)", advice: nil)
        }
    }

    /// Writes the pictures next to `url`, under its name.
    public func save(as url: URL) throws {
        savedTo = try CaptureFiles.write(images, as: url)
        log.info("screen", "Saved \(images.count) picture(s) as \(savedTo.first?.lastPathComponent ?? "")")
    }

    // MARK: Running a capture

    /// Opens the phone's screen, runs `capture` over it with a way to report progress, and
    /// closes it again. What comes of it is shown unless the sheet was closed meanwhile.
    /// With `positioning`, the opened screen is held while the person gets the chat on the
    /// phone ready, and the capture proper begins when they say start.
    private func run(
        scrolling: Bool,
        guided: Bool,
        positioning: Bool = false,
        _ capture: @escaping @Sendable (any ScrollingScreen, _ report: @escaping @Sendable (ScrollCapture.Progress) -> Void) async throws -> (images: [CapturedImage], ending: CaptureEnding?, hint: String?)
    ) async {
        guard !isBusy else { return }
        stopAsked.clear()
        startAsked.clear()
        isStopping = false
        givenUp = false
        generation += 1
        isScrolling = scrolling
        isGuided = guided
        hint = nil
        images = []
        ending = nil
        wasStopped = false
        failure = nil
        savedTo = []
        preview = nil
        swipes = 0
        screens = 0
        via = nil
        isPresented = true
        phase = .opening
        let generation = self.generation
        let source = self.source
        let log = self.log
        let startAsked = self.startAsked
        let stopAsked = self.stopAsked
        // The work runs off the main actor; what it reports comes back here with its generation.
        let outcome: Result<(images: [CapturedImage], ending: CaptureEnding?, hint: String?, via: OpenedVia), Error> = await Task.detached { [weak self] in
            // Held for as long as the capture runs, so it can report back; a sheet closed meanwhile
            // is `givenUp`, and the report is dropped there.
            guard let controller = self else { return .failure(CancellationError()) }
            do {
                let (opened, via) = try await source.openScreen { stage in
                    Task { @MainActor in controller.noted(stage, generation: generation) }
                }
                if positioning {
                    await controller.readyToPosition(generation: generation)
                    // The person is getting the chat on the phone. The capture proper — its
                    // first frame, which is what its swipes are aimed from — begins when
                    // they say so, or never, if the sheet is closed instead.
                    while !(startAsked.isSet || stopAsked.isSet), !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(80))
                    }
                    guard startAsked.isSet, !Task.isCancelled else { throw CancellationError() }
                }
                await controller.opened(generation: generation)
                do {
                    let captured = try await capture(opened.screen) { progress in
                        Task { @MainActor in controller.show(progress, generation: generation) }
                    }
                    await opened.close()
                    return .success((captured.images, captured.ending, captured.hint, via))
                } catch {
                    await opened.close()
                    throw error
                }
            } catch {
                return .failure(error)
            }
        }.value
        guard generation == self.generation else { return }
        // The sheet was closed while it ran: nothing is shown for it, and the way is clear
        // for the next ask once this one has let go of the phone.
        guard !givenUp else {
            reset()
            return
        }
        switch outcome {
        case .success(let (images, ending, hint, via)):
            self.images = images
            self.ending = ending
            self.hint = hint
            self.wasStopped = stopAsked.isSet && ending == nil
            self.preview = images.last.flatMap(Self.thumbnail)
            self.via = via
            self.phase = .done
            let rows = images.reduce(0) { $0 + $1.height }
            switch (guided, scrolling) {
            case (true, _):
                log.info("screen", "Guided capture: \(rows) rows\(ending == nil ? "" : ", ended early: \(ending?.message ?? "")")")
            case (false, true):
                log.info("screen", "Scrolling capture: \(swipes) swipes, \(rows) rows\(ending == nil ? "" : ", ended early: \(ending?.message ?? "")")")
            case (false, false):
                log.info("screen", "Screenshot \(images.first?.width ?? 0)×\(images.first?.height ?? 0)")
            }
            if let hint, scrolling {
                // Said with the picture kept, not as a failure: a screen that never moved
                // is either already whole or one the swiping can't reach, and only the
                // person looking at it can tell which.
                log.info("screen", hint)
            }
        case .failure(let error):
            self.failure = Self.failure(from: error)
            self.phase = .failed
            log.warning("screen", "Didn't capture: \(self.failure?.message ?? "")")
        }
    }

    private static func failure(from error: Error) -> Failure {
        switch error {
        case let adb as ADBError: return Failure(adb)
        case let blocked as ScreenAccessError: return Failure(blocked.headline, advice: blocked.advice)
        default: return Failure(error.localizedDescription, advice: nil)
        }
    }

    /// Where the connection is at, from the opening. Only the waiting stage moves the phase:
    /// `.connecting` is where it already is, and `.allowedAfterAsking` is an outcome, not a
    /// place to be — arriving late, it must not pull the phase back.
    private func noted(_ stage: ADBSession.Stage, generation: Int) {
        guard generation == self.generation, !givenUp, isBusy else { return }
        if stage == .waitingForAuthorization { phase = .waitingForAuthorization }
    }

    /// The phone is connected: from here its screen is being read.
    private func opened(generation: Int) {
        guard generation == self.generation, !givenUp, isBusy else { return }
        phase = isScrolling ? .scrolling : .photographing
    }

    /// The phone is connected and waiting on the person: the sheet says what to get ready
    /// on it, and nothing is swiped until they answer.
    private func readyToPosition(generation: Int) {
        guard generation == self.generation, !givenUp, isBusy else { return }
        phase = .positioning
    }

    /// Progress from a scrolling capture, from off the main actor.
    private func show(_ progress: ScrollCapture.Progress, generation: Int) {
        guard generation == self.generation, !givenUp, isBusy else { return }
        swipes = progress.swipes
        screens = progress.screens
        hint = progress.hint
        if let image = progress.preview {
            preview = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        }
        if phase == .opening || phase == .waitingForAuthorization { phase = .scrolling }
    }

    private func reset() {
        phase = .idle
        images = []
        preview = nil
        ending = nil
        isStopping = false
        wasStopped = false
        failure = nil
        savedTo = []
        via = nil
        isGuided = false
        hint = nil
        givenUp = false
    }

    /// A picture small enough to show whole: no taller than 1,600 pixels, however long it is.
    private static func thumbnail(of image: CapturedImage) -> NSImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 1_600,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let source = CGImageSourceCreateWithData(image.png as CFData, nil),
              let scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: scaled, size: NSSize(width: scaled.width, height: scaled.height))
    }
}

/// A flag set from the main actor and read from wherever a capture is waiting to look at the
/// screen again.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set() {
        lock.lock()
        value = true
        lock.unlock()
    }

    func clear() {
        lock.lock()
        value = false
        lock.unlock()
    }
}
