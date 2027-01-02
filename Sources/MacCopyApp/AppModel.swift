import AppKit
import ImageIO
import Observation
import ServiceManagement

import MTPKit
import StitchKit
import SupportKit
import TransferKit

/// Everything the MacCopy window shows: the connection, the phone's folders, the transfers and
/// the photo import. Runs against the real USB bus, or a scripted phone in tests.
@MainActor
@Observable
public final class AppModel {
    // MARK: Connection

    private let connector: PhoneConnector
    private let queue: TransferQueue
    private let photoIndexStore: PhotoIndexStore
    let log: DiagnosticsLog
    /// Pictures of the phone's screen: one, or a whole conversation by swiping back to its start.
    public let screenCapture: ScreenCaptureController
    private var connectorTask: Task<Void, Never>?
    private var queueTask: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    private var lastSession: PhoneSession?

    public private(set) var link: PhoneConnector.Link = .disconnected
    public private(set) var devices: [USBDevice] = []
    public private(set) var diagnosis = ConnectionDiagnosis(issues: [.noPhoneFound], isReady: false, headline: "No phone found.")
    /// Set when the person asks for diagnostics, so the window can offer a fresh report.
    public private(set) var importNote: String?
    public var showingDiagnostics = false
    public var dropTargeted = false
    /// Set while a drag out of the window to Finder is under way, so the window's own
    /// drop-for-uploading doesn't mistake that drop for files coming in.
    public var isDraggingOut = false
    public private(set) var diagnosticsSavedTo: URL?
    public private(set) var loginEnabled = false

    // MARK: Browsing

    public private(set) var storages: [PhoneStorage] = []
    public var selectedStorage: UInt32?
    /// The folders gone into, from the storage's root down to the one on screen. Each entry
    /// carries its own route, so a place called "Photos" can mean "DCIM/Camera".
    public private(set) var path: [PathEntry] = []
    /// The files and folders of the listing on screen — never the places of simple mode.
    public private(set) var entries: [PhoneObject] = []
    public private(set) var isListing = false
    public private(set) var listingError: String?
    public var selection: Set<UInt32> = [] {
        // Every way the selection changes ends here, so the pictures for the drag cards are
        // quietly readied as soon as files are picked.
        didSet { prefetchSelectionThumbnails() }
    }

    // MARK: Places

    /// Simple mode leads with places (Photos, Downloads…); advanced mode lists every folder.
    public var browseMode: BrowseMode {
        didSet {
            guard browseMode != oldValue else { return }
            defaults.set(browseMode.rawValue, forKey: "browseMode")
            path = []
            places = []
            selection = []
            Task { await refresh() }
        }
    }
    /// The places offered in simple mode, resolved against what the phone actually shares.
    public private(set) var places: [PhonePlace] = []
    /// The category whose choose-folder sheet is on screen, if any.
    public private(set) var choosingFolderFor: PlaceCategory?
    /// The folder the choose-folder sheet is showing, as a route from the storage's root.
    public private(set) var pickerRoute: [String] = []
    /// The folders the choose-folder sheet is listing.
    public private(set) var pickerFolders: [PhoneObject] = []
    private let placeCatalog = PlaceCatalog()

    /// Whether the screen is showing the places of simple mode.
    public var showingPlaces: Bool {
        browseMode == .simple && path.isEmpty
    }

    /// What the browser lists: places in simple mode's top level, files and folders otherwise.
    public var browserEntries: [BrowserEntry] {
        showingPlaces ? places.map(BrowserEntry.place) : entries.map(BrowserEntry.file)
    }

    /// The files and folders picked in the list on screen, in listing order.
    public var selectedEntries: [PhoneObject] {
        entries.filter { selection.contains($0.handle) }
    }

    /// Picks every file and folder on screen (the Edit menu's Select All Files). The places
    /// screen of simple mode has nothing to pick.
    public func selectAllVisible() {
        guard !showingPlaces, !entries.isEmpty else { return }
        selection = Set(entries.map(\.handle))
    }

    /// "3 selected · 125.4 MB" for the selection strip. With any picked file's size unknown,
    /// just the count is shown, since one unknown makes the total unknown too.
    public var selectionSummary: String {
        let chosen = selectedEntries
        guard !chosen.isEmpty else { return "" }
        guard chosen.allSatisfy(\.isSizeKnown) else {
            return chosen.count == 1 ? "1 selected" : "\(chosen.count) selected"
        }
        let total = chosen.reduce(UInt64(0)) { $0 + $1.size }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return "\(chosen.count) selected · \(formatter.string(fromByteCount: Int64(total)))"
    }

    /// The folder's chain of names from the storage's root: where transfers come from and go.
    public var currentFolderRoute: [String] {
        path.last?.route ?? []
    }

    /// A stable label for the attached phone, so place choices are remembered per phone.
    private var phoneLabel: String {
        let device = link.device
        return PhotoIndex.phoneLabel(
            vendorID: device?.vendorID ?? 0,
            productID: device?.productID ?? 0,
            model: session?.info.model ?? "",
            serial: device?.serial ?? session?.info.serialNumber ?? ""
        )
    }

    // MARK: Transfers

    public private(set) var queueItems: [QueueEntry] = []
    public private(set) var phoneIsFull = false

    // MARK: Settings

    public var downloadsPolicy: CollisionPolicy = .keepBoth {
        didSet { Task { await queue.updatePolicies(downloads: downloadsPolicy) } }
    }
    public var uploadsPolicy: CollisionPolicy = .keepBoth {
        didSet { Task { await queue.updatePolicies(uploads: uploadsPolicy) } }
    }
    public var importVideos = true
    /// The app service error, if asking to open at login was refused.
    public var loginError: String?

    // MARK: Apple's photo importer

    /// The switches that keep Apple's photo importer (ptpcamerad) from claiming the phone.
    private let photoImportClaiming = PhotoImportClaiming()

    /// Whether Apple's photo importer still claims phones as they're plugged in.
    public private(set) var photoImportClaimsAtPlugIn = true
    /// Whether the importer's daemon is kept from running at all. Nil when it can't be told.
    public private(set) var photoImportDaemonDisabled: Bool?
    /// What macOS said when asked to change the importer, if it refused.
    public private(set) var photoImportError: String?

    /// Reads what Apple's photo importer is currently set to do.
    public func refreshPhotoImportState() {
        photoImportClaimsAtPlugIn = photoImportClaiming.claimsAtPlugIn
        photoImportDaemonDisabled = photoImportClaiming.daemonDisabled
    }

    /// Whether MacCopy asks Apple's photo-import service to stand down whenever it grabs
    /// the phone, rather than waiting to be told. On by default.
    public var autoStandDownPhotoImporter = true {
        didSet {
            guard autoStandDownPhotoImporter != oldValue else { return }
            defaults.set(autoStandDownPhotoImporter, forKey: "autoStandDownPhotoImporter")
        }
    }

    // MARK: Screenshots

    /// How the phone's screen is read: MacCopy's own stack, the adb command, or MacCopy's own
    /// stack with the adb command for a phone that keeps asking to be allowed. Kept in the
    /// defaults, like the rest.
    public var screenBackend = ScreenBackend.automatic {
        didSet {
            guard screenBackend != oldValue else { return }
            defaults.set(screenBackend.rawValue, forKey: "screenBackend")
            // A choice made here is a fresh start for the built-in stack, whatever the choice:
            // the phone may have been sorted out since it made the fallback necessary.
            screenFallback.clear()
            screenFallbackEngaged = false
        }
    }
    /// Where the adb command is, when it isn't in one of the usual places. Empty looks in the
    /// usual places. Kept in the defaults.
    public var adbPath = "" {
        didSet {
            guard adbPath != oldValue else { return }
            defaults.set(adbPath, forKey: "adbPath")
        }
    }
    /// Whether the adb command is doing the reading because a phone kept asking to be allowed
    /// and never remembered the answer. Mirrored from the fallback state, so the settings can
    /// say what's in force; what the command-line tool found out is picked up at the next
    /// launch.
    public private(set) var screenFallbackEngaged = false
    /// The fallback state itself, shared with the command-line tool through the defaults.
    let screenFallback: DefaultsScreenFallbackMemory

    // MARK: The carried adb command

    /// The adb command MacCopy carries or has downloaded: its version, and when Google
    /// shipped it. Read once, shown in Settings, and what an update check compares against.
    public private(set) var carriedADB: CarriedADBInfo?
    /// A newer adb Google offers, when the quiet launch check found one.
    public private(set) var adbUpdate: ADBLatest?
    /// Where a download stands, for the button and its spinner.
    public private(set) var adbUpdateState = ADBUpdateState.idle
    /// The update checker. Nil in tests and anywhere the check shouldn't reach the network;
    /// the carried line above is read regardless.
    private let adbUpdater: ADBUpdater?
    private var adbUpdateTask: Task<Void, Never>?

    /// Gives MacCopy's own stack another chance with this phone: the next capture opens it,
    /// rather than going straight to the adb command.
    public func retryBuiltinScreen() {
        screenFallback.clear()
        screenFallbackEngaged = false
    }

    /// Downloads the newer adb Google offers and starts using it. The button in Settings.
    public func downloadADBUpdate() async {
        guard let updater = adbUpdater, let latest = adbUpdate else { return }
        adbUpdateState = .downloading
        do {
            carriedADB = try await updater.install(latest)
            adbUpdate = nil
            adbUpdateState = .idle
            log.info("screen", "The adb command is now \(carriedADB?.description ?? "")")
        } catch {
            adbUpdateState = .failed(error.localizedDescription)
            log.warning("screen", "The adb download didn't work: \(error.localizedDescription)")
        }
    }

    /// What a quiet check found: a newer version is offered, and the settings can say so.
    private func noteADBLatest(_ latest: ADBLatest) {
        let inUse = carriedADB?.revision ?? ""
        if CarriedADB.compareRevision(latest.revision, inUse) > 0 {
            adbUpdate = latest
            log.info("adb", "A newer adb is available: \(latest.revision) (this Mac uses \(inUse.isEmpty ? "none" : inUse))")
        }
    }
    /// The importer MacCopy last asked to stand down, named for the person: shown under
    /// Settings, and read by tests. Nil until an ask has happened this launch.
    public private(set) var lastStoodDownImporter: String?
    /// Pids already asked, so a process is nudged once per plug-in, not in a loop.
    private var stoodDownPids: Set<Int32> = []
    /// The device the current asks belong to. A replug is a fresh device entry, and starts
    /// with a clean slate: the new grab gets its own ask.
    private var stoodDownForRegistryID: UInt64?

    /// When Apple's photo-import service grabs a phone as it's plugged in, nothing else can
    /// open it. Ask the process to leave, and keep after it until it has: the polite
    /// termination first, then the one signal it cannot sit out. A service that leaves this
    /// way is run again by launchd only when something actually needs it, such as an import
    /// started by hand in Photos. One ask per process; the importer's own settings are
    /// never touched; the whole behaviour can be switched off in Settings.
    private func askPhotoImporterToStandDown(on device: USBDevice) {
        guard autoStandDownPhotoImporter else { return }
        if stoodDownForRegistryID != device.registryID {
            stoodDownForRegistryID = device.registryID
            stoodDownPids = []
            lastStoodDownImporter = nil
        }
        let fresh = device.otherHolders
            .filter(\.isApplePhotoImporter)
            .filter { !stoodDownPids.contains($0.pid) }
        for holder in fresh {
            stoodDownPids.insert(holder.pid)
            lastStoodDownImporter = holder.displayName
            log.info("app", "\(holder.displayName) (pid \(holder.pid)) had the phone; asked it to stand down")
        }
        guard !fresh.isEmpty else { return }
        Task { [connector] in
            for holder in fresh {
                let gone = await holder.stopUntilGone()
                if !gone {
                    log.warning("app", "\(holder.displayName) (pid \(holder.pid)) is still there after both asks; the phone will be tried again shortly")
                }
            }
            // The connector retries on its own shortly; with the way cleared, now is soon enough.
            await connector.reconcile()
        }
    }

    /// Asks an app that is holding the phone to quit the normal way, at the person's
    /// choosing, then looks at the bus again. Nothing is ever quit without their say-so, and
    /// only plain apps are offered this — Apple's import service gets the stand-down instead,
    /// since launchd stands behind it.
    public func quitHolder(_ holder: DeviceHolder) {
        guard holder.isQuittableApp else { return }
        log.info("app", "Asking \(holder.displayName) (pid \(holder.pid)) to quit so the phone is free")
        holder.quit()
        Task { [connector] in
            // An app takes a moment to go through its own quit; look once soon, and let the
            // connector's own retries cover the rest.
            try? await Task.sleep(for: .milliseconds(800))
            await connector.reconcile()
        }
    }

    /// Stops Apple's photo importer from claiming phones as they're plugged in (or lets it
    /// again); while stopping it, asks a scanner holding the phone right now to stand down.
    public func setPhotoImportAutoGrab(_ allowed: Bool) {
        photoImportClaiming.setClaimsAtPlugIn(allowed)
        photoImportError = nil
        if !allowed, let device = link.device {
            for holder in device.otherHolders where holder.isApplePhotoImporter {
                holder.stop()
            }
        }
        refreshPhotoImportState()
        updateDiagnosis()
    }

    /// Keeps the importer's daemon from running at all (`true`), or lets it run again (`false`).
    public func setPhotoImportDaemonDisabled(_ disabled: Bool) {
        photoImportError = nil
        if case .failure(let refusal) = photoImportClaiming.setDaemonDisabled(disabled) {
            photoImportError = "macOS refused the change: \(refusal.message)"
        }
        refreshPhotoImportState()
        updateDiagnosis()
    }

    /// Set between the person asking to disable Apple's photo importer for good and their
    /// confirming what that costs: until it's switched back on, Photos and Image Capture
    /// can't import from any camera.
    public var askingToDisablePhotoImporter = false

    /// Starts the disabling of Apple's photo importer, which waits for confirmation.
    public func requestDisablePhotoImporter() {
        askingToDisablePhotoImporter = true
    }

    /// Confirms it: the importer is stopped and kept from running again.
    public func performDisablePhotoImporter() {
        askingToDisablePhotoImporter = false
        setPhotoImportDaemonDisabled(true)
    }

    /// Backs out: everything stays as it was.
    public func cancelDisablePhotoImporter() {
        askingToDisablePhotoImporter = false
    }

    // MARK: New photos

    public struct ImportPlan: Identifiable {
        public let id = UUID()
        public let candidates: [NewPhotos.Candidate]
        public var destination: URL?
        public var addToPhotos = true
        /// A label for the phone, so the index can remember what came from where.
        public let phoneLabel: String
    }

    public private(set) var importPlan: ImportPlan?
    public private(set) var isScanningForNewPhotos = false

    public var session: PhoneSession? { link.session }

    /// The release's date, shown in the app and written into diagnostics: from the bundle when
    /// the app has been assembled into one, otherwise the date this source is at. Versions are
    /// dates — the next release is simply whatever day it ships.
    static let version: String = {
        let info = Bundle.main.infoDictionary
        guard Bundle.main.bundleURL.pathExtension == "app",
              let number = info?["CFBundleShortVersionString"] as? String, !number.isEmpty else {
            return "2027.01.01.10"
        }
        return number
    }()

    private let defaults: UserDefaults

    public init(
        monitor: any DeviceWatching = USBMonitor(),
        opening: PhoneConnector.Opening = .iokit,
        photoIndexStore: PhotoIndexStore = .standard(),
        defaults: UserDefaults = .standard,
        log: DiagnosticsLog = .shared,
        screenCapture: ScreenCaptureController? = nil,
        adbUpdater: ADBUpdater? = nil
    ) {
        self.log = log
        self.photoIndexStore = photoIndexStore
        self.defaults = defaults
        // The fallback state and the settings the screen source reads both live in the
        // defaults, so the app, its settings window and the command-line tool all see one
        // answer without anyone holding a pointer to anyone else.
        let fallback = DefaultsScreenFallbackMemory(defaults: defaults)
        self.screenFallback = fallback
        self.screenCapture = screenCapture ?? ScreenCaptureController(source: ScreenSource(
            log: log,
            backend: { ScreenBackend(rawValue: defaults.string(forKey: "screenBackend") ?? "") ?? .automatic },
            adbPath: {
                let path = defaults.string(forKey: "adbPath") ?? ""
                return path.isEmpty ? nil : path
            },
            memory: fallback
        ), log: log)
        self.queue = TransferQueue(log: log)
        self.connector = PhoneConnector(monitor: monitor, opening: opening, log: log)
        browseMode = BrowseMode(rawValue: defaults.string(forKey: "browseMode") ?? "") ?? .simple
        autoStandDownPhotoImporter = (defaults.object(forKey: "autoStandDownPhotoImporter") as? Bool) ?? true
        screenBackend = ScreenBackend(rawValue: defaults.string(forKey: "screenBackend") ?? "") ?? .automatic
        adbPath = defaults.string(forKey: "adbPath") ?? ""
        screenFallbackEngaged = fallback.engaged
        self.adbUpdater = adbUpdater
        // The carried adb's identity is read locally, updater or not, so Settings can name
        // what's in use even where the check for a newer one never runs.
        carriedADB = adbUpdater?.carriedOrDownloadedInfo() ?? CarriedADB.preferredInfo()
        // The settings stay in step with what a capture finds out, whichever tool found it.
        fallback.observe { engaged in
            Task { @MainActor [weak self] in self?.screenFallbackEngaged = engaged }
        }
    }

    public func setLoginItem(_ wanted: Bool) {
        do {
            if wanted {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginEnabled = wanted
            loginError = nil
        } catch {
            loginError = "macOS refused the change: \(error.localizedDescription)"
            loginEnabled = SMAppService.mainApp.status == .enabled
        }
    }

    // MARK: Start and stop

    public func start() {
        guard connectorTask == nil else { return }
        refreshPhotoImportState()
        // A quiet check, once, for a newer adb than the one carried: nothing shows unless
        // it finds one, and nothing is downloaded until the person asks.
        if let updater = adbUpdater {
            adbUpdateTask = Task { [weak self, updater] in
                guard let latest = try? await updater.latest() else { return }
                await self?.noteADBLatest(latest)
            }
        }
        connectorTask = Task { [weak self] in
            await self?.connector.start()
            // A stream that ends at once, if there's no model left to hand the changes to.
            let changes = self?.connector.changes ?? AsyncStream { $0.finish() }
            for await link in changes {
                guard let self else { break }
                self.apply(link)
            }
        }
        queueTask = Task { [weak self] in
            let updates = self?.queue.updates ?? AsyncStream { $0.finish() }
            for await items in updates {
                guard let self else { break }
                self.queueItems = items
                self.phoneIsFull = items.contains { entry in
                    switch entry.state {
                    case .paused(.phoneFull), .failed(.phoneFull): return true
                    default: return false
                    }
                }
                self.updateDiagnosis()
                self.refreshDockProgress()
                // Thumbnail fetching steps aside while copies run; this is where it starts
                // again, so pictures for the rest of the list arrive once the cable is free.
                let running = items.contains { $0.state.isRunning }
                if self.thumbnailFetchPausedForTransfers, !running {
                    self.prefetchListThumbnails()
                }
                self.thumbnailFetchPausedForTransfers = running
            }
        }
    }

    public func stop() async {
        connectorTask?.cancel()
        connectorTask = nil
        queueTask?.cancel()
        queueTask = nil
        eventTask?.cancel()
        eventTask = nil
        adbUpdateTask?.cancel()
        adbUpdateTask = nil
        await connector.stop()
    }

    // MARK: Reacting to the connection

    private func apply(_ link: PhoneConnector.Link) {
        self.link = link
        // The importer grabbed the phone as it was plugged in. Ask it to stand down before
        // anything else looks at the link, so the person never sees the fight.
        if case .unavailable(let device, .heldByAnotherApp) = link {
            askPhotoImporterToStandDown(on: device)
        }
        if let session = link.session {
            guard session !== lastSession else { return }
            lastSession = session
            resetBrowsing()
            listenForChanges(on: session)
            Task {
                await queue.attach(session)
                await loadStorages()
            }
        } else {
            if lastSession != nil {
                lastSession = nil
                resetBrowsing()
                eventTask?.cancel()
                eventTask = nil
                Task { await queue.detach() }
            }
            devices = (try? USBDevice.list()) ?? []
        }
        updateDiagnosis()
    }

    private func resetBrowsing() {
        storages = []
        selectedStorage = nil
        path = []
        places = []
        entries = []
        selection = []
        listingError = nil
    }

    private func listenForChanges(on session: PhoneSession) {
        eventTask?.cancel()
        eventTask = Task { [weak self] in
            for await _ in session.events {
                guard let self else { break }
                // The phone changed behind the app's back, so what's on screen may be stale.
                await self.refresh()
            }
        }
    }

    private func loadStorages() async {
        guard let session else { return }
        do {
            storages = try await session.storages()
            selectedStorage = storages.first?.id ?? PhoneStorage.primary
            listingError = nil
        } catch {
            listingError = error.localizedDescription
        }
        await refresh()
    }

    // MARK: Browsing

    /// Re-reads what's on screen: the places of simple mode's top level, or the folder listing.
    public func refresh() async {
        guard let session else { return }
        isListing = true
        defer { isListing = false }
        if browseMode == .simple && path.isEmpty {
            await resolvePlaces()
            updateDiagnosis()
            return
        }
        do {
            let folder = try await folder(at: path)
            entries = try await session.list(storage: folder.storageID, parent: folder.handle).sorted(by: Self.comesBefore)
            listingError = nil
            selection.formIntersection(Set(entries.map(\.handle)))
            prefetchListThumbnails()
        } catch {
            listingError = error.localizedDescription
            entries = []
        }
        updateDiagnosis()
    }

    /// Works out which places this phone offers. A category's folder is the one the person
    /// chose, if it's still there; otherwise the first default folder that exists. Categories
    /// with nothing on the phone are simply not offered.
    private func resolvePlaces() async {
        guard let session else { return }
        var resolved: [PhonePlace] = []
        let storage = selectedStorage ?? PhoneStorage.primary
        for category in PlaceCategory.allCases {
            var candidates = placeCatalog.route(for: category, phone: phoneLabel).flatMap { [$0] } ?? []
            candidates += category.defaultCandidates
            for route in candidates {
                guard let object = try? await session.object(atPath: route.joined(separator: "/"), storage: storage),
                      object.isDirectory else { continue }
                resolved.append(PhonePlace(category: category, name: category.name, subtitle: category.subtitle, icon: category.icon, route: route, object: object))
                break
            }
        }
        places = resolved
    }

    /// The folder on screen, or the root of the chosen storage when the app is at the top.
    private func folder(at route: [PathEntry]) async throws -> PhoneObject {
        guard let session else { throw MTPError.notConnected }
        let storage = selectedStorage ?? PhoneStorage.primary
        guard let last = route.last else {
            return try await session.ensureFolder(atPath: "", storage: storage)
        }
        return last.object
    }

    /// Goes into a folder shown on screen.
    public func open(_ entry: PhoneObject) async {
        guard entry.isDirectory else { return }
        path.append(PathEntry(
            object: entry,
            route: currentFolderRoute + [entry.name],
            displayName: entry.name
        ))
        selection = []
        await refresh()
    }

    /// Opens one of the simple-mode places, such as Photos.
    public func openPlace(_ place: PhonePlace) async {
        path = [PathEntry(object: place.object, route: place.route, displayName: place.name)]
        selection = []
        await refresh()
    }

    public func goUp() async {
        guard !path.isEmpty else { return }
        path.removeLast()
        selection = []
        await refresh()
    }

    /// Jumps to a level along the current path; 0 is the storage's root, or the places screen.
    public func popTo(_ index: Int) async {
        guard index <= path.count else { return }
        path = Array(path.prefix(index))
        selection = []
        await refresh()
    }

    public func selectStorage(_ id: UInt32) async {
        guard id != selectedStorage else { return }
        selectedStorage = id
        path = []
        selection = []
        await refresh()
    }

    /// Points a place at a different folder on the phone, remembers the choice for this phone,
    /// and refreshes the places on screen.
    public func setPlaceRoute(for category: PlaceCategory, object: PhoneObject, route: [String]) {
        placeCatalog.setRoute(route, for: category, phone: phoneLabel)
        choosingFolderFor = nil
        Task { await refresh() }
    }

    /// Forgets the chosen folder for a category, returning the place to its default.
    public func resetPlaceRoute(for category: PlaceCategory) {
        placeCatalog.clearRoute(for: category, phone: phoneLabel)
        choosingFolderFor = nil
        Task { await refresh() }
    }

    /// Forgets every chosen folder for this phone.
    public func resetAllPlaceRoutes() {
        placeCatalog.clearAll(phone: phoneLabel)
        Task { await refresh() }
    }

    /// Opens the choose-folder sheet for a category, listing the phone's folders from the root.
    public func beginFolderPicker(for category: PlaceCategory) async {
        choosingFolderFor = category
        pickerRoute = []
        await refreshPickerFolders()
    }

    public func cancelFolderPicker() {
        choosingFolderFor = nil
    }

    /// Goes up a level inside the choose-folder sheet.
    public func pickerGoUp() async {
        guard !pickerRoute.isEmpty else { return }
        pickerRoute.removeLast()
        await refreshPickerFolders()
    }

    /// Goes into a folder inside the choose-folder sheet.
    public func pickerEnter(_ folder: PhoneObject) async {
        pickerRoute.append(folder.name)
        await refreshPickerFolders()
    }

    /// Chooses the folder the picker is showing for the category being configured.
    public func choosePickerFolder() async {
        guard let category = choosingFolderFor, !pickerRoute.isEmpty, let session else { return }
        let object = try? await session.object(atPath: pickerRoute.joined(separator: "/"), storage: selectedStorage ?? PhoneStorage.primary)
        guard let object else { return }
        setPlaceRoute(for: category, object: object, route: pickerRoute)
    }

    private func refreshPickerFolders() async {
        guard let session else { return }
        do {
            let folder = try await session.ensureFolder(atPath: pickerRoute.joined(separator: "/"), storage: selectedStorage ?? PhoneStorage.primary)
            pickerFolders = try await session.list(storage: folder.storageID, parent: folder.handle)
                .filter { $0.isDirectory }
                .sorted(by: Self.comesBefore)
        } catch {
            pickerFolders = []
        }
    }

    /// Names for the breadcrumb, starting with the storage's own name. Places show their
    /// friendly name: "Photos", not "Camera".
    public var breadcrumb: [String] {
        let root = storages.first { $0.id == (selectedStorage ?? PhoneStorage.primary) }?.description ?? "Phone"
        return [root] + path.map(\.displayName)
    }

    /// The popup-menu title for saving files, matched to how many are selected.
    public static func saveMenuTitle(count: Int, firstName: String?) -> String {
        switch count {
        case 1: return "Save “\(firstName ?? "file")” to Folder…"
        case let n where n > 1: return "Save \(n) Files to Folder…"
        default: return "Save Everything in This Folder…"
        }
    }

    private static func comesBefore(_ lhs: PhoneObject, _ rhs: PhoneObject) -> Bool {
        if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
        return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
    }

    // MARK: Transfers

    /// Downloads what's selected, or everything on screen when nothing is. Folders go whole,
    /// with everything inside them. `handles` names the files explicitly, which the context
    /// menu passes: macOS doesn't fold the row a menu was invoked on into the List's
    /// selection, so the selection alone can name a different file than the menu says.
    public func downloadSelection(to destination: URL, handles: Set<UInt32>? = nil) async {
        let chosen = entries.filter { (handles ?? selection).contains($0.handle) }
        let items = chosen.isEmpty ? entries : chosen
        let folderNames = currentFolderRoute
        var transfers: [Transfer] = []
        for item in items {
            if item.isDirectory {
                guard let session else { continue }
                do {
                    let route = folderNames + [item.name]
                    for (file, filePath) in try await session.files(under: item, at: route) {
                        transfers.append(.download(file, in: filePath, to: destination.appending(path: filePath.joined(separator: "/"))))
                    }
                } catch {
                    listingError = error.localizedDescription
                }
            } else {
                transfers.append(.download(item, in: folderNames, to: destination.appendingPathComponent(item.name)))
            }
        }
        await queue.add(transfers)
    }

    /// Downloads one file to where its file promise was dropped, and returns once the copy has
    /// settled. This is what dragging a file out of the window to Finder calls: Finder names the
    /// folder only when the files land on it. The queue runs the copy like any other download,
    /// so it shows in the transfers panel and can be paused, cancelled or retried there.
    public func downloadForDrag(_ object: PhoneObject, in folderPath: [String], to destination: URL) async throws -> URL {
        let transfer = Transfer.download(object, in: folderPath, to: destination)
        await queue.add([transfer])
        let deadline = Date().addingTimeInterval(3600)
        var finalState: TransferState?
        while Date() < deadline {
            let items = await queue.items
            guard let item = items.first(where: { $0.id == transfer.id }) else { break }
            if item.state.isSettled {
                finalState = item.state
                break
            }
            if case .paused(let reason) = item.state {
                // Finder shouldn't wait forever on a promise the queue has parked; the entry
                // stays in the transfers panel to be resumed by hand.
                throw TransferFailure.rejected("The copy is paused in Transfers: \(reason.message)")
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        if let landed = finalState?.landedAt { return landed }
        switch finalState {
        case .finished: return destination
        case .failed(let failure): throw failure
        case .cancelled: throw TransferFailure.rejected("The copy was cancelled.")
        default: throw TransferFailure.failed("The copy never finished.")
        }
    }

    /// Asks where files should go, then downloads everything inside a place's folder, keeping
    /// the phone's own layout.
    public func downloadPlaceViaPanel(_ place: PhonePlace) async {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = "Where should the files go?"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        await downloadPlaceContents(place, to: destination)
    }

    /// Downloads everything inside a place's folder.
    public func downloadPlaceContents(_ place: PhonePlace, to destination: URL) async {
        guard let session else { return }
        do {
            var transfers: [Transfer] = []
            for (file, filePath) in try await session.files(under: place.object, at: place.route) {
                transfers.append(.download(file, in: filePath, to: destination.appending(path: filePath.joined(separator: "/"))))
            }
            await queue.add(transfers)
        } catch {
            listingError = error.localizedDescription
        }
    }

    /// Uploads files into the folder on screen.
    /// Asks where files should land, then downloads what's selected (or everything on screen).
    /// `handles` narrows the download to the named files, as the context menu passes.
    public func downloadViaPanel(handles: Set<UInt32>? = nil) async {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = "Where should the files go?"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        await downloadSelection(to: destination, handles: handles)
    }

    /// Asks which files to send, then uploads them into the folder on screen.
    public func uploadViaPanel() async {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = "Choose files to copy onto the phone."
        guard panel.runModal() == .OK else { return }
        await upload(Array(panel.urls))
    }

    public func upload(_ files: [URL]) async {
        guard !files.isEmpty else { return }
        let folderPath = currentFolderRoute
        let storage = selectedStorage ?? PhoneStorage.primary
        await queue.add(files.map { Transfer.upload($0, to: folderPath, storageID: storage) })
    }

    /// Returns once nothing is being copied, as when a person is about to quit or a test is checking.
    public func waitUntilTransfersFinish(timeout: TimeInterval = 120) async -> Bool {
        await queue.waitUntilIdle(timeout: timeout)
    }

    // MARK: Drag pictures

    /// Pictures for the drag cards, fetched ahead of the drag so it can show real photos. Keyed
    /// by the file's fingerprint, so a refresh or a reconnect keeps what's already fetched.
    private var thumbnails: [String: NSImage] = [:]
    private var thumbnailFetchGeneration = 0

    /// The picture to put on a drag card for this file, when one has been fetched.
    public func thumbnail(for entry: PhoneObject) -> NSImage? {
        thumbnails[entry.fingerprint]
    }

    /// Fetches the phone's thumbnail for each selected file in the background, so picking files
    /// quietly readies their pictures for a drag. Never competes with transfers: while the queue
    /// is running, fetching waits, and a drag falls back to the file type's icon instead.
    public func prefetchSelectionThumbnails() {
        thumbnailFetchGeneration += 1
        let generation = thumbnailFetchGeneration
        let wanted = FilePromiseDragger.draggableEntries(entries, selection: selection)
            .filter { thumbnails[$0.fingerprint] == nil }
        guard !wanted.isEmpty else { return }
        Task { [weak self] in
            for entry in wanted {
                guard let self, self.thumbnailFetchGeneration == generation else { return }
                if let image = await self.fetchThumbnail(for: entry) {
                    self.thumbnails[entry.fingerprint] = image
                }
            }
        }
    }

    private func fetchThumbnail(for entry: PhoneObject) async -> NSImage? {
        guard let session else { return nil }
        let items = await queue.items
        guard !items.contains(where: { $0.state.isRunning }) else { return nil }
        // The safe fetch only: a list of pictures is never worth the kind of read that has
        // to be abandoned part-way.
        guard let thumbnail = try? await session.readThumbnail(of: entry), !thumbnail.data.isEmpty else { return nil }
        let image = Self.downsampledImage(from: thumbnail.data, fromFileStart: thumbnail.fromFileStart)
        if image == nil {
            // The bytes arrived but wouldn't decode; the diagnostics report says so, since
            // some phones send their thumbnails in shapes of their own.
            log.debug("app", "No picture from \(entry.name): \(thumbnail.data.count) bytes\(thumbnail.fromFileStart ? ", start of file" : ", whole")")
        }
        return image
    }

    /// One counter per fetching kind, so picking files doesn't stop the list's own fetching,
    /// and going to another folder doesn't wait on either.
    private var listThumbnailGeneration = 0
    /// Whether the last queue report had a copy under way, so the moment the cable frees
    /// can be noticed.
    private var thumbnailFetchPausedForTransfers = false

    /// Fetches pictures for the images in the list — and any movie the phone keeps a frame
    /// for — one at a time, so every row can show the file itself. Runs behind everything
    /// else: transfers always win, and opening another folder stops the fetching where it
    /// stands. The pictures land in the same store the drag cards use, so a picked file's
    /// card is ready too.
    public func prefetchListThumbnails() {
        listThumbnailGeneration += 1
        let generation = listThumbnailGeneration
        let wanted = entries.filter { entry in
            (entry.isImage || (entry.isVideo && entry.info.thumbSize > 0)) && thumbnails[entry.fingerprint] == nil
        }
        guard !wanted.isEmpty else { return }
        Task { [weak self] in
            for entry in wanted {
                guard let self, self.listThumbnailGeneration == generation else { return }
                if let image = await self.fetchThumbnail(for: entry) {
                    self.thumbnails[entry.fingerprint] = image
                }
            }
        }
    }

    /// Decodes picture data to a small image for a row or drag card.
    ///
    /// When `fromFileStart`, the data is only the beginning of a bigger picture: it holds the
    /// picture's own embedded thumbnail whole, but the picture itself in part — and scaling a
    /// part-decoded picture fills everything undecoded with grey. So a file's start decodes
    /// from the embedded thumbnail, while whole data (the phone's own thumbnail, or a small
    /// file) is scaled from the picture itself.
    static func downsampledImage(from data: Data, fromFileStart: Bool = false, to pixels: Int = 96) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: !fromFileStart,
            kCGImageSourceCreateThumbnailFromImageIfAbsent: fromFileStart,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    public func cancel(_ entry: QueueEntry) { Task { await queue.cancel(id: entry.id) } }
    public func retry(_ entry: QueueEntry) { Task { await queue.retry(id: entry.id) } }
    public func remove(_ entry: QueueEntry) { Task { await queue.remove(id: entry.id) } }
    public func clearFinished() { Task { await queue.clearFinished() } }
    public func pauseAll() { Task { await queue.pause() } }
    public func resumeAll() { Task { await queue.resume() } }

    /// How far the queue has got, for the panel header and the Dock.
    public var queueSummary: QueueSummary {
        QueueSummary.of(queueItems)
    }

    /// Mirrors the queue's progress onto the Dock icon as a percent badge, so it's visible
    /// however busy the window is. Cleared when nothing is outstanding. (Modern AppKit offers
    /// no determinate dock progress bar, so the badge carries the number.)
    private func refreshDockProgress() {
        guard let app = NSApp else { return }    // tests run without an application
        let outstanding = queueItems.contains { !$0.state.isSettled }
        if outstanding, let fraction = queueSummary.fraction {
            app.dockTile.badgeLabel = "\(Int((fraction * 100).rounded()))%"
        } else {
            app.dockTile.badgeLabel = nil
        }
    }

    /// How far a batch of transfers has got: how many files are done, and how many bytes of the
    /// known total have crossed the cable. Drives the panel header and the Dock icon.
    public struct QueueSummary: Equatable {
        public let totalFiles: Int
        public let finishedFiles: Int
        /// Nil when any file's size is unknown, since a fraction of unknown is no fraction at all.
        public let bytesCopied: UInt64?
        public let bytesTotal: UInt64?

        /// How far along, from 0 to 1: by bytes when every size is known, else by file count.
        public var fraction: Double? {
            if let copied = bytesCopied, let total = bytesTotal, total > 0 {
                return min(Double(copied) / Double(total), 1)
            }
            guard totalFiles > 0 else { return nil }
            return Double(finishedFiles) / Double(totalFiles)
        }

        /// "37 of 78", for the panel header.
        public var countText: String {
            "\(finishedFiles) of \(totalFiles)"
        }

        /// "1.2 GB of 4.6 GB", when the sizes are known.
        public var bytesText: String? {
            guard totalFiles > 0, let copied = bytesCopied, let total = bytesTotal else { return nil }
            let formatter = ByteCountFormatter()
            formatter.countStyle = .file
            return "\(formatter.string(fromByteCount: Int64(copied))) of \(formatter.string(fromByteCount: Int64(total)))"
        }

        /// Sums up what a queue's entries say has happened.
        public static func of(_ items: [QueueEntry]) -> QueueSummary {
            var finished = 0
            var total: UInt64 = 0
            var copied: UInt64 = 0
            var sizesKnown = true
            for entry in items {
                let size = entry.transfer.phone.size
                if let size {
                    total += size
                } else {
                    sizesKnown = false
                }
                switch entry.state {
                case .finished(.copied(let bytes, _)), .finished(.replaced(let bytes, _)):
                    finished += 1
                    copied += bytes
                case .finished(.skipped):
                    // Already on this Mac: nothing left to do, so its size counts as done.
                    finished += 1
                    if let size { copied += size }
                case .running(_, let bytes, _):
                    copied += bytes
                default:
                    break    // waiting, paused, failed, cancelled: not done, nothing copied
                }
            }
            return QueueSummary(
                totalFiles: items.count,
                finishedFiles: finished,
                bytesCopied: sizesKnown ? copied : nil,
                bytesTotal: sizesKnown ? total : nil
            )
        }
    }

    // MARK: New photos

    /// Asks the phone what photos and videos haven't been brought over before, and prepares a
    /// plan for importing them.
    public func scanForNewPhotos() async {
        guard let session, importPlan == nil, !isScanningForNewPhotos else { return }
        isScanningForNewPhotos = true
        defer { isScanningForNewPhotos = false }
        do {
            var options = NewPhotos.Options()
            options.includeVideos = importVideos
            let candidates = try await NewPhotos.gather(from: session, options: options)
            let device = link.device
            let label = PhotoIndex.phoneLabel(
                vendorID: device?.vendorID ?? 0,
                productID: device?.productID ?? 0,
                model: session.info.model,
                serial: device?.serial ?? session.info.serialNumber
            )
            let index = photoIndexStore.load()
            let fresh = NewPhotos.select(candidates, importedBy: index, phone: label, includeVideos: importVideos)
            var plan = ImportPlan(candidates: fresh, destination: nil, phoneLabel: label)
            if let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first {
                plan.destination = pictures.appendingPathComponent("From \(session.info.model)")
            }
            importPlan = plan
        } catch {
            listingError = error.localizedDescription
        }
    }

    /// Carries out the import plan: downloads what's new, remembers what came over, and adds
    /// the photos to the library if that was asked for.
    public func runImport() async {
        guard let plan = importPlan, let destination = plan.destination else { return }
        importPlan = nil
        let previous = downloadsPolicy
        // Imports come round again, so the same photo isn't kept twice. Put the person's own
        // policy back whatever happens: a cancelled import mustn't leave it behind.
        defer { downloadsPolicy = previous }
        downloadsPolicy = .skipIfSame
        let byPath = Dictionary(
            plan.candidates.map { (($0.folderPath + [$0.object.name]).joined(separator: "/"), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let transfers: [Transfer] = plan.candidates.map { candidate in
            let route = candidate.folderPath + [candidate.object.name]
            return .download(candidate.object, in: candidate.folderPath, to: destination.appending(path: route.joined(separator: "/")))
        }
        await queue.add(transfers)
        _ = await queue.waitUntilIdle()

        var fingerprints: [String] = []
        var copied: [PhotoLibraryImporter.File] = []
        for entry in await queue.items {
            guard case .finished(.copied(_, let url)) = entry.state,
                  let candidate = byPath[entry.transfer.phone.path] else { continue }
            fingerprints.append(candidate.object.fingerprint)
            copied.append(PhotoLibraryImporter.File(url: url, taken: candidate.object.modified, isVideo: candidate.object.isVideo))
        }
        if !fingerprints.isEmpty {
            var index = photoIndexStore.load()
            index.markImported(fingerprints, from: plan.phoneLabel)
            photoIndexStore.save(index)
        }
        if plan.addToPhotos, !copied.isEmpty {
            do {
                let added = try await PhotoLibraryImporter.add(copied)
                importNote = "Added \(added) file(s) to your photo library."
            } catch {
                importNote = "Copied to \(destination.path), but not added to your photo library: \(error.localizedDescription)"
            }
        } else if !fingerprints.isEmpty {
            importNote = "Copied \(fingerprints.count) new file(s) to \(destination.path)."
        }
    }

    public func cancelImport() {
        importPlan = nil
    }

    public func setImportDestination(_ url: URL) {
        importPlan?.destination = url
    }

    public func setImportAddsToPhotos(_ wanted: Bool) {
        importPlan?.addToPhotos = wanted
    }

    /// Writes the diagnostics report, with the app's own view of the bus and the queue.
    public func writeDiagnostics(to url: URL) {
        let text = DiagnosticsExport.text(.init(
            appVersion: Self.version,
            devices: (try? USBDevice.list()) ?? devices,
            link: link,
            queue: queueItems,
            log: log.snapshot()
        ))
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            diagnosticsSavedTo = url
        } catch {
            log.error("app", "Couldn't write the diagnostics report: \(error.localizedDescription)")
        }
    }

    // MARK: Diagnosis

    public func updateDiagnosis() {
        let route = currentFolderRoute.joined(separator: "/")
        diagnosis = ConnectionAdvisor.diagnose(devices: devices, link: link, phoneIsFull: phoneIsFull, lookingIn: route.isEmpty ? nil : route)
    }
}
