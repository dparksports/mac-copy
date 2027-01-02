import AppKit
import MTPKit
import Observation
import StitchKit
import SupportKit
import SwiftUI
import TransferKit

// MARK: - App

enum BrowserViewStyle: String, CaseIterable {
    case grid
    case list

    var label: String {
        switch self {
        case .grid: return "Icons"
        case .list: return "List"
        }
    }

    var icon: String {
        switch self {
        case .grid: return "square.grid.2x2"
        case .list: return "list.bullet"
        }
    }
}

enum SidebarItem: Hashable {
    case place(PlaceCategory)
    case allFolders
}

@MainActor
@Observable
final class BrowserUIState {
    var viewStyle: BrowserViewStyle = .list
    var searchText = ""
    var showingTransfers = false
    var sidebarSelection: SidebarItem?
    var sortOrder: [KeyPathComparator<PhoneObject>] = [
        KeyPathComparator(\.name, order: .forward)
    ]
}

// This file avoids SwiftUI's own property wrappers on purpose: with the Command Line Tools
// (no full Xcode), SwiftUI's macro plugin isn't shipped, so @State and friends can't expand.
// UI-only state therefore lives in BrowserUIState (@Observable), and bindings use Binding(get:set:).

@main
struct MacCopyMain: App {
    // The app checks for a newer adb quietly at launch; tests build their own model without
    // one, so nothing in the test suite reaches the network.
    let model = AppModel(adbUpdater: ADBUpdater())
    let ui = BrowserUIState()

    var body: some Scene {
        WindowGroup {
            AppWindow(model: model, ui: ui)
                .frame(minWidth: 860, minHeight: 580)
                .onAppear { model.start() }
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Import New Photos…") {
                    Task { await model.scanForNewPhotos() }
                }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(!model.diagnosis.isReady || model.isScanningForNewPhotos)

                Divider()

                Button(AppModel.saveMenuTitle(count: model.selection.count, firstName: model.selectedEntries.first?.name)) {
                    Task { await model.downloadViaPanel() }
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!model.diagnosis.isReady || model.showingPlaces)

                Button("Upload Files to Phone…") {
                    Task { await model.uploadViaPanel() }
                }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(!model.diagnosis.isReady)

                Divider()

                Button("Screenshot") {
                    Task { await model.screenCapture.takeScreenshot() }
                }
                .disabled(model.screenCapture.isBusy)

                Button("Scrolling Screenshot…") {
                    Task { await model.screenCapture.captureScrollingScreen() }
                }
                .disabled(model.screenCapture.isBusy)

                Button("Scrolling Screenshot (you scroll)…") {
                    Task { await model.screenCapture.captureScrollingScreenGuided() }
                }
                .disabled(model.screenCapture.isBusy)
            }

            // Where Select All lives on the Mac. ⌘A itself is left to the system: whichever
            // thing has focus — the file list or a text field in a panel — keeps its own.
            CommandGroup(after: .textEditing) {
                Button("Select All Files") { model.selectAllVisible() }
                    .disabled(!model.diagnosis.isReady || model.showingPlaces)
            }

            CommandGroup(after: .toolbar) {
                Button("View as Icons") { ui.viewStyle = .grid }
                    .keyboardShortcut("1", modifiers: .command)
                Button("View as List") { ui.viewStyle = .list }
                    .keyboardShortcut("2", modifiers: .command)

                Divider()

                Button("Enclosing Folder") {
                    Task { await model.goUp() }
                }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(model.path.isEmpty || !model.diagnosis.isReady)

                Button("Refresh") {
                    Task { await model.refresh() }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!model.diagnosis.isReady)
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
    var ui: BrowserUIState

    var body: some View {
        NavigationSplitView {
            PhoneSidebar(model: model, ui: ui)
                .navigationSplitViewColumnWidth(min: 200, ideal: 228, max: 280)
        } detail: {
            DetailPane(model: model, ui: ui)
        }
        .navigationTitle(windowTitle)
        .navigationSubtitle(windowSubtitle)
        .searchable(
            text: Binding(get: { ui.searchText }, set: { ui.searchText = $0 }),
            placement: .toolbar,
            prompt: "Filter"
        )
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    Task { await model.goUp() }
                } label: {
                    Label("Enclosing Folder", systemImage: "chevron.up")
                }
                .disabled(model.path.isEmpty || !model.diagnosis.isReady)
                .help("Go to the enclosing folder (⌘↑)")
            }

            ToolbarItem(placement: .principal) {
                Picker("View", selection: Binding(get: { ui.viewStyle }, set: { ui.viewStyle = $0 })) {
                    ForEach(BrowserViewStyle.allCases, id: \.self) { style in
                        Label(style.label, systemImage: style.icon).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("Switch between icon grid and detail list (⌘1 / ⌘2)")
            }

            ToolbarItemGroup(placement: .primaryAction) {
                if model.isListing {
                    ProgressView()
                        .controlSize(.small)
                        .help("Reading folder…")
                }

                Button {
                    Task { await model.scanForNewPhotos() }
                } label: {
                    Label("Import New Photos", systemImage: "photo.on.rectangle.angled")
                }
                .disabled(!model.diagnosis.isReady || model.isScanningForNewPhotos)
                .help("Copy photos and videos that haven't been brought over before (⌘I)")

                if !model.queueItems.isEmpty {
                    TransfersToolbarButton(model: model, ui: ui)
                }

                Menu {
                    Button(AppModel.saveMenuTitle(count: model.selection.count, firstName: model.selectedEntries.first?.name)) {
                        Task { await model.downloadViaPanel() }
                    }
                    Button("Upload Files…") {
                        Task { await model.uploadViaPanel() }
                    }
                } label: {
                    Label("Transfer", systemImage: "arrow.up.arrow.down.circle")
                }
                .disabled(!model.diagnosis.isReady)
                .help("Save selected files or upload files to the phone")

                Button {
                    Task { await model.refresh() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(!model.diagnosis.isReady)
                .help("Read the current folder again (⌘R)")

                Menu {
                    Button("Screenshot") {
                        Task { await model.screenCapture.takeScreenshot() }
                    }
                    .disabled(model.screenCapture.isBusy)
                    Button("Scrolling Screenshot…") {
                        Task { await model.screenCapture.captureScrollingScreen() }
                    }
                    .disabled(model.screenCapture.isBusy)
                    Button("Scrolling Screenshot (you scroll)…") {
                        Task { await model.screenCapture.captureScrollingScreenGuided() }
                    }
                    .disabled(model.screenCapture.isBusy)
                } label: {
                    Label("Screenshot", systemImage: "camera.viewfinder")
                }
                .help("A picture of the phone's screen, a whole conversation, or one you scroll yourself")

                Button {
                    model.showingDiagnostics = true
                } label: {
                    Label("Diagnostics", systemImage: "stethoscope")
                }
                .help("Export a redacted diagnostics report")
            }
        }
        .onChange(of: model.diagnosis.isReady) { _, ready in
            if ready && ui.sidebarSelection == nil {
                if let first = model.places.first {
                    ui.sidebarSelection = .place(first.category)
                } else {
                    ui.sidebarSelection = .allFolders
                }
            } else if !ready {
                ui.sidebarSelection = nil
            }
        }
        .onChange(of: model.browseMode) { _, mode in
            if mode == .advanced {
                ui.sidebarSelection = .allFolders
            }
        }
        .onChange(of: model.queueItems.count) { oldCount, newCount in
            if oldCount == 0 && newCount > 0 {
                ui.showingTransfers = true
            }
        }
        .sheet(item: Binding(
            get: { model.importPlan },
            set: { if $0 == nil { model.cancelImport() } }
        )) { _ in ImportSheet(model: model) }
        .sheet(isPresented: Binding(
            get: { model.showingDiagnostics },
            set: { model.showingDiagnostics = $0 }
        )) { DiagnosticsSheet(model: model) }
        .sheet(isPresented: Binding(
            get: { model.screenCapture.isPresented },
            set: { if !$0 { model.screenCapture.dismiss() } }
        )) { ScreenCaptureSheet(capture: model.screenCapture) }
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

    private var windowTitle: String {
        if let name = model.link.device?.name, !name.isEmpty {
            return name
        }
        return "MacCopy"
    }

    private var windowSubtitle: String {
        if model.diagnosis.isReady {
            if let storageID = model.selectedStorage,
               let storage = model.storages.first(where: { $0.id == storageID }) {
                return storage.description
            }
            return "Connected"
        }
        return model.diagnosis.headline
    }
}

// MARK: - Sidebar

struct PhoneSidebar: View {
    var model: AppModel
    var ui: BrowserUIState

    var body: some View {
        List(selection: Binding(get: { ui.sidebarSelection }, set: { ui.sidebarSelection = $0 })) {
            Section("Device") {
                HStack(spacing: 8) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.link.device?.name ?? "No Phone")
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                        Text(model.diagnosis.isReady ? "Ready" : model.diagnosis.headline)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.vertical, 2)

                if model.diagnosis.isReady && model.storages.count > 1 {
                    Picker("Storage", selection: Binding(
                        get: { model.selectedStorage ?? model.storages.first?.id },
                        set: { if let id = $0 { Task { await model.selectStorage(id) } } }
                    )) {
                        ForEach(model.storages) { storage in
                            Text(storage.description).tag(storage.id)
                        }
                    }
                    .labelsHidden()
                }
            }

            if model.diagnosis.isReady {
                if !model.places.isEmpty {
                    Section("Places") {
                        ForEach(model.places) { place in
                            Label(place.name, systemImage: place.icon)
                                .tag(SidebarItem.place(place.category))
                                .contextMenu {
                                    Button("Open") { openPlace(place) }
                                    Button("Save Everything in “\(place.name)”…") {
                                        Task { await model.downloadPlaceViaPanel(place) }
                                    }
                                    Divider()
                                    Button("Choose Folder…") {
                                        Task { await model.beginFolderPicker(for: place.category) }
                                    }
                                }
                        }
                    }
                }

                Section("Browse") {
                    Label("All Folders", systemImage: "folder")
                        .tag(SidebarItem.allFolders)
                }
            }
        }
        .listStyle(.sidebar)
        .onChange(of: ui.sidebarSelection) { _, item in
            guard let item, model.diagnosis.isReady else { return }
            switch item {
            case .place(let category):
                if let place = model.places.first(where: { $0.category == category }) {
                    openPlace(place)
                }
            case .allFolders:
                if model.browseMode != .advanced {
                    model.browseMode = .advanced
                    ui.viewStyle = .list
                }
            }
        }
    }

    private func openPlace(_ place: PhonePlace) {
        model.browseMode = .simple
        if place.category == .photos || place.category == .screenshots {
            ui.viewStyle = .grid
        } else {
            ui.viewStyle = .list
        }
        Task { await model.openPlace(place) }
    }

    private var statusColor: Color {
        if model.diagnosis.isReady { return .green }
        if model.link.device != nil { return .orange }
        return .secondary
    }
}

// MARK: - Detail Pane

struct DetailPane: View {
    var model: AppModel
    var ui: BrowserUIState

    var body: some View {
        VStack(spacing: 0) {
            if !model.diagnosis.isReady {
                ConnectionIssuesView(model: model)
            } else {
                if let error = model.listingError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(error)
                            .font(.callout)
                        Spacer()
                        Button("Retry") { Task { await model.refresh() } }
                            .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.orange.opacity(0.08))
                    Divider()
                }

                browserContent
                    .overlay(dropHighlight)
                    .dropDestination(for: URL.self) { urls, _ in
                        guard !model.isDraggingOut else { return false }
                        Task { await model.upload(urls) }
                        return !urls.isEmpty
                    } isTargeted: { targeted in
                        model.dropTargeted = targeted && model.session != nil && !model.isDraggingOut
                    }

                Divider()
                BottomStatusBar(model: model, visibleCount: filteredEntries.count)
            }
        }
    }

    @ViewBuilder private var browserContent: some View {
        if model.showingPlaces {
            if model.places.isEmpty && !model.isListing {
                ContentUnavailableView(
                    "No Standard Places Found",
                    systemImage: "folder.badge.questionmark",
                    description: Text("Switch to All Folders in the sidebar to browse the phone.")
                )
            } else {
                PlacesOverviewGrid(model: model, ui: ui)
            }
        } else if filteredEntries.isEmpty && !model.isListing && model.listingError == nil {
            ContentUnavailableView(
                ui.searchText.isEmpty ? "This Folder Is Empty" : "No Matching Files",
                systemImage: ui.searchText.isEmpty ? "folder" : "magnifyingglass",
                description: Text(ui.searchText.isEmpty
                    ? "Drop files here to copy them to the phone."
                    : "No items match “\(ui.searchText)”.")
            )
        } else {
            switch ui.viewStyle {
            case .grid:
                FileGridView(model: model, entries: sortedEntries)
            case .list:
                FileTableView(
                    model: model,
                    entries: sortedEntries,
                    sortOrder: Binding(get: { ui.sortOrder }, set: { ui.sortOrder = $0 })
                )
            }
        }
    }

    private var filteredEntries: [PhoneObject] {
        guard !ui.searchText.isEmpty else { return model.entries }
        return model.entries.filter { $0.name.localizedCaseInsensitiveContains(ui.searchText) }
    }

    private var sortedEntries: [PhoneObject] {
        filteredEntries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    @ViewBuilder private var dropHighlight: some View {
        if model.dropTargeted {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.accentColor, lineWidth: 3)
                .background(Color.accentColor.opacity(0.06).clipShape(RoundedRectangle(cornerRadius: 10)))
                .padding(6)
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Places Overview

struct PlacesOverviewGrid: View {
    var model: AppModel
    var ui: BrowserUIState

    private let columns = [
        GridItem(.adaptive(minimum: 220, maximum: 280), spacing: 14)
    ]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(model.places) { place in
                    Button {
                        if place.category == .photos || place.category == .screenshots {
                            ui.viewStyle = .grid
                        } else {
                            ui.viewStyle = .list
                        }
                        Task { await model.openPlace(place) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: place.icon)
                                .font(.system(size: 22))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 36, height: 36)
                                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(place.name)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Text(place.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(14)
                        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Open") { Task { await model.openPlace(place) } }
                        Button("Save Everything in “\(place.name)”…") {
                            Task { await model.downloadPlaceViaPanel(place) }
                        }
                        Divider()
                        Button("Choose Folder…") {
                            Task { await model.beginFolderPicker(for: place.category) }
                        }
                    }
                }
            }
            .padding(20)
        }
    }
}

// MARK: - File Grid & Table

struct FileGridView: View {
    var model: AppModel
    let entries: [PhoneObject]

    private let columns = [
        GridItem(.adaptive(minimum: 128, maximum: 156), spacing: 14)
    ]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(entries) { entry in
                    FileGridCard(
                        entry: entry,
                        isSelected: model.selection.contains(entry.handle),
                        thumbnail: model.thumbnail(for: entry)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        Task { await model.open(entry) }
                    }
                    .onTapGesture {
                        toggleSelection(for: entry)
                    }
                    .contextMenu {
                        Button(AppModel.saveMenuTitle(count: contextHandles(for: entry).count, firstName: entry.name)) {
                            let handles = contextHandles(for: entry)
                            Task { await model.downloadViaPanel(handles: handles) }
                        }
                        Divider()
                        Button("Refresh") { Task { await model.refresh() } }
                    }
                }
            }
            .padding(16)
        }
        .background(FileDragSource(model: model))
    }

    private func toggleSelection(for entry: PhoneObject) {
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        if flags.contains(.command) {
            if model.selection.contains(entry.handle) {
                model.selection.remove(entry.handle)
            } else {
                model.selection.insert(entry.handle)
            }
        } else if flags.contains(.shift),
                  let lastSelected = model.selection.first,
                  let start = entries.firstIndex(where: { $0.handle == lastSelected }),
                  let end = entries.firstIndex(where: { $0.handle == entry.handle }) {
            let range = min(start, end)...max(start, end)
            for item in entries[range] {
                model.selection.insert(item.handle)
            }
        } else {
            model.selection = [entry.handle]
        }
    }

    private func contextHandles(for entry: PhoneObject) -> Set<UInt32> {
        model.selection.contains(entry.handle) ? model.selection : [entry.handle]
    }
}

struct FileGridCard: View {
    let entry: PhoneObject
    let isSelected: Bool
    let thumbnail: NSImage?

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .frame(height: 108)
                    .overlay {
                        if let thumbnail {
                            Image(nsImage: thumbnail)
                                .resizable()
                                .interpolation(.medium)
                                .aspectRatio(contentMode: .fill)
                                .frame(height: 108)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        } else {
                            Image(systemName: icon)
                                .font(.system(size: 34))
                                .foregroundStyle(entry.isDirectory ? Color.accentColor : Color.secondary)
                        }
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: isSelected ? 2.5 : 1)
                    )

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.white, Color.accentColor)
                        .padding(6)
                }
            }

            Text(entry.name)
                .font(.caption)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.middle)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(isSelected ? Color.accentColor.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
        }
        .padding(6)
        .background(isSelected ? Color.accentColor.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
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
}

struct FileTableView: View {
    var model: AppModel
    let entries: [PhoneObject]
    var sortOrder: Binding<[KeyPathComparator<PhoneObject>]>

    var body: some View {
        Table(entries, selection: Binding(
            get: { model.selection },
            set: { model.selection = $0 }
        ), sortOrder: sortOrder) {
            TableColumn("Name") { entry in
                HStack(spacing: 8) {
                    if let thumbnail = model.thumbnail(for: entry) {
                        Image(nsImage: thumbnail)
                            .resizable()
                            .interpolation(.medium)
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 22, height: 22)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    } else {
                        Image(systemName: icon(for: entry))
                            .foregroundStyle(entry.isDirectory ? Color.accentColor : Color.secondary)
                            .frame(width: 22, height: 22)
                    }
                    Text(entry.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .width(min: 220, ideal: 340)

            TableColumn("Kind") { entry in
                Text(kindLabel(for: entry))
                    .foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 100, max: 130)

            TableColumn("Size") { entry in
                Text(entry.isDirectory ? "—" : (entry.isSizeKnown ? ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file) : "—"))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(min: 70, ideal: 90, max: 110)

            TableColumn("Modified") { entry in
                Text(entry.modified.map { Self.dateFormatter.string(from: $0) } ?? "—")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(min: 120, ideal: 150, max: 180)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .background(FileDragSource(model: model))
        .contextMenu(forSelectionType: UInt32.self) { handles in
            let chosen = entries.filter { handles.contains($0.handle) }
            Button(AppModel.saveMenuTitle(count: chosen.count, firstName: chosen.first?.name)) {
                Task { await model.downloadViaPanel(handles: handles) }
            }
            Divider()
            Button("Refresh") { Task { await model.refresh() } }
        } primaryAction: { handles in
            if let handle = handles.first, let entry = entries.first(where: { $0.handle == handle }) {
                Task { await model.open(entry) }
            }
        }
    }

    private func icon(for entry: PhoneObject) -> String {
        if entry.isDirectory { return "folder.fill" }
        switch entry.kind {
        case .image: return "photo"
        case .video: return "video.fill"
        case .audio: return "music.note"
        default: return "doc"
        }
    }

    private func kindLabel(for entry: PhoneObject) -> String {
        if entry.isDirectory { return "Folder" }
        switch entry.kind {
        case .image: return "Image"
        case .video: return "Video"
        case .audio: return "Audio"
        default: return "Document"
        }
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()
}

// MARK: - Bottom Status Bar

struct BottomStatusBar: View {
    var model: AppModel
    let visibleCount: Int

    var body: some View {
        HStack(spacing: 10) {
            breadcrumb
            Spacer()
            if !model.showingPlaces {
                if model.selection.isEmpty {
                    Text("\(visibleCount) \(visibleCount == 1 ? "item" : "items")")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else {
                    Text(model.selectionSummary)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button("Clear") { model.selection = [] }
                        .buttonStyle(.link)
                        .font(.caption)
                    Button(AppModel.saveMenuTitle(count: model.selection.count, firstName: model.selectedEntries.first?.name)) {
                        Task { await model.downloadViaPanel() }
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(.bar)
    }

    private var breadcrumb: some View {
        HStack(spacing: 3) {
            ForEach(Array(model.breadcrumb.enumerated()), id: \.offset) { index, name in
                if index > 0 {
                    Image(systemName: "chevron.compact.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Button(name.truncated(to: 24)) {
                    Task { await model.popTo(index) }
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(index == model.breadcrumb.count - 1 ? Color.primary : Color.secondary)
                .disabled(index > model.path.count || !model.diagnosis.isReady)
            }
        }
    }
}

// MARK: - Connection & Issues

struct ConnectionIssuesView: View {
    var model: AppModel

    var body: some View {
        if model.diagnosis.issues.count == 1, let only = model.diagnosis.issues.first {
            ContentUnavailableView {
                Label(only.title, systemImage: icon(for: only))
            } description: {
                VStack(spacing: 8) {
                    Text(only.explanation)
                    if !only.steps.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(only.steps.enumerated()), id: \.offset) { index, step in
                                Text("\(index + 1). \(step)")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.top, 4)
                    }
                }
            } actions: {
                IssueActionButtons(model: model, issue: only)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(model.diagnosis.issues) { issue in
                        IssueCard(model: model, issue: issue)
                            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                .padding(20)
            }
        }
    }

    private func icon(for issue: ConnectionIssue) -> String {
        switch issue {
        case .noPhoneFound: return "iphone.slash"
        case .fileTransferOff: return "cable.connector"
        case .heldByAnotherApp: return "person.badge.key"
        case .phoneNotResponding: return "questionmark.diamond"
        case .phoneIsFull: return "externaldrive.badge.exclamationmark"
        case .phoneSharesNoStorage: return "lock.iphone"
        case .folderKeptByAndroid: return "folder.badge.questionmark"
        case .finderVolumeNotEnabled: return "menubar.dock.rectangle"
        }
    }
}

struct IssueCard: View {
    var model: AppModel
    let issue: ConnectionIssue

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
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
            IssueActionButtons(model: model, issue: issue)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var icon: String {
        switch issue {
        case .noPhoneFound: return "iphone.slash"
        case .fileTransferOff: return "cable.connector"
        case .heldByAnotherApp: return "person.badge.key"
        case .phoneNotResponding: return "questionmark.diamond"
        case .phoneIsFull: return "externaldrive.badge.exclamationmark"
        case .phoneSharesNoStorage: return "lock.iphone"
        case .folderKeptByAndroid: return "folder.badge.questionmark"
        case .finderVolumeNotEnabled: return "menubar.dock.rectangle"
        }
    }
}

struct IssueActionButtons: View {
    var model: AppModel
    let issue: ConnectionIssue

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let address = issue.settingsAddress {
                Button("Open System Settings") {
                    NSWorkspace.shared.open(address)
                }
                .buttonStyle(.borderedProminent)
            }
            if case .heldByAnotherApp(_, let holder) = issue, let holder {
                if holder.isApplePhotoImporter {
                    photoImporterActions
                } else if holder.isQuittableApp {
                    Button("Quit \(holder.displayName) and Try Again") {
                        model.quitHolder(holder)
                    }
                    .buttonStyle(.borderedProminent)
                    Text("Asks \(holder.displayName) to quit cleanly, then tries the phone again.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var photoImporterActions: some View {
        HStack(spacing: 10) {
            if model.photoImportClaimsAtPlugIn {
                Button("Stop Auto-Claiming") {
                    model.setPhotoImportAutoGrab(false)
                }
                .buttonStyle(.borderedProminent)
            }
            if model.photoImportDaemonDisabled != true {
                Button("Disable Importer…") {
                    model.requestDisablePhotoImporter()
                }
            }
        }
        if let error = model.photoImportError {
            Text(error)
                .font(.caption)
                .foregroundStyle(.red)
        }
    }
}

// MARK: - Transfers Popover

struct TransfersToolbarButton: View {
    var model: AppModel
    var ui: BrowserUIState

    var body: some View {
        let summary = model.queueSummary
        Button {
            ui.showingTransfers.toggle()
        } label: {
            HStack(spacing: 5) {
                if let fraction = summary.fraction {
                    ProgressView(value: fraction)
                        .progressViewStyle(.circular)
                        .controlSize(.mini)
                } else {
                    Image(systemName: "arrow.down.circle")
                }
                Text("\(model.queueItems.count)")
                    .monospacedDigit()
                    .font(.caption.weight(.medium))
            }
        }
        .help("Show active and recent transfers")
        .popover(
            isPresented: Binding(get: { ui.showingTransfers }, set: { ui.showingTransfers = $0 }),
            arrowEdge: .bottom
        ) {
            TransferPanel(model: model)
                .frame(width: 460)
        }
    }
}

struct TransferPanel: View {
    var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            let summary = model.queueSummary
            HStack(spacing: 8) {
                Text("Transfers").font(.headline)
                Text(summary.countText).monospacedDigit().foregroundStyle(.secondary)
                if let bytes = summary.bytesText {
                    Text(bytes).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer()
                Button("Pause") { model.pauseAll() }
                    .controlSize(.small)
                Button("Resume") { model.resumeAll() }
                    .controlSize(.small)
                Button("Clear") { model.clearFinished() }
                    .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            if let fraction = summary.fraction {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .controlSize(.small)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
            }
            Divider()

            List(model.queueItems) { entry in
                TransferRow(entry: entry, model: model)
            }
            .listStyle(.inset)
            .frame(height: min(CGFloat(model.queueItems.count) * 38 + 16, 260))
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
                    .frame(width: 110)
                Text(bytesText(progress: progress, total: total))
                    .font(.caption)
                    .monospacedDigit()
                    .frame(width: 92, alignment: .trailing)
            case .waiting:
                stateLabel("waiting")
            case .paused(let reason):
                stateLabel(reason.message)
                Button("Cancel") { model.cancel(entry) }
                    .controlSize(.small)
            case .finished(.copied(let bytes, _)), .finished(.replaced(let bytes, _)):
                Text("\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) ✓")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .finished(.skipped(let reason)):
                Text(reasonText(reason))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .finished:
                EmptyView()
            case .failed(let failure):
                Text(failure.message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Button("Retry") { model.retry(entry) }
                    .controlSize(.small)
            case .cancelled:
                Text("Cancelled")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Retry") { model.retry(entry) }
                    .controlSize(.small)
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
        Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }

    private func reasonText(_ reason: SkipReason) -> String {
        switch reason {
        case .alreadyThere, .sameFile: return "already on this Mac"
        case .alreadyOnPhone: return "already on the phone"
        }
    }
}

// MARK: - Sheets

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
                ForEach(Array(model.pickerRoute.enumerated()), id: \.offset) { _, name in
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

struct ImportSheet: View {
    var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let plan = model.importPlan {
                Label("Import New Photos", systemImage: "photo.on.rectangle.angled")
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
                    Spacer()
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

// MARK: - Screen capture

/// A picture of the phone's screen being taken: what's happening, and what came of it.
struct ScreenCaptureSheet: View {
    var capture: ScreenCaptureController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(capture.isGuided ? "Guided Scrolling Screenshot" : (capture.isScrolling ? "Scrolling Screenshot" : "Screenshot"), systemImage: capture.isScrolling ? "arrow.up.and.down.and.arrow.left.and.right" : "camera.viewfinder")
                .font(.headline)

            switch capture.phase {
            case .idle, .opening, .waitingForAuthorization, .photographing:
                connecting
            case .positioning:
                positioning
            case .scrolling:
                scrolling
            case .done:
                done
            case .failed:
                failed
            }

            HStack {
                Spacer()
                buttons
            }
        }
        .padding(20)
        .frame(width: 540)
    }

    private var connecting: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(capture.phase == .waitingForAuthorization
                     ? "Check the phone: look for \"Allow USB debugging?\" and tap Allow. Tick \"Always allow from this computer\" and this is the last time it asks."
                     : "Reading the phone's screen…")
            }
            Text("The screen is read over Android's USB debugging, with the cable already attached. Nothing is put on the phone.")
                .foregroundStyle(.secondary)
        }
    }

    /// The beat before the capture proper: the first frame its swipes are aimed from is
    /// taken of the chat as the person reads it, so they get it on the screen first.
    private var positioning: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("The phone is connected. Open the chat on it, positioned the way you read it — full-screen if you can — then press Start.")
            Text("Before anything is swiped, MacCopy reads from the screen itself where the chat's scrolling part sits: the bars at its edges are left out, and panes are split at their seams. Nothing is tapped on the phone until you press Start.")
                .foregroundStyle(.secondary)
        }
    }

    private var scrolling: some View {
        VStack(alignment: .leading, spacing: 10) {
            preview
            Text(capture.isStopping
                 ? "Stopping. What's been captured so far is kept."
                 : capture.isGuided
                 ? "Scroll the chat upward yourself, at a reading pace. MacCopy only watches: nothing is tapped on the phone in this mode. It joins as you go and finishes when you've stopped for a moment."
                 : "Swiping back toward the start of what's on the screen. Leave the phone alone: it stops by itself when there's nothing older to show, and at once if anything else comes up on the screen.")
                .foregroundStyle(.secondary)
            if let hint = capture.hint {
                Label(hint, systemImage: "hand.draw")
                    .foregroundStyle(.orange)
            }
            if capture.isGuided {
                Text("\(capture.screens.formatted(.number.precision(.fractionLength(1)))) screen\(capture.screens < 2 ? "" : "s")")
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
            } else {
                Text("\(capture.swipes) swipe\(capture.swipes == 1 ? "" : "s") · \(capture.screens.formatted(.number.precision(.fractionLength(1)))) screen\(capture.screens < 2 ? "" : "s")")
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: 10) {
            preview
            if capture.wasStopped {
                Label("Stopped with \(capture.sizeDescription). The start of what was on the screen may not be reached.", systemImage: "stop.circle")
            } else if let ending = capture.ending {
                Text(ending.message)
                Label("What was captured up to then is here: \(capture.sizeDescription).", systemImage: "exclamationmark.triangle")
            } else if capture.isScrolling {
                Text("The whole of what was on the screen, \(capture.sizeDescription), oldest at the top.")
            } else {
                Text(capture.sizeDescription)
            }
            // Said with the picture kept, not as a failure: a screen that never moved is
            // either already whole or one the swiping can't reach, and only the person
            // looking at it can tell which.
            if capture.isScrolling, let hint = capture.hint {
                Label(hint, systemImage: "hand.draw")
                    .foregroundStyle(.orange)
            }
            // The intruder was quite possibly the Allow box again: this connection needed it,
            // and the box is the one thing a phone that keeps forgetting shows by itself.
            if capture.ending == .screenChanged, case .builtIn(remembered: false) = capture.via {
                Text("If that was the \"Allow USB debugging?\" box again, the adb command can read the screen without it: Settings → Screenshots.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let via = capture.via, let caption = via.caption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(capture.savedTo, id: \.absoluteString) { url in
                Label("Saved to \(url.path)", systemImage: "checkmark.circle")
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let failure = capture.failure {
                Label(failure.message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        }
    }

    private var failed: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(capture.failure?.message ?? "Something went wrong.")
            if let advice = capture.failure?.advice {
                Label(advice.title, systemImage: advice.systemImage)
                    .font(.headline)
                    .padding(.top, 4)
                Text(advice.explanation)
                    .foregroundStyle(.secondary)
                ForEach(Array(advice.steps.enumerated()), id: \.offset) { index, step in
                    Text("\(index + 1). \(step)")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The picture so far, as much of it as there is, always whole.
    @ViewBuilder
    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .underPageBackgroundColor))
            if let image = capture.preview {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(8)
            }
        }
        .frame(height: 320)
    }

    @ViewBuilder
    private var buttons: some View {
        switch capture.phase {
        case .idle, .opening, .waitingForAuthorization, .photographing:
            Button("Cancel") { capture.dismiss() }
                .keyboardShortcut(.cancelAction)
        case .positioning:
            Button("Cancel") { capture.dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Start") { capture.start() }
                .keyboardShortcut(.defaultAction)
        case .scrolling:
            Button("Stop and Keep What's Captured") { capture.stop() }
                .keyboardShortcut(.defaultAction)
                .disabled(capture.isStopping)
        case .done:
            Button("Done") { capture.dismiss() }
            Button("Save…") { capture.saveViaPanel() }
                .keyboardShortcut(.defaultAction)
        case .failed:
            Button("Done") { capture.dismiss() }
                .keyboardShortcut(.defaultAction)
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    var model: AppModel

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("General", systemImage: "gearshape") }
            importerTab
                .tabItem { Label("Photo Import", systemImage: "photo.on.rectangle") }
        }
        .frame(width: 480, height: 480)
    }

    private var generalTab: some View {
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

            Section("Startup & Info") {
                Toggle("Open MacCopy when I log in", isOn: Binding(
                    get: { model.loginEnabled },
                    set: { model.setLoginItem($0) }
                ))
                if let error = model.loginError {
                    Text(error).foregroundStyle(.red)
                }
                LabeledContent("Version", value: AppModel.version)
            }

            Section("Screenshots") {
                Picker("Read the phone's screen with:", selection: Binding(
                    get: { model.screenBackend },
                    set: { model.screenBackend = $0 }
                )) {
                    ForEach(ScreenBackend.allCases, id: \.self) { backend in
                        Text(backend.description).tag(backend)
                    }
                }
                TextField(
                    "Path to the adb command, when it isn't in the usual places",
                    text: Binding(
                        get: { model.adbPath },
                        set: { model.adbPath = $0 }
                    )
                )
                Text("MacCopy reads the screen itself, over the cable. The adb command that comes with Android's platform-tools can do it too, which suits a phone that keeps asking to be allowed; Automatic switches to it only when that happens.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if model.screenFallbackEngaged {
                    Text("The adb command is doing the reading, because the phone kept asking to be allowed.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Try MacCopy's own stack again") {
                        model.retryBuiltinScreen()
                    }
                }
                if let carried = model.carriedADB {
                    Text("The adb command in use: \(carried.description), carried by MacCopy or downloaded by it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let latest = model.adbUpdate {
                    Text("A newer adb is available from Google: \(latest.revision)\(latest.released.map { " (" + CarriedADB.dateText($0) + ")" } ?? "").")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("Download and Use") {
                            Task { await model.downloadADBUpdate() }
                        }
                        .disabled(model.adbUpdateState == .downloading)
                        if model.adbUpdateState == .downloading {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                if case .failed(let message) = model.adbUpdateState {
                    Text(message).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var importerTab: some View {
        Form {
            Section("Importing photos") {
                Toggle("Include videos", isOn: Binding(
                    get: { model.importVideos },
                    set: { model.importVideos = $0 }
                ))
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
                Text("Plugging a phone in wakes Apple's import service, which claims it before anything else can open it. With this on, MacCopy politely asks it to stop.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let stoodDown = model.lastStoodDownImporter {
                    Label("Asked \(stoodDown) to stand down.", systemImage: "checkmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle("Disable Apple's photo importer entirely", isOn: Binding(
                    get: { model.photoImportDaemonDisabled == true },
                    set: { $0 ? model.requestDisablePhotoImporter() : model.setPhotoImportDaemonDisabled(false) }
                ))
                Text("Until it's switched back on, Photos and Image Capture can't import from cameras.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let error = model.photoImportError {
                    Text(error).foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Shared helpers

private extension String {
    func truncated(to length: Int) -> String {
        count <= length ? self : prefix(length - 1) + "…"
    }
}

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
