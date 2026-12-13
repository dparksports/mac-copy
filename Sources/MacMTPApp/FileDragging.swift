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
        let image = DragBadge.image(count: entries.count, name: entries[0].name)
        let items = entries.map { entry -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: dragger.promiseProvider(for: entry))
            item.setDraggingFrame(
                CGRect(
                    x: here.x - image.size.width / 2,
                    y: here.y - image.size.height / 2,
                    width: image.size.width,
                    height: image.size.height
                ),
                contents: image
            )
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
                _ = try await self.model.downloadForDrag(entry, in: self.model.path.map(\.name), to: url)
                completionHandler(nil)
            } catch {
                completionHandler(error)
            }
        }
    }
}

/// The drag image: the first file's name, or how many files there are.
private enum DragBadge {
    static func image(count: Int, name: String) -> NSImage {
        let label: String
        if count == 1 {
            let shortened = name.count > 30 ? "\(name.prefix(29))…" : name
            label = shortened
        } else {
            label = "\(count) files"
        }
        let text = NSAttributedString(string: label, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.labelColor,
        ])
        let textSize = text.size()
        let size = NSSize(width: ceil(textSize.width) + 24, height: ceil(textSize.height) + 14)
        let image = NSImage(size: size)
        image.lockFocusFlipped(true)
        let rect = NSRect(origin: .zero, size: size)
        NSColor.windowBackgroundColor.withAlphaComponent(0.92).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
        NSColor.separatorColor.setStroke()
        NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7).stroke()
        text.draw(at: NSPoint(x: 12, y: 7))
        image.unlockFocus()
        return image
    }
}
