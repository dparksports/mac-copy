import AppKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

import MTPKit
import StitchKit
import SupportKit
import TransferKit
@testable import MacCopyApp

/// Drives the app's model against a scripted bus and the simulated phone.
@Suite @MainActor struct AppModelTests {
    private let log = DiagnosticsLog(echoToStderr: false)

    private func makeModel(
        phone: SimulatedPhone,
        photoIndexStore: PhotoIndexStore? = nil
    ) -> AppModel {
        let source = ScriptedDeviceSource(devices: [.pretendPhone(registryID: 40)], delivery: .immediate)
        let opening = PhoneConnector.Opening(transport: { _ in phone.makeTransport() as any MTPTransport })
        let model = AppModel(
            monitor: source,
            opening: opening,
            photoIndexStore: photoIndexStore ?? PhotoIndexStore(fileURL: makeTemporaryDirectory().appendingPathComponent("photos.json")),
            log: log
        )
        // Most tests drive the full folder tree; simple mode has tests of its own.
        model.browseMode = .advanced
        return model
    }

    private func waitConnected(_ model: AppModel) async -> Bool {
        await eventually {
            model.diagnosis.isReady && !model.entries.isEmpty && !model.isListing
        }
    }

    @Test func browsesDownloadsAndUploadsThroughTheModel() async throws {
        let phone = SimulatedPhone()
        let model = makeModel(phone: phone)
        model.start()
        defer { Task { await model.stop() } }

        let connected = await waitConnected(model)
        #expect(connected)
        #expect(model.diagnosis.headline.contains("Connected"))
        #expect(model.storages.count == 1)
        #expect(Set(model.entries.map(\.name)) == ["DCIM", "Pictures", "Music", "Download"])

        // Down two levels, like tapping through the browser.
        let dcim = try #require(model.entries.first { $0.name == "DCIM" })
        await model.open(dcim)
        let camera = try #require(model.entries.first { $0.name == "Camera" })
        await model.open(camera)
        #expect(model.breadcrumb == ["Internal shared storage", "DCIM", "Camera"])
        let photo = try #require(model.entries.first { $0.name == "IMG_0001.jpg" })
        #expect(model.entries.count == 11)

        // Download just that photo.
        model.selection = [photo.handle]
        let destination = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: destination) }
        await model.downloadSelection(to: destination)
        _ = await model.waitUntilTransfersFinish()
        let landed = try Data(contentsOf: destination.appendingPathComponent("IMG_0001.jpg"))
        #expect(landed == phone.data(atPath: "DCIM/Camera/IMG_0001.jpg"))
        // The model mirrors the queue from its own task, so give the mirror a moment.
        let mirrored = await eventually { model.queueItems.first?.state.finishedMessage != nil }
        #expect(mirrored)

        // Back up and drop a file in: uploads go to the folder on screen.
        await model.goUp()
        let source = destination.appendingPathComponent("IMG_0001.jpg")
        await model.upload([source])
        _ = await model.waitUntilTransfersFinish()
        // DCIM has no file of that name, so keep-both keeps the name as it is.
        let arrived = await eventually { phone.contains(path: "DCIM/IMG_0001.jpg") }
        #expect(arrived)
    }

    @Test func saysWhenThePhoneIsSharingNothing() async throws {
        let phone = SimulatedPhone(includeSampleContent: false)
        phone.sharedStorageID = nil
        let model = makeModel(phone: phone)
        model.start()
        defer { Task { await model.stop() } }

        let diagnosed = await eventually { model.listingError != nil }
        #expect(diagnosed)
        #expect(model.entries.isEmpty)
        // The advice screen is driven by the diagnosis; here the session stays connected while
        // the listing itself failed, so the error banner carries the message.
        #expect(model.listingError?.contains("isn't sharing any storage") == true)
    }

    @Test func anImportOnlyTakesWhatIsNewAndRemembersIt() async throws {
        let phone = SimulatedPhone()
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let indexFile = directory.appendingPathComponent("MacCopy/photos.json")
        let model = makeModel(phone: phone, photoIndexStore: PhotoIndexStore(fileURL: indexFile))
        model.start()
        defer { Task { await model.stop() } }
        _ = await waitConnected(model)

        await model.scanForNewPhotos()
        var plan = try #require(await eventuallyPlan(model))
        #expect(plan.candidates.count == 12)    // 10 photos, 1 video, 1 screenshot
        let destination = directory.appendingPathComponent("Pictures/From Phone")
        model.setImportDestination(destination)
        model.setImportAddsToPhotos(false)

        await model.runImport()
        _ = await model.waitUntilTransfersFinish()
        let copied = try FileManager.default.subpathsOfDirectory(atPath: destination.path).filter { $0.hasSuffix(".jpg") || $0.hasSuffix(".mp4") || $0.hasSuffix(".png") }
        #expect(copied.count == 12)
        // Everything came over, so it's remembered: the next scan finds nothing.
        let index = try JSONDecoder().decode(PhotoIndex.self, from: Data(contentsOf: indexFile))
        #expect(index.count(for: plan.phoneLabel) == 12)

        await model.scanForNewPhotos()
        plan = try #require(await eventuallyPlan(model))
        #expect(plan.candidates.isEmpty)
    }

    /// The scan runs on its own task; this waits for the plan to appear.
    private func eventuallyPlan(_ model: AppModel) async -> AppModel.ImportPlan? {
        await eventually { model.importPlan }
    }

    // MARK: Dragging out to Finder

    /// Opens DCIM/Camera, as a person who is about to drag a photo out would have.
    private func openCamera(_ model: AppModel) async throws {
        await model.open(try #require(model.entries.first { $0.name == "DCIM" }))
        await model.open(try #require(model.entries.first { $0.name == "Camera" }))
    }

    /// Calls the promise write the way Finder does at drop time, and waits for the answer.
    private func writePromise(_ dragger: FilePromiseDragger, _ provider: NSFilePromiseProvider, to url: URL) async -> Error? {
        await withCheckedContinuation { continuation in
            dragger.filePromiseProvider(provider, writePromiseTo: url) {
                continuation.resume(returning: $0)
            }
        }
    }

    @Test func aDraggedFileLandsWhereThePromiseWasDropped() async throws {
        let phone = SimulatedPhone()
        let model = makeModel(phone: phone)
        model.start()
        defer { Task { await model.stop() } }
        _ = await waitConnected(model)
        try await openCamera(model)
        let photo = try #require(model.entries.first { $0.name == "IMG_0001.jpg" })
        model.selection = [photo.handle]

        let dragger = FilePromiseDragger(model: model)
        let provider = dragger.promiseProvider(for: photo)
        #expect(UTType(provider.fileType)?.conforms(to: .image) == true)
        #expect(dragger.filePromiseProvider(provider, fileNameForType: provider.fileType) == "IMG_0001.jpg")

        let destination = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: destination) }
        let promised = destination.appendingPathComponent("IMG_0001.jpg")
        let error = await writePromise(dragger, provider, to: promised)
        #expect(error == nil)
        #expect(try Data(contentsOf: promised) == phone.data(atPath: "DCIM/Camera/IMG_0001.jpg"))
        // The copy went through the queue, so the panel shows it as finished.
        let finished = await eventually { model.queueItems.first?.state.finishedMessage != nil }
        #expect(finished)
    }

    @Test func severalDraggedFilesLandTogether() async throws {
        let phone = SimulatedPhone()
        let model = makeModel(phone: phone)
        model.start()
        defer { Task { await model.stop() } }
        _ = await waitConnected(model)
        try await openCamera(model)
        let photos = try #require(model.entries.filter { $0.name == "IMG_0001.jpg" || $0.name == "IMG_0002.jpg" })
        #expect(photos.count == 2)
        model.selection = Set(photos.map(\.handle))

        let dragger = FilePromiseDragger(model: model)
        let destination = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: destination) }
        for photo in photos {
            let error = await writePromise(dragger, dragger.promiseProvider(for: photo), to: destination.appendingPathComponent(photo.name))
            #expect(error == nil)
            #expect(try Data(contentsOf: destination.appendingPathComponent(photo.name)) == phone.data(atPath: "DCIM/Camera/\(photo.name)"))
        }
    }

    @Test func onlyFilesComeAlongOnADrag() async throws {
        let phone = SimulatedPhone()
        let model = makeModel(phone: phone)
        model.start()
        defer { Task { await model.stop() } }
        _ = await waitConnected(model)

        // DCIM only holds folders; selecting all of them still carries nothing on a drag.
        await model.open(try #require(model.entries.first { $0.name == "DCIM" }))
        #expect(!model.entries.isEmpty)
        model.selection = Set(model.entries.map(\.handle))
        #expect(FilePromiseDragger.draggableEntries(model.entries, selection: model.selection).isEmpty)

        // Download holds only files; selecting all of them carries all of them.
        await model.popTo(0)
        await model.open(try #require(model.entries.first { $0.name == "Download" }))
        model.selection = Set(model.entries.map(\.handle))
        #expect(model.entries.count == 3)
        #expect(FilePromiseDragger.draggableEntries(model.entries, selection: model.selection).count == 3)
    }

    /// Picking a file readies its picture in the background, so the drag can show real photos.
    @Test func pickingAFileFetchesItsPictureForTheDragCards() async throws {
        let phone = SimulatedPhone()
        let model = makeModel(phone: phone)
        model.start()
        defer { Task { await model.stop() } }
        _ = await waitConnected(model)
        try await openCamera(model)
        let photo = try #require(model.entries.first { $0.name == "IMG_0001.jpg" })

        model.selection = [photo.handle]
        let fetched = await eventually { model.thumbnail(for: photo) }
        let image = try #require(fetched)
        #expect(image.size.width > 0 && image.size.height > 0)
    }

    /// The list fetches its own pictures while nothing is picked: every image in the folder
    /// ends up with one, and the movie keeps its icon, since phones don't offer a frame for
    /// their movies here and the app doesn't start big reads to invent one.
    @Test func theListFetchesPicturesForItsImagesWithoutBeingPicked() async throws {
        let phone = SimulatedPhone()
        let model = makeModel(phone: phone)
        model.start()
        defer { Task { await model.stop() } }
        _ = await waitConnected(model)
        try await openCamera(model)
        #expect(model.selection.isEmpty)

        let photo = try #require(model.entries.first { $0.name == "IMG_0001.jpg" })
        let first = await eventually { model.thumbnail(for: photo) }
        #expect(try #require(first).size.width > 0)

        let all = await eventually {
            model.entries.filter(\.isImage).allSatisfy { model.thumbnail(for: $0) != nil }
        }
        #expect(all)

        let video = try #require(model.entries.first(where: { $0.isVideo }))
        #expect(video.info.thumbSize == 0)
        #expect(model.thumbnail(for: video) == nil)
    }

    // MARK: Decoding the pictures

    /// The start of a big photo holds its embedded thumbnail whole but the picture itself
    /// only in part — and scaling a part-decoded picture fills everything undecoded with
    /// grey, which is what grey squares in the list were. Data that is only the start of a
    /// file must decode from the embedded thumbnail, and come out looking like the whole
    /// picture.
    @Test func theStartOfABigPhotoDecodesFromItsEmbeddedThumbnailNotAGreyHalf() throws {
        let full = Self.makeBigJPEG(hue: 0.55)
        #expect(full.count > 96_000)    // big enough that a 48 KB prefix cuts the picture mid-scan
        let prefix = Data(full.prefix(48_000))

        let reference = try #require(AppModel.downsampledImage(from: full, fromFileStart: false))
        let fromStart = try #require(AppModel.downsampledImage(from: prefix, fromFileStart: true))

        // Sampled colours of the start-of-file decode match the whole-file decode: nothing
        // was filled in with grey. Points are fractions of the picture, since the thumbnail
        // keeps the photo's shape (96 × 72, not 96 × 96).
        for fraction in [CGPoint(x: 0.125, y: 0.5), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.875, y: 0.875)] {
            let expected = Self.color(atFraction: fraction, in: reference)
            let actual = Self.color(atFraction: fraction, in: fromStart)
            #expect(abs(expected.red - actual.red) < 0.25)
            #expect(abs(expected.green - actual.green) < 0.25)
            #expect(abs(expected.blue - actual.blue) < 0.25)
        }
    }

    /// A big, richly coloured photo: rich so JPEG can't shrink it under the prefix, big so
    /// the prefix cuts it mid-scan, with a thumbnail embedded the way cameras do.
    private static func makeBigJPEG(hue: CGFloat) -> Data {
        let width = 2400, height = 1800
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let colors = [
            CGColor(red: hue, green: 0.7, blue: 1 - hue, alpha: 1),
            CGColor(red: 1 - hue, green: 0.3, blue: hue, alpha: 1),
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: width, y: height), options: [])
        }
        let image = context.makeImage()!
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil)!
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 1.0,
            kCGImageDestinationEmbedThumbnail: true,
            // This SDK's Swift overlay doesn't expose the constant; the name is the key.
            "kCGImageDestinationThumbnailMaxPixelSize" as CFString: 160,
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        CGImageDestinationFinalize(destination)
        return output as Data
    }

    /// Reads one pixel of the picture, sRGB 0–1. The fraction is of the picture's own size,
    /// so a 96 × 72 thumbnail samples as safely as a square one.
    private static func color(atFraction fraction: CGPoint, in image: NSImage) -> (red: Double, green: Double, blue: Double) {
        let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let width = cg.width, height = cg.height
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(
            data: &buffer, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        let x = min(width - 1, max(0, Int(fraction.x * Double(width))))
        let y = min(height - 1, max(0, Int(fraction.y * Double(height))))
        let offset = (y * width + x) * 4
        return (Double(buffer[offset]) / 255, Double(buffer[offset + 1]) / 255, Double(buffer[offset + 2]) / 255)
    }

    @Test func theSaveMenuNamesWhatIsSelected() {
        #expect(AppModel.saveMenuTitle(count: 1, firstName: "IMG_0001.jpg") == "Save “IMG_0001.jpg” to Folder…")
        #expect(AppModel.saveMenuTitle(count: 3, firstName: nil) == "Save 3 Files to Folder…")
        #expect(AppModel.saveMenuTitle(count: 0, firstName: nil) == "Save Everything in This Folder…")
    }

    // MARK: Pre-selecting files, and downloading exactly what a menu named

    /// The reported bug: a second single-file download must not deliver the first file again.
    @Test func twoDownloadsInARowEachLandTheirOwnFile() async throws {
        let phone = SimulatedPhone()
        let model = makeModel(phone: phone)
        model.start()
        defer { Task { await model.stop() } }
        _ = await waitConnected(model)
        try await openCamera(model)
        let first = try #require(model.entries.first { $0.name == "IMG_0001.jpg" })
        let second = try #require(model.entries.first { $0.name == "IMG_0002.jpg" })

        let destination = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: destination) }

        model.selection = [first.handle]
        await model.downloadSelection(to: destination)
        _ = await model.waitUntilTransfersFinish()

        model.selection = [second.handle]
        await model.downloadSelection(to: destination)
        _ = await model.waitUntilTransfersFinish()

        #expect(try Data(contentsOf: destination.appendingPathComponent("IMG_0001.jpg")) == phone.data(atPath: "DCIM/Camera/IMG_0001.jpg"))
        #expect(try Data(contentsOf: destination.appendingPathComponent("IMG_0002.jpg")) == phone.data(atPath: "DCIM/Camera/IMG_0002.jpg"))
    }

    /// The context menu names the rows it was invoked on, and macOS doesn't fold those into
    /// the List's selection — so the download has to take the handles the menu was given,
    /// even when the List still holds an older pick.
    @Test func aDownloadHonoursTheHandlesTheMenuWasInvokedOn() async throws {
        let phone = SimulatedPhone()
        let model = makeModel(phone: phone)
        model.start()
        defer { Task { await model.stop() } }
        _ = await waitConnected(model)
        try await openCamera(model)
        let first = try #require(model.entries.first { $0.name == "IMG_0001.jpg" })
        let second = try #require(model.entries.first { $0.name == "IMG_0002.jpg" })

        // The list still holds the previous pick; the menu was invoked on the second file.
        model.selection = [first.handle]
        let destination = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: destination) }
        await model.downloadSelection(to: destination, handles: [second.handle])
        _ = await model.waitUntilTransfersFinish()

        let landed = try Data(contentsOf: destination.appendingPathComponent("IMG_0002.jpg"))
        #expect(landed == phone.data(atPath: "DCIM/Camera/IMG_0002.jpg"))
        #expect(!FileManager.default.fileExists(atPath: destination.appendingPathComponent("IMG_0001.jpg").path))
    }

    /// Pre-selecting several files downloads them all as one queued batch, each landing with
    /// its own bytes.
    @Test func severalSelectedFilesDownloadAsOneQueue() async throws {
        let phone = SimulatedPhone()
        let model = makeModel(phone: phone)
        model.start()
        defer { Task { await model.stop() } }
        _ = await waitConnected(model)
        try await openCamera(model)
        let picked = Array(model.entries.filter { !$0.isDirectory }.prefix(3))
        #expect(picked.count == 3)
        model.selection = Set(picked.map(\.handle))
        #expect(model.selectedEntries.count == 3)
        #expect(model.selectionSummary.hasPrefix("3 selected"))

        let destination = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: destination) }
        await model.downloadSelection(to: destination)
        _ = await model.waitUntilTransfersFinish()
        // The model mirrors the queue from its own task, so give the mirror a moment to show
        // all three as finished.
        let settled = await eventually {
            model.queueItems.count == 3 && model.queueItems.allSatisfy { $0.state.finishedMessage != nil }
        }
        #expect(settled)

        for entry in picked {
            let landed = try Data(contentsOf: destination.appendingPathComponent(entry.name))
            #expect(landed == phone.data(atPath: ["DCIM", "Camera", entry.name].joined(separator: "/")))
        }
    }

    // MARK: The standard multi-selection picks

    /// Select All picks every file and folder on screen, and the strip's summary follows.
    @Test func selectAllPicksEverythingOnScreen() async throws {
        let phone = SimulatedPhone()
        let model = makeModel(phone: phone)
        model.start()
        defer { Task { await model.stop() } }
        _ = await waitConnected(model)
        try await openCamera(model)
        #expect(model.entries.count == 11)

        // One file picked first, the way ⌘-clicking would leave things, then Select All.
        model.selection = [model.entries[0].handle]
        model.selectAllVisible()
        #expect(model.selection == Set(model.entries.map(\.handle)))
        #expect(model.selectionSummary.hasPrefix("11 selected"))

        // On the places screen there is nothing to pick, and Select All leaves it alone.
        await model.goUp()
        model.browseMode = .simple
        let onPlaces = await eventually { model.showingPlaces && !model.places.isEmpty }
        #expect(onPlaces)
        model.selectAllVisible()
        #expect(model.selection.isEmpty)
    }

    /// With nothing picked, saving copies the whole folder — the behaviour the pick hint
    /// in the strip promises.
    @Test func downloadingWithNothingPickedCopiesEverythingOnScreen() async throws {
        let phone = SimulatedPhone()
        let model = makeModel(phone: phone)
        model.start()
        defer { Task { await model.stop() } }
        _ = await waitConnected(model)
        try await openCamera(model)
        #expect(model.selection.isEmpty)

        let destination = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: destination) }
        await model.downloadSelection(to: destination)
        _ = await model.waitUntilTransfersFinish()

        let landed = try FileManager.default.contentsOfDirectory(atPath: destination.path)
        #expect(Set(landed) == Set(model.entries.map(\.name)))
        for entry in model.entries {
            #expect(try Data(contentsOf: destination.appendingPathComponent(entry.name)) == phone.data(atPath: ["DCIM", "Camera", entry.name].joined(separator: "/")))
        }
    }

    // MARK: Apple's photo importer standing down

    /// A transport the phone "lets" nobody open the first time, as when Apple's importer has
    /// just grabbed it; from the second attempt on, it opens.
    private final class BusyThenOpen: @unchecked Sendable {
        private let lock = NSLock()
        private var busy = true
        private let phone: SimulatedPhone

        init(phone: SimulatedPhone) { self.phone = phone }

        func makeTransport() throws -> any MTPTransport {
            lock.lock()
            defer { lock.unlock() }
            if busy {
                busy = false
                throw MTPTransportError.busy
            }
            return phone.makeTransport() as any MTPTransport
        }
    }

    private func makeHeldPhoneModel(phone: SimulatedPhone, opening: PhoneConnector.Opening) -> AppModel {
        let source = ScriptedDeviceSource(
            devices: [.pretendPhone(registryID: 40, openIn: ["pid 999999, ptpcamerad"])],
            delivery: .immediate
        )
        let model = AppModel(
            monitor: source,
            opening: opening,
            photoIndexStore: PhotoIndexStore(fileURL: makeTemporaryDirectory().appendingPathComponent("photos.json")),
            // Own defaults, so the tests that flip the stand-down switch don't touch each
            // other's, or the machine's.
            defaults: UserDefaults(suiteName: "standdown-\(UUID().uuidString)")!,
            log: log
        )
        model.browseMode = .advanced
        return model
    }

    /// The point of the automatic stand-down: plug an Android phone in while Apple's
    /// importer is holding it, and MacCopy asks the importer to stop, then opens the phone
    /// without anyone having to press anything.
    @Test func anImporterGrabbingThePhoneIsAskedToStandDown() async throws {
        let phone = SimulatedPhone()
        let attempts = BusyThenOpen(phone: phone)
        let model = makeHeldPhoneModel(
            phone: phone,
            opening: PhoneConnector.Opening(transport: { _ in try attempts.makeTransport() })
        )
        model.start()
        defer { Task { await model.stop() } }

        let connected = await waitConnected(model)
        #expect(connected)
        #expect(model.lastStoodDownImporter == "Apple's photo-import service")
    }

    /// With the stand-down switched off, the importer is left alone and the phone stays
    /// held, as before this behaviour existed.
    @Test func withTheStandDownSwitchedOffTheImporterIsLeftAlone() async throws {
        let phone = SimulatedPhone()
        let model = makeHeldPhoneModel(
            phone: phone,
            opening: PhoneConnector.Opening(transport: { _ in throw MTPTransportError.busy })
        )
        model.autoStandDownPhotoImporter = false
        model.start()
        defer { Task { await model.stop() } }

        let diagnosed = await eventually { model.diagnosis.issues.contains { $0.id.hasPrefix("held-") } }
        #expect(diagnosed)
        #expect(model.lastStoodDownImporter == nil)
    }

    /// Disabling the importer for good is a two-step affair: the ask waits for the person
    /// to confirm what it costs, and backing out leaves everything as it was. (The change
    /// itself touches launchctl on the real machine, so it stays out of the tests — it has
    /// been proven there by hand.)
    @Test func disablingTheImporterWaitsForConfirmation() {
        let phone = SimulatedPhone()
        let model = makeModel(phone: phone)
        #expect(model.askingToDisablePhotoImporter == false)

        model.requestDisablePhotoImporter()
        #expect(model.askingToDisablePhotoImporter)

        model.cancelDisablePhotoImporter()
        #expect(model.askingToDisablePhotoImporter == false)
        #expect(model.photoImportDaemonDisabled != true)
    }

    /// Brave — or any plain app — holding the phone waits for the person: the automatic ask
    /// is only ever for Apple's import service, and quitting happens only at their click.
    /// (This holder isn't running, so the quit is declined outright.)
    @Test func aPlainAppHoldingThePhoneIsLeftForThePersonToQuit() async throws {
        let phone = SimulatedPhone()
        let source = ScriptedDeviceSource(
            devices: [.pretendPhone(registryID: 41, openIn: ["pid 999998, Brave"])],
            delivery: .immediate
        )
        let model = AppModel(
            monitor: source,
            opening: PhoneConnector.Opening(transport: { _ in throw MTPTransportError.busy }),
            photoIndexStore: PhotoIndexStore(fileURL: makeTemporaryDirectory().appendingPathComponent("photos.json")),
            defaults: UserDefaults(suiteName: "standdown-\(UUID().uuidString)")!,
            log: log
        )
        model.browseMode = .advanced
        model.start()
        defer { Task { await model.stop() } }

        let diagnosed = await eventually { model.diagnosis.issues.contains { $0.id.hasPrefix("held-41-") } }
        #expect(diagnosed)

        model.quitHolder(DeviceHolder(pid: 999_998, processName: "Brave"))
        #expect(model.lastStoodDownImporter == nil)
        #expect(!log.snapshot().contains { $0.message.contains("to quit") })
    }

    // MARK: Simple mode: places

    @Test func simpleModeOffersThePlacesThisPhoneHas() async throws {
        let phone = SimulatedPhone()
        let model = makeModel(phone: phone)
        model.browseMode = .simple
        model.start()
        defer { Task { await model.stop() } }
        _ = await eventually { !model.places.isEmpty }

        // The simulated phone has DCIM/Camera, Pictures/Screenshots, Download and Music —
        // but no Documents or Movies, so those places are not offered.
        #expect(Set(model.places.map(\.name)) == ["Photos", "Screenshots", "Downloads", "Music"])
        #expect(model.showingPlaces)

        let photos = try #require(model.places.first { $0.name == "Photos" })
        #expect(photos.route == ["DCIM", "Camera"])
        await model.openPlace(photos)
        #expect(model.currentFolderRoute == ["DCIM", "Camera"])
        #expect(!model.showingPlaces)
        #expect(model.entries.count == 11)    // the camera roll
        #expect(model.breadcrumb == ["Internal shared storage", "Photos"])

        // Back to the places screen, then into all folders.
        await model.goUp()
        #expect(model.showingPlaces)
        model.browseMode = .advanced
        await eventually { model.entries.first { $0.name == "DCIM" } }
        #expect(!model.showingPlaces)
        #expect(Set(model.entries.map(\.name)) == ["DCIM", "Download", "Music", "Pictures"])
    }

    @Test func aDownloadFromAPlaceKeepsThePhonesOwnPaths() async throws {
        let phone = SimulatedPhone()
        let model = makeModel(phone: phone)
        model.browseMode = .simple
        model.start()
        defer { Task { await model.stop() } }
        _ = await eventually { !model.places.isEmpty }

        let photos = try #require(model.places.first { $0.name == "Photos" })
        await model.openPlace(photos)
        let photo = try #require(model.entries.first { $0.name == "IMG_0001.jpg" })
        model.selection = [photo.handle]

        let destination = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: destination) }
        await model.downloadSelection(to: destination)
        _ = await model.waitUntilTransfersFinish()
        // A selected file lands by its own name (whole-folder downloads keep the phone's
        // layout), and its bytes match what the phone has.
        let landed = destination.appendingPathComponent("IMG_0001.jpg")
        #expect(FileManager.default.fileExists(atPath: landed.path))
        #expect((try? Data(contentsOf: landed)) == phone.data(atPath: "DCIM/Camera/IMG_0001.jpg"))
    }

    @Test func aPlaceCanBePointedAtAnotherFolder() async throws {
        let phone = SimulatedPhone()
        let model = makeModel(phone: phone)
        model.browseMode = .simple
        model.start()
        defer { Task { await model.stop() } }
        _ = await eventually { !model.places.isEmpty }
        defer { model.resetAllPlaceRoutes() }

        await model.beginFolderPicker(for: .downloads)
        #expect(model.choosingFolderFor == .downloads)
        #expect(model.pickerRoute.isEmpty)
        #expect(Set(model.pickerFolders.map(\.name)) == ["DCIM", "Download", "Music", "Pictures"])

        await model.pickerEnter(try #require(model.pickerFolders.first { $0.name == "DCIM" }))
        await model.pickerEnter(try #require(model.pickerFolders.first { $0.name == "Camera" }))
        await model.choosePickerFolder()
        let repointed = await eventually {
            model.places.first { $0.name == "Downloads" && $0.route == ["DCIM", "Camera"] }
        }
        #expect(repointed != nil)

        model.resetPlaceRoute(for: .downloads)
        let restored = await eventually {
            model.places.first { $0.name == "Downloads" && $0.route == ["Download"] }
        }
        #expect(restored != nil)
    }

    @Test func theScreenBackendAndTheAdbPathAreKeptBetweenRuns() throws {
        // Own defaults, so the machine's real choice isn't touched.
        let suite = "screen-backend-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let model = AppModel(
            monitor: ScriptedDeviceSource(devices: [], delivery: .immediate),
            photoIndexStore: PhotoIndexStore(fileURL: makeTemporaryDirectory().appendingPathComponent("photos.json")),
            defaults: defaults,
            log: log
        )

        // Automatic, with adb wherever it likes: the defaults.
        #expect(model.screenBackend == .automatic)
        #expect(model.adbPath.isEmpty)
        #expect(!model.screenFallbackEngaged)

        model.screenBackend = .adb
        model.adbPath = "/opt/homebrew/bin/adb"

        // A model made afterwards reads the same choices back.
        let again = AppModel(
            monitor: ScriptedDeviceSource(devices: [], delivery: .immediate),
            photoIndexStore: PhotoIndexStore(fileURL: makeTemporaryDirectory().appendingPathComponent("photos.json")),
            defaults: defaults,
            log: log
        )
        #expect(again.screenBackend == .adb)
        #expect(again.adbPath == "/opt/homebrew/bin/adb")

        // A choice made in settings is a fresh start for the built-in stack, whatever the
        // choice: the fallback is forgotten along with it.
        DefaultsScreenFallbackMemory(defaults: defaults).engage()
        model.screenBackend = .builtIn
        #expect(!model.screenFallbackEngaged)
        #expect(defaults.bool(forKey: DefaultsScreenFallbackMemory.key) == false)
    }

    @Test func aFallbackTheCaptureFoundOutAboutReachesTheSettings() async throws {
        let defaults = UserDefaults(suiteName: "screen-fallback-\(UUID().uuidString)")!
        let model = AppModel(
            monitor: ScriptedDeviceSource(devices: [], delivery: .immediate),
            photoIndexStore: PhotoIndexStore(fileURL: makeTemporaryDirectory().appendingPathComponent("photos.json")),
            defaults: defaults,
            log: log
        )
        #expect(!model.screenFallbackEngaged)

        // The state a capture can change from wherever it runs, mirrored where the settings
        // can see it, and cleared the same way.
        model.screenFallback.engage()
        let reached = await eventually { model.screenFallbackEngaged }
        #expect(reached)

        model.retryBuiltinScreen()
        #expect(!model.screenFallbackEngaged)
    }

    @Test func theCarriedAdbIsShownAndItsUpdateIsOfferedAndInstalled() async throws {
        // What MacCopy has "downloaded" already, in a folder of the test's own: 37.0.3.
        let home = makeTemporaryDirectory()
        let downloaded = home.appendingPathComponent("MacCopy/platform-tools", isDirectory: true)
        try FileManager.default.createDirectory(at: downloaded, withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: downloaded.appendingPathComponent("adb"))
        try Data("Pkg.Revision=37.0.3\n".utf8).write(to: downloaded.appendingPathComponent("source.properties"))

        // Google offers 38.1.0, both the manifest and the zip served from a table, so the
        // whole flow — quiet check at launch, offer, download — never leaves the machine.
        let zipURL = URL(string: "https://dl.google.com/android/repository/platform-tools_r38.1.0-darwin.zip")!
        let responses: [String: Data] = [
            ADBUpdater.manifestURL.absoluteString: Data(Self.adbManifest.utf8),
            zipURL.absoluteString: try Self.fixtureADBZip(revision: "38.1.0"),
        ]
        let updater = ADBUpdater(log: log, fetch: { request in
            if request.httpMethod == "HEAD" {
                return (nil, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Last-Modified": "Thu, 19 Nov 2026 19:01:07 GMT"])!)
            }
            guard let data = responses[request.url?.absoluteString ?? ""] else {
                return (Data(), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
            }
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, downloadedRoot: downloaded.path)

        let model = AppModel(
            monitor: ScriptedDeviceSource(devices: [], delivery: .immediate),
            photoIndexStore: PhotoIndexStore(fileURL: makeTemporaryDirectory().appendingPathComponent("photos.json")),
            defaults: UserDefaults(suiteName: "adb-\(UUID().uuidString)")!,
            log: log,
            adbUpdater: updater
        )
        // The carried line is read at construction, updater or no updater.
        #expect(model.carriedADB?.revision == "37.0.3")
        #expect(model.adbUpdate == nil && model.adbUpdateState == .idle)

        model.start()
        defer { Task { await model.stop() } }
        // The quiet check at launch finds the newer one and offers it; nothing downloads
        // by itself.
        #expect(await eventually { model.adbUpdate?.revision == "38.1.0" })
        #expect(model.carriedADB?.revision == "37.0.3")

        // The person asks: the newer one is installed, the offer is cleared, and what's in
        // use is now the new one.
        await model.downloadADBUpdate()
        #expect(model.adbUpdateState == .idle)
        #expect(model.adbUpdate == nil)
        #expect(model.carriedADB?.revision == "38.1.0")
    }

    /// A manifest in Google's shape, naming 38.1.0 for the Mac.
    private static let adbManifest = """
    <?xml version="1.0" encoding="UTF-8"?>
    <sdk:sdk-repository
        xmlns:sdk="http://schemas.android.com/repository/android/generic/09">
      <sdk:remotePackage path="platform-tools">
        <sdk:revision><sdk:major>38</sdk:major><sdk:minor>1</sdk:minor><sdk:micro>0</sdk:micro></sdk:revision>
        <sdk:archives>
          <sdk:archive><sdk:host-os>macosx</sdk:host-os><sdk:url>platform-tools_r38.1.0-darwin.zip</sdk:url></sdk:archive>
        </sdk:archives>
      </sdk:remotePackage>
    </sdk:sdk-repository>
    """

    /// A platform-tools zip whose adb is a runnable script saying it is `revision`.
    private static func fixtureADBZip(revision: String) throws -> Data {
        let staging = makeTemporaryDirectory()
        let folder = staging.appendingPathComponent("platform-tools", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let adb = folder.appendingPathComponent("adb")
        try Data("#!/bin/sh\necho \"Android Debug Bridge version \(revision)\"\n".utf8).write(to: adb)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: adb.path)
        try Data("Pkg.Revision=\(revision)\n".utf8).write(to: folder.appendingPathComponent("source.properties"))
        try Data("Apache License 2.0\n".utf8).write(to: folder.appendingPathComponent("NOTICE.txt"))
        let zip = staging.appendingPathComponent("fixture.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        // The staging folder is archived, so the zip carries platform-tools as an entry,
        // the way Google's does.
        process.arguments = ["-c", "-k", staging.path, zip.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            Issue.record("the fixture zip failed to build")
            return Data()
        }
        return try Data(contentsOf: zip)
    }
}

extension TransferState {
    /// A short line for assertions: what a finished transfer says happened.
    var finishedMessage: String? {
        switch self {
        case .finished(.copied(let bytes, _)): return "\(bytes) bytes"
        case .finished(.replaced(let bytes, _)): return "\(bytes) bytes"
        default: return nil
        }
    }
}
