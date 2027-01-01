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
    /// How the phone's debug service is reached. The Mac's USB bus, unless a test hands in a
    /// simulated phone. Told which stage the connection is at, so the window can say when the
    /// phone is waiting to be tapped.
    public typealias Opening = @Sendable (_ progress: @escaping ADBSession.Progress) async throws -> ADBSession

    /// Over the USB bus: the first phone with USB debugging switched on.
    public nonisolated static let overUSB: Opening = { progress in
        let devices = try USBDevice.list()
        guard let phone = ScreenAccess.phone(in: devices) else {
            if let blocker = ScreenAccess.blocker(in: devices) { throw blocker }
            throw ScreenAccessError(headline: "The Mac can't see a phone with USB debugging switched on.", advice: nil)
        }
        return try await ADBSession.open(device: phone, progress: progress)
    }

    public enum Phase: Equatable {
        case idle
        /// Talking to the phone's debug service.
        case opening
        /// The phone is asking whether this Mac may connect: the person has to tap Allow.
        case waitingForAuthorization
        /// Taking one picture of the screen.
        case photographing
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

    private let opening: Opening
    private let log: DiagnosticsLog
    /// Set by `stop`, read from the capture as it runs off the main actor.
    private let stopAsked = Flag()
    /// Set when the sheet is closed while something is under way, so nothing is shown for it.
    private var givenUp = false
    /// Bumped whenever a new capture starts, so progress from the last one is dropped.
    private var generation = 0

    public init(opening: @escaping Opening = ScreenCaptureController.overUSB, log: DiagnosticsLog = .shared) {
        self.opening = opening
        self.log = log
    }

    /// Whether a picture is being taken, so commands can be greyed out until it's done.
    public var isBusy: Bool {
        phase == .opening || phase == .waitingForAuthorization || phase == .photographing || phase == .scrolling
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
        await run(scrolling: false) { session, _ in
            let image = try await ScrollCapture.screenshot(of: ADBScrollingScreen(session: session))
            return ([image], nil)
        }
    }

    /// The whole of what's on the screen, back to its start: it swipes toward the older
    /// messages and watches, until two swipes in a row move nothing or `stop` is called.
    public func captureScrollingScreen() async {
        let stopAsked = self.stopAsked
        await run(scrolling: true) { session, report in
            let capture = try await ScrollCapture.run(screen: ADBScrollingScreen(session: session), shouldStop: { stopAsked.isSet }, onProgress: report)
            return (capture.images, capture.ending)
        }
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

    /// Opens a session, runs `capture` on it with a way to report progress, and closes it again.
    /// What comes of it is shown unless the sheet was closed meanwhile.
    private func run(
        scrolling: Bool,
        _ capture: @escaping @Sendable (ADBSession, _ report: @escaping @Sendable (ScrollCapture.Progress) -> Void) async throws -> (images: [CapturedImage], ending: CaptureEnding?)
    ) async {
        guard !isBusy else { return }
        stopAsked.clear()
        isStopping = false
        givenUp = false
        generation += 1
        isScrolling = scrolling
        images = []
        ending = nil
        wasStopped = false
        failure = nil
        savedTo = []
        preview = nil
        swipes = 0
        screens = 0
        isPresented = true
        phase = .opening
        let generation = self.generation
        let opening = self.opening
        let log = self.log
        // The work runs off the main actor; what it reports comes back here with its generation.
        let outcome: Result<(images: [CapturedImage], ending: CaptureEnding?), Error> = await Task.detached { [weak self] in
            // Held for as long as the capture runs, so it can report back; a sheet closed meanwhile
            // is `givenUp`, and the report is dropped there.
            guard let controller = self else { return .failure(CancellationError()) }
            do {
                let session = try await opening { stage in
                    Task { @MainActor in controller.noted(stage, generation: generation) }
                }
                await controller.opened(generation: generation)
                do {
                    let captured = try await capture(session) { progress in
                        Task { @MainActor in controller.show(progress, generation: generation) }
                    }
                    await session.close()
                    return .success(captured)
                } catch {
                    await session.close()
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
        case .success(let (images, ending)):
            self.images = images
            self.ending = ending
            self.wasStopped = stopAsked.isSet && ending == nil
            self.preview = images.last.flatMap(Self.thumbnail)
            self.phase = .done
            let rows = images.reduce(0) { $0 + $1.height }
            log.info("screen", scrolling ? "Scrolling capture: \(swipes) swipes, \(rows) rows\(ending == nil ? "" : ", ended early: \(ending?.message ?? "")")" : "Screenshot \(images.first?.width ?? 0)×\(images.first?.height ?? 0)")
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

    /// Where the connection is at, from the opening.
    private func noted(_ stage: ADBSession.Stage, generation: Int) {
        guard generation == self.generation, !givenUp, isBusy else { return }
        phase = stage == .waitingForAuthorization ? .waitingForAuthorization : .opening
    }

    /// The phone is connected: from here its screen is being read.
    private func opened(generation: Int) {
        guard generation == self.generation, !givenUp, isBusy else { return }
        phase = isScrolling ? .scrolling : .photographing
    }

    /// Progress from a scrolling capture, from off the main actor.
    private func show(_ progress: ScrollCapture.Progress, generation: Int) {
        guard generation == self.generation, !givenUp, isBusy else { return }
        swipes = progress.swipes
        screens = progress.screens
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
