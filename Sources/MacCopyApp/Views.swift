import AppKit
import ServiceManagement
import SwiftUI

import MTPKit
import SupportKit
import TransferKit

// This file avoids SwiftUI's own property wrappers on purpose: with the Command Line Tools
// (no full Xcode), SwiftUI's macro plugin isn't shipped, so @State and friends can't expand.
// All state therefore lives in AppModel, which uses @Observable — that macro's plugin ships —
// and every binding here is built by hand with Binding(get:set:).

@main
struct MacCopyMain: App {
    let model = AppModel()

    var body: some Scene {
        WindowGroup {
            AppWindow(model: model)
                .frame(minWidth: 780, minHeight: 560)
                .onAppear { model.start() }
        }
        .windowResizability(.contentMinSize)
        .commands {
            // Where Select All lives on the Mac. ⌘A itself is left to the system: whichever
            // thing has focus — the file list or a text field in a panel — keeps its own.
            CommandGroup(after: .textEditing) {
                Button("Select All Files") { model.selectAllVisible() }
                    .disabled(!model.diagnosis.isReady || model.showingPlaces)
            }
        }

        Settings {
            SettingsView(model: model)
        }
    }
}

// MARK: - Window

struct AppWindow: View {
    var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            StatusBar(model: model)
            Divider()
            if !model.diagnosis.issues.isEmpty {
                IssueList(model: model, issues: model.diagnosis.issues)
                Divider()
            }
            if let error = model.listingError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
                Divider()
            }
            Browser(model: model)
                .overlay(dropHighlight)
                .dropDestination(for: URL.self) { urls, _ in
                    guard !model.isDraggingOut else { return false }
                    Task { await model.upload(urls) }
                    return !urls.isEmpty
                } isTargeted: { targeted in
                    model.dropTargeted = targeted && model.session != nil && !model.isDraggingOut
                }
            // A plain stack child rather than safeAreaInset(edge: .bottom): the browser's List
            // is AppKit-backed, and on macOS its scroll view doesn't reliably follow the frame
            // change when a safe-area inset appears, so list rows kept drawing under the panel.
            TransferPanel(model: model)
        }
        .sheet(item: Binding(
            get: { model.importPlan },
            set: { if $0 == nil { model.cancelImport() } }
        )) { _ in ImportSheet(model: model) }
        .sheet(isPresented: Binding(
            get: { model.showingDiagnostics },
            set: { model.showingDiagnostics = $0 }
        )) { DiagnosticsSheet(model: model) }
        .sheet(item: Binding(
            get: { model.choosingFolderFor },
            set: { if $0 == nil { model.cancelFolderPicker() } }
        )) { category in
            ChooseFolderSheet(model: model, category: category)
        }
        .confirmationDialog(
            "Disable Apple's photo-import service?",
            isPresented: Binding(
                get: { model.askingToDisablePhotoImporter },
                set: { model.askingToDisablePhotoImporter = $0 }
            ),
            titleVisibility: .visible
        ) {
            Button("Disable the Importer", role: .destructive) {
                model.performDisablePhotoImporter()
            }
            Button("Cancel", role: .cancel) {
                model.cancelDisablePhotoImporter()
            }
        } message: {
            Text("Until it's switched back on, Photos and Image Capture can't import from any camera. Either way, MacCopy keeps the phone free for itself.")
        }
    }

    @ViewBuilder private var dropHighlight: some View {
        if model.dropTargeted {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.accentColor, lineWidth: 3)
                .padding(4)
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Status bar

struct StatusBar: View {
    var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(model.diagnosis.isReady ? Color.green : (model.link.device != nil ? Color.orange : Color.gray))
                .frame(width: 9, height: 9)
            Text(model.diagnosis.headline)
                .lineLimit(1)
                .truncationMode(.tail)
            if model.isListing {
                ProgressView().controlSize(.small)
            }
            Spacer()
            Button {
                Task { await model.scanForNewPhotos() }
            } label: {
                Label("Import New Photos", systemImage: "photo.on.rectangle.angled")
            }
            .disabled(!model.diagnosis.isReady || model.isScanningForNewPhotos)
            .help("Copies the phone's photos and videos that haven't been brought over before.")

            Button {
                model.showingDiagnostics = true
            } label: {
                Image(systemName: "stethoscope")
            }
            .help("Export a diagnostics report.")

            Button {
                Task { await model.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .disabled(!model.diagnosis.isReady)
            .help("Read the folder again.")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

// MARK: - Issues

struct IssueList: View {
    var model: AppModel
    let issues: [ConnectionIssue]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(issues) { issue in
                IssueCard(model: model, issue: issue)
                if issue.id != issues.last?.id { Divider().padding(.leading, 12) }
            }
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.5))
    }
}

struct IssueCard: View {
    var model: AppModel
    let issue: ConnectionIssue

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(issue.title, systemImage: icon)
                .font(.headline)
            Text(issue.explanation)
                .foregroundStyle(.secondary)
            ForEach(Array(issue.steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                    Text(step)
                }
            }
            if let address = issue.settingsAddress {
                Button("Open System Settings") {
                    NSWorkspace.shared.open(address)
                }
            }
            if case .heldByAnotherApp(_, let holder) = issue, let holder {
                holderActions(for: holder)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// What the card offers when something has the phone open. Apple's import service gets
    /// the switches about its claiming; any other running app — Brave, Android File
    /// Transfer, Photos — gets a quit button, in the person's own hands.
    @ViewBuilder private func holderActions(for holder: DeviceHolder) -> some View {
        if holder.isApplePhotoImporter {
            photoImporterActions
        } else if holder.isQuittableApp {
            Button("Quit \(holder.displayName) and Try Again") {
                model.quitHolder(holder)
            }
            Text("Asks \(holder.displayName) to quit the usual way, so it can save what it's doing first. MacCopy tries the phone again once it's gone.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var photoImporterActions: some View {
        if model.photoImportClaimsAtPlugIn {
            Button("Stop it claiming the phone automatically") {
                model.setPhotoImportAutoGrab(false)
            }
            Text("This switches off Apple's automatic import scan for phones. Imports you start by hand in Photos keep working, and it can be switched back on in MacCopy's settings.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if model.photoImportDaemonDisabled != true {
            Button("Disable the importer entirely…") {
                model.requestDisablePhotoImporter()
            }
            Text("Until it's switched back on, Photos and Image Capture can't import from any camera.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if let error = model.photoImportError {
            Text(error)
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    private var icon: String {
        switch issue {
        case .noPhoneFound: return "iphone.slash"
        case .fileTransferOff: return "bolt"
        case .heldByAnotherApp: return "person.badge.key"
        case .phoneNotResponding: return "questionmark.diamond"
        case .phoneIsFull: return "externaldrive.badge.exclamationmark"
        case .phoneSharesNoStorage: return "lock.iphone"
        case .folderKeptByAndroid: return "folder.badge.questionmark"
        case .finderVolumeNotEnabled: return "menubar.dock.rectangle"
        }
    }
}

// MARK: - Browser

struct Browser: View {
    var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("Browse", selection: Binding(
                    get: { model.browseMode },
                    set: { model.browseMode = $0 }
                )) {
                    ForEach(BrowseMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(!model.diagnosis.isReady)
                .help("Photos & files shows the folders people usually want. All folders browses the whole phone.")

                Button {
                    Task { await model.goUp() }
                } label: {
                    Image(systemName: "chevron.up")
                }
                .disabled(model.path.isEmpty || !model.diagnosis.isReady)
                .help("Up one folder.")

                breadcrumb

                Spacer()

                if model.storages.count > 1 {
                    Picker("Storage", selection: Binding(
                        get: { model.selectedStorage ?? model.storages.first?.id },
                        set: { if let id = $0 { Task { await model.selectStorage(id) } } }
                    )) {
                        ForEach(model.storages) { storage in
                            Text(storage.description).tag(storage.id)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }

                Menu {
                    Button(AppModel.saveMenuTitle(count: model.selection.count, firstName: model.selectedEntries.first?.name)) {
                        Task { await model.downloadViaPanel() }
                    }
                    Button("Upload Files…") { Task { await model.uploadViaPanel() } }
                } label: {
                    Label("Transfer", systemImage: "arrow.up.arrow.down")
                }
                .disabled(!model.diagnosis.isReady)
                .fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)

            Divider()

            if !model.showingPlaces {
                selectionBar
                Divider()
            }

            if listingIsEmpty && !model.isListing && model.listingError == nil {
                ContentUnavailableView(
                    "Nothing here",
                    systemImage: "folder",
                    description: Text(emptyDescription)
                )
            } else {
                fileList
            }
        }
    }

    private var listingIsEmpty: Bool {
        model.showingPlaces ? model.places.isEmpty : model.entries.isEmpty
    }

    /// The strip above the list. With nothing picked it teaches the standard picks; once
    /// files are picked it says how many and how big, with the one-button way to queue the
    /// whole pick for download.
    @ViewBuilder private var selectionBar: some View {
        if model.selection.isEmpty {
            HStack(spacing: 6) {
                Text("⌘-click files to pick them one at a time, ⇧-click for a run of files. With nothing picked, saving copies the whole folder.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
        } else {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color.accentColor)
                Text(model.selectionSummary)
                    .font(.callout)
                    .monospacedDigit()
                Spacer()
                Button("Clear") { model.selection = [] }
                    .help("Deselect every file.")
                Button(AppModel.saveMenuTitle(count: model.selection.count, firstName: model.selectedEntries.first?.name)) {
                    Task { await model.downloadViaPanel() }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Color.accentColor.opacity(0.07))
        }
    }

    private var emptyDescription: String {
        if !model.diagnosis.isReady { return "Connect a phone to see its files." }
        if model.showingPlaces {
            return "This phone doesn't share the usual folders. Switch to All folders to browse everything."
        }
        return "This folder is empty."
    }

    private var breadcrumb: some View {
        HStack(spacing: 2) {
            ForEach(Array(model.breadcrumb.enumerated()), id: \.offset) { index, name in
                if index > 0 {
                    Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary)
                }
                Button(name.truncated(to: 24)) {
                    Task { await model.popTo(index) }
                }
                .buttonStyle(.plain)
                .foregroundStyle(index == model.breadcrumb.count - 1 ? Color.primary : Color.secondary)
                .disabled(index > model.path.count || !model.diagnosis.isReady)
            }
        }
    }

    private var fileList: some View {
        List(selection: Binding(
            get: { model.selection },
            set: { model.selection = $0 }
        )) {
            if model.showingPlaces {
                ForEach(model.places) { place in
                    PlaceRow(model: model, place: place)
                }
            } else {
                ForEach(model.entries) { entry in
                    fileRow(entry)
                }
            }
        }
        .listStyle(.inset)
        .background(FileDragSource(model: model))
        .contextMenu(forSelectionType: UInt32.self) { handles in
            if !model.showingPlaces {
                let chosen = model.entries.filter { handles.contains($0.handle) }
                // The menu acts on the rows it was invoked on. macOS doesn't fold a
                // right-clicked row into the List's selection, so acting on the selection
                // alone would save whichever file was picked before.
                Button(AppModel.saveMenuTitle(count: chosen.count, firstName: chosen.first?.name)) {
                    Task { await model.downloadViaPanel(handles: handles) }
                }
                Divider()
            }
            Button("Refresh") { Task { await model.refresh() } }
        } primaryAction: { handles in
            if !model.showingPlaces, let handle = handles.first, let entry = model.entries.first(where: { $0.handle == handle }) {
                Task { await model.open(entry) }
            }
        }
    }

    private func fileRow(_ entry: PhoneObject) -> some View {
        let isSelected = model.selection.contains(entry.handle)
        return EntryRow(entry: entry, isSelected: isSelected, thumbnail: model.thumbnail(for: entry))
            .tag(entry.handle)
            .listRowBackground(
                // The pick has to be readable at a glance — a faint wash alone doesn't carry
                // it, so a picked row is filled, outlined, and ticked (in EntryRow).
                RoundedRectangle(cornerRadius: 6)
                    .fill(isSelected ? Color.accentColor.opacity(0.25) : Color.clear)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(Color.accentColor.opacity(isSelected ? 0.5 : 0), lineWidth: 1)
                    )
            )
            .contentShape(Rectangle())
        // Clicks are left entirely to the List, so the standard picks work: plain click
        // replaces the pick, ⌘-click adds or removes one file, ⇧-click takes a run, ⌘A takes
        // everything. A tap gesture here is redundant with the context menu's double-click
        // action and is known to fight the List's selection on macOS.
    }
}

/// One friendly destination of simple mode: Photos, Downloads and friends.
struct PlaceRow: View {
    var model: AppModel
    let place: PhonePlace

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: place.icon)
                .font(.system(size: 16))
                .foregroundStyle(Color.accentColor)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(place.name).font(.system(size: 14, weight: .medium))
                Text(place.subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture {
            Task { await model.openPlace(place) }
        }
        .contextMenu {
            Button("Open") { Task { await model.openPlace(place) } }
            Button("Save Everything in “\(place.name)”…") {
                Task { await model.downloadPlaceViaPanel(place) }
            }
            Divider()
            Button("Choose folder…") { Task { await model.beginFolderPicker(for: place.category) } }
        }
    }
}

/// Picks a folder on the phone for a place to point at: the phone's own folders, browsed from
/// the storage's root, not an NSOpenPanel.
struct ChooseFolderSheet: View {
    var model: AppModel
    let category: PlaceCategory

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Choose a folder for \(category.name)", systemImage: category.icon)
                .font(.headline)
            HStack(spacing: 2) {
                Button {
                    Task { await model.pickerGoUp() }
                } label: {
                    Image(systemName: "chevron.up")
                }
                .disabled(model.pickerRoute.isEmpty)
                ForEach(Array(model.pickerRoute.enumerated()), id: \.offset) { index, name in
                    Text("›").foregroundStyle(.tertiary)
                    Text(name).font(.callout)
                }
                if model.pickerRoute.isEmpty {
                    Text("Phone").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }
            List(model.pickerFolders) { folder in
                Button {
                    Task { await model.pickerEnter(folder) }
                } label: {
                    Label(folder.name, systemImage: "folder")
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listStyle(.inset)
            .frame(minHeight: 200)
            HStack {
                Button("Reset to default") { model.resetPlaceRoute(for: category) }
                Spacer()
                Button("Cancel") { model.cancelFolderPicker() }
                    .keyboardShortcut(.cancelAction)
                Button("Choose This Folder") {
                    Task { await model.choosePickerFolder() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.pickerRoute.isEmpty)
            }
            if model.pickerRoute.isEmpty {
                Text("Go into a folder first — a place can't point at the phone's root.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(width: 420, height: 360)
    }
}

private extension String {
    func truncated(to length: Int) -> String {
        count <= length ? self : prefix(length - 1) + "…"
    }
}

struct EntryRow: View {
    let entry: PhoneObject
    var isSelected = false
    var thumbnail: NSImage?

    var body: some View {
        HStack(spacing: 8) {
            // The tick is the pick's second cue, alongside the row's fill and outline: it
            // reads as "this file is in the next download". Reserved at full width either
            // way, so rows don't shift as the selection moves.
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(isSelected ? Color.accentColor : Color.clear)
                .frame(width: 16)
            // The file itself when its picture has arrived, its kind's icon until then. Both
            // branches share one frame, so rows keep their shape either way.
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 24, height: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .accessibilityHidden(true)
            } else {
                Image(systemName: icon)
                    .foregroundStyle(entry.isDirectory ? Color.accentColor : Color.secondary)
                    .frame(width: 24, height: 24)
            }
            Text(entry.name)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if entry.isDirectory {
                Text("folder").foregroundStyle(.tertiary)
            } else {
                Text(entry.isSizeKnown ? ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file) : "—")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 70, alignment: .trailing)
                Text(entry.modified.map { Self.dateFormatter.string(from: $0) } ?? "")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 110)
            }
        }
        .padding(.vertical, 1)
    }

    private var icon: String {
        if entry.isDirectory { return "folder.fill" }
        switch entry.kind {
        case .image: return "photo"
        case .video: return "video.fill"
        case .audio: return "music.note"
        default: return "doc"
        }
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()
}

// MARK: - Transfer panel

struct TransferPanel: View {
    var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if !model.queueItems.isEmpty {
                let summary = model.queueSummary
                Divider()
                HStack(spacing: 8) {
                    Text("Transfers").font(.headline)
                    Text(summary.countText).monospacedDigit().foregroundStyle(.secondary)
                    if let bytes = summary.bytesText {
                        Text(bytes).monospacedDigit().foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Pause") { model.pauseAll() }
                    Button("Resume") { model.resumeAll() }
                    Button("Clear Finished") { model.clearFinished() }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                if let fraction = summary.fraction {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                        .controlSize(.small)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 6)
                }
                Divider()
                List(model.queueItems) { entry in
                    TransferRow(entry: entry, model: model)
                }
                .listStyle(.inset)
                .frame(height: min(CGFloat(model.queueItems.count) * 34 + 16, 190))
            }
        }
    }
}

struct TransferRow: View {
    let entry: QueueEntry
    var model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: entry.transfer.direction == .download ? "arrow.down.circle" : "arrow.up.circle")
                .foregroundStyle(color)
            Text(entry.name).lineLimit(1).truncationMode(.middle)
            Spacer()
            switch entry.state {
            case .running(let progress, _, let total):
                ProgressView(value: progress)
                    .frame(width: 130)
                Text(bytesText(progress: progress, total: total))
                    .monospacedDigit()
                    .frame(width: 96, alignment: .trailing)
            case .waiting:
                stateLabel("waiting")
            case .paused(let reason):
                stateLabel(reason.message)
                Button("Cancel") { model.cancel(entry) }
            case .finished(.copied(let bytes, _)), .finished(.replaced(let bytes, _)):
                Text("\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) ✓")
                    .foregroundStyle(.secondary)
            case .finished(.skipped(let reason)):
                Text(reasonText(reason)).foregroundStyle(.secondary)
            case .finished:
                EmptyView()
            case .failed(let failure):
                Text(failure.message).foregroundStyle(.red).lineLimit(1).truncationMode(.tail)
                Button("Retry") { model.retry(entry) }
            case .cancelled:
                Text("Cancelled").foregroundStyle(.secondary)
                Button("Retry") { model.retry(entry) }
            }
            Button {
                model.remove(entry)
            } label: {
                Image(systemName: "xmark").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .disabled(entry.state.isRunning)
        }
        .padding(.vertical, 2)
        .help(entry.transfer.localURL.path)
    }

    /// "2.1 of 3.5 MB" while the total is known; percent alone when it isn't.
    private func bytesText(progress: Double, total: UInt64?) -> String {
        if let total, total > 0 {
            let copied = Int64((Double(total) * progress).rounded())
            let format = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            return "\(format(copied)) of \(format(Int64(total)))"
        }
        return "\(Int((progress * 100).rounded()))%"
    }

    private var color: Color {
        switch entry.state {
        case .failed: return .red
        case .finished: return .green
        default: return .accentColor
        }
    }

    private func stateLabel(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).lineLimit(1)
    }

    private func reasonText(_ reason: SkipReason) -> String {
        switch reason {
        case .alreadyThere, .sameFile: return "already on this Mac"
        case .alreadyOnPhone: return "already on the phone"
        }
    }
}

// MARK: - Import sheet

struct ImportSheet: View {
    var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let plan = model.importPlan {
                Label("New photos", systemImage: "photo.on.rectangle.angled")
                    .font(.headline)

                let photos = plan.candidates.filter(\.object.isImage).count
                let videos = plan.candidates.filter(\.object.isVideo).count
                if plan.candidates.isEmpty {
                    Text("Everything on the phone has been brought over already.")
                } else {
                    Text("\(photos) photo(s)\(videos > 0 ? " and \(videos) video(s)" : "") haven't been copied to this Mac before.")
                }

                HStack {
                    Text("Copy to:").foregroundStyle(.secondary)
                    Text(plan.destination?.path ?? "—")
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Choose…") {
                        Task {
                            if let url = pickDirectory("Where should the new photos go?") {
                                model.setImportDestination(url)
                            }
                        }
                    }
                }

                Toggle("Add them to the Photos library", isOn: Binding(
                    get: { model.importPlan?.addToPhotos ?? false },
                    set: { model.setImportAddsToPhotos($0) }
                ))

                HStack {
                    Spacer()
                    Button("Cancel") {
                        model.cancelImport()
                    }
                    .keyboardShortcut(.cancelAction)
                    Button("Import \(plan.candidates.count) Item(s)") {
                        Task { await model.runImport() }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(plan.candidates.isEmpty || plan.destination == nil)
                }
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

// MARK: - Diagnostics sheet

struct DiagnosticsSheet: View {
    var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Diagnostics", systemImage: "stethoscope")
                .font(.headline)
            Text("A report that describes what the Mac sees and what was said to the phone. Account names, disk names and serial numbers are removed; file names are not. Read it before sending it.")
                .foregroundStyle(.secondary)
            if let savedTo = model.diagnosticsSavedTo {
                Label("Saved to \(savedTo.path)", systemImage: "checkmark.circle")
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            HStack {
                Spacer()
                Button("Done") {
                    model.showingDiagnostics = false
                }
                .keyboardShortcut(.defaultAction)
                Button("Save Report…") {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = "MacCopy diagnostics.txt"
                    if panel.runModal() == .OK, let url = panel.url {
                        model.writeDiagnostics(to: url)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

// MARK: - Settings

struct SettingsView: View {
    var model: AppModel

    var body: some View {
        Form {
            Section("When a file name is already taken") {
                Picker("Downloading to this Mac:", selection: Binding(
                    get: { model.downloadsPolicy },
                    set: { model.downloadsPolicy = $0 }
                )) {
                    ForEach(CollisionPolicy.allCases, id: \.self) { policy in
                        Text(policy.description).tag(policy)
                    }
                }
                Picker("Uploading to the phone:", selection: Binding(
                    get: { model.uploadsPolicy },
                    set: { model.uploadsPolicy = $0 }
                )) {
                    ForEach(CollisionPolicy.allCases, id: \.self) { policy in
                        Text(policy.description).tag(policy)
                    }
                }
            }
            Section("Plugging in the phone") {
                Toggle("Let Apple's photo importer claim the phone automatically", isOn: Binding(
                    get: { model.photoImportClaimsAtPlugIn },
                    set: { model.setPhotoImportAutoGrab($0) }
                ))
                Toggle("Ask Apple's photo importer to stand down when it grabs the phone", isOn: Binding(
                    get: { model.autoStandDownPhotoImporter },
                    set: { model.autoStandDownPhotoImporter = $0 }
                ))
                Text("Plugging a phone in wakes Apple's import service, which claims it before anything else can open it. With this on, MacCopy politely asks it to stop — launchd runs it again the moment Photos or Image Capture really needs it, so imports you start by hand keep working.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let stoodDown = model.lastStoodDownImporter {
                    Label("Asked \(stoodDown) to stand down.", systemImage: "checkmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("Switched off, MacCopy gets the phone right away and Apple's import scanner stays out of the way. Imports you start by hand in Photos keep working.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Disable Apple's photo importer entirely", isOn: Binding(
                    get: { model.photoImportDaemonDisabled == true },
                    set: { $0 ? model.requestDisablePhotoImporter() : model.setPhotoImportDaemonDisabled(false) }
                ))
                Text("Until it's switched back on, Photos and Image Capture can't import from cameras.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let error = model.photoImportError {
                    Text(error)
                        .foregroundStyle(.red)
                }
            }
            Section("Importing photos") {
                Toggle("Include videos", isOn: Binding(
                    get: { model.importVideos },
                    set: { model.importVideos = $0 }
                ))
            }
            Section("General") {
                Toggle("Open MacCopy when I log in", isOn: Binding(
                    get: { model.loginEnabled },
                    set: { model.setLoginItem($0) }
                ))
                if let error = model.loginError {
                    Text(error).foregroundStyle(.red)
                }
                LabeledContent("Version", value: AppModel.version)
            }
        }
        .formStyle(.grouped)
        .frame(width: 440, height: 480)
    }
}

// MARK: - Shared helpers

extension CollisionPolicy {
    var description: String {
        switch self {
        case .keepBoth: return "Keep both (number the new one)"
        case .overwrite: return "Replace the one that's there"
        case .skip: return "Leave it out"
        case .skipIfSame: return "Leave it out if it's the same file"
        }
    }
}

func pickDirectory(_ message: String) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.message = message
    return panel.runModal() == .OK ? panel.url : nil
}
