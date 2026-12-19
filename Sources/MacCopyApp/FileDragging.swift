import AppKit
import SwiftUI
import UniformTypeIdentifiers

import MTPKit
import TransferKit

// Dragging a file out of the window to Finder. A file isn't on this Mac until it has been
// copied off the phone, so the drag carries file promises (NSFilePromiseProvider): Finder
// chooses the folder when the files land on it, and the copies then run through the same
// transfer queue as everything else, showing their progress in the transfers panel.

/// Hosted behind the browser's file list. Invisible to clicks — it only watches mouse events to
/// notice when a drag out of the list begins, and hands it to the promise dragger.
struct FileDragSource: NSViewRepresentable {
    var model: AppModel

    func makeNSView(context: Context) -> DragWatcherView {
        let view = DragWatcherView()
        view.update(model: model)
        return view
    }

    func updateNSView(_ view: DragWatcherView, context: Context) {
        view.update(model: model)
    }
}

/// Watches for drags over the list without taking part in its clicks, selection or menus.
final class DragWatcherView: NSView {
    private var model: AppModel?
    private var dragger: FilePromiseDragger?
    private var monitor: Any?
    /// Where the press went down, so a click's small movements don't count as a drag.
    private var pressLocation: NSPoint?
    private var sessionUnderWay = false

    func update(model: AppModel) {
        self.model = model
        if let dragger {
            dragger.model = model
        } else {
            self.dragger = FilePromiseDragger(model: model)
        }
    }

    // Clicks belong to the List; this view is only a bystander.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        } else if monitor == nil {
            // Doesn't consume what it watches, so the List sees every event as usual.
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
                self?.watch(event)
                return event
            }
        }
    }

    private func watch(_ event: NSEvent) {
        guard let model else { return }
        if event.type == .leftMouseUp {
            pressLocation = nil
            return
        }
        // The cursor has to still be over the list, and to have moved far enough from where the
        // press went down for this to be a drag rather than a click's tremor. The List has
        // already handled the press itself, so an unselected row is selected by now and the
        // drag carries the whole selection, the way Finder behaves.
        let here = convert(event.locationInWindow, from: nil)
        guard bounds.contains(here) else {
            pressLocation = nil
            return
        }
        let origin = pressLocation ?? here
        pressLocation = origin
        guard !sessionUnderWay, model.diagnosis.isReady, !model.selection.isEmpty,
              abs(here.x - origin.x) > 4 || abs(here.y - origin.y) > 4 else { return }
        let entries = FilePromiseDragger.draggableEntries(model.entries, selection: model.selection)
        guard !entries.isEmpty, let dragger else { return }

        sessionUnderWay = true
        model.isDraggingOut = true
        // Reports of a drag carrying the wrong file are decided by what was promised here, so
        // the diagnostics report records the pick as the drag saw it.
        model.log.info("app", "Dragging out \(entries.count) file(s): \(entries.map(\.name).joined(separator: ", "))")
        // One card per file, fanned down-right like a grabbed pile; the last card sits at the
        // cursor, on top, and carries the chip saying how many files are coming.
        let items = entries.enumerated().map { index, entry -> NSDraggingItem in
            let card = DragCard.image(
                entry: entry,
                thumbnail: model.thumbnail(for: entry),
                badge: index == entries.count - 1 && entries.count > 1 ? entries.count : nil
            )
            let origin = CGPoint(
                x: here.x - card.size.width / 2 + CGFloat(index) * 16,
                y: here.y - card.size.height / 2 - CGFloat(index) * 14
            )
            let item = NSDraggingItem(pasteboardWriter: dragger.promiseProvider(for: entry))
            item.setDraggingFrame(CGRect(origin: origin, size: card.size), contents: card)
            return item
        }
        beginDraggingSession(with: items, event: event, source: self)
    }
}

extension DragWatcherView: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        sessionUnderWay = false
        model?.isDraggingOut = false
    }
}

/// Makes the promises, and writes each one once a destination has been chosen for it.
final class FilePromiseDragger: NSObject, NSFilePromiseProviderDelegate {
    fileprivate var model: AppModel
    private let workQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        return queue
    }()

    init(model: AppModel) {
        self.model = model
    }

    func promiseProvider(for entry: PhoneObject) -> NSFilePromiseProvider {
        let provider = NSFilePromiseProvider(fileType: Self.fileType(for: entry), delegate: self)
        provider.userInfo = entry
        return provider
    }

    /// The selected files a drag from the list carries. Folders aren't promised yet, so they
    /// stay behind even when selected.
    static func draggableEntries(_ entries: [PhoneObject], selection: Set<UInt32>) -> [PhoneObject] {
        entries.filter { selection.contains($0.handle) && !$0.isDirectory }
    }

    static func fileType(for entry: PhoneObject) -> String {
        UTType(filenameExtension: entry.fileExtension)?.identifier ?? UTType.data.identifier
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType type: String) -> String {
        (filePromiseProvider.userInfo as? PhoneObject)?.name ?? "file"
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        workQueue
    }

    /// A destination has been chosen: copy the file there through the queue.
    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        guard let entry = filePromiseProvider.userInfo as? PhoneObject else {
            completionHandler(TransferFailure.rejected("Nothing to copy."))
            return
        }
        Task { @MainActor in
            do {
                _ = try await self.model.downloadForDrag(entry, in: self.model.currentFolderRoute, to: url)
                completionHandler(nil)
            } catch {
                completionHandler(error)
            }
        }
    }
}

/// The drag picture for one file: a white card holding the file's picture — a thumbnail fetched
/// from the phone when there is one, the file type's icon otherwise — and, on one card of
/// several, a chip saying how many files are being carried.
private enum DragCard {
    static func image(entry: PhoneObject, thumbnail: NSImage?, badge: Int?) -> NSImage {
        let size = NSSize(width: 76, height: 92)
        let image = NSImage(size: size)
        image.lockFocusFlipped(true)
        let rect = NSRect(origin: .zero, size: size)
        NSColor.white.withAlphaComponent(0.96).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).fill()
        NSColor.black.withAlphaComponent(0.15).setStroke()
        NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10).stroke()

        // The middle holds a real picture, aspect-filled; without one, the file type's icon.
        let content = rect.insetBy(dx: 7, dy: 14)
        if let thumbnail {
            aspectFill(thumbnail, in: content, radius: 5)
        } else {
            let type = UTType(FilePromiseDragger.fileType(for: entry)) ?? UTType.data
            let icon = NSWorkspace.shared.icon(for: type)
            let scale = min(content.width / icon.size.width, content.height / icon.size.height)
            let fitted = NSSize(width: icon.size.width * scale, height: icon.size.height * scale)
            icon.draw(
                in: NSRect(x: content.midX - fitted.width / 2, y: content.midY - fitted.height / 2, width: fitted.width, height: fitted.height),
                from: .zero, operation: .sourceOver, fraction: 1
            )
        }

        if let badge {
            let text = NSAttributedString(string: "\(badge)", attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: NSColor.white,
            ])
            let width = ceil(text.size().width) + 14
            let chip = NSRect(x: rect.maxX - width - 5, y: rect.minY + 5, width: width, height: 18)
            NSColor.black.withAlphaComponent(0.72).setFill()
            NSBezierPath(roundedRect: chip, xRadius: 9, yRadius: 9).fill()
            text.draw(at: NSPoint(x: chip.midX - text.size().width / 2, y: chip.midY - text.size().height / 2))
        }
        image.unlockFocus()
        return image
    }

    /// Draws the picture covering the rectangle, cropped to its centre, corners rounded.
    private static func aspectFill(_ image: NSImage, in rect: NSRect, radius: CGFloat) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).addClip()
        let scale = max(rect.width / image.size.width, rect.height / image.size.height)
        let covering = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(
            in: NSRect(x: rect.midX - covering.width / 2, y: rect.midY - covering.height / 2, width: covering.width, height: covering.height),
            from: .zero, operation: .sourceOver, fraction: 1
        )
        NSGraphicsContext.restoreGraphicsState()
    }
}
