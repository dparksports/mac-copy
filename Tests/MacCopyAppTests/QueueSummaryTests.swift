import Foundation
import Testing

import TransferKit
@testable import MacCopyApp
@testable import MTPKit

/// The maths behind the panel header and the Dock icon: what a queue's entries add up to.
@Suite struct QueueSummaryTests {
    /// A file entry of the given size (nil = the phone didn't say), in the given state.
    private func entry(size: UInt64?, state: TransferState) -> QueueEntry {
        let info = MTPObjectInfo(
            storageID: 1,
            format: MTPObjectFormat.exifJPEG.rawValue,
            size: size == nil ? UInt32(PhoneObject.unknownSize) : UInt32(size!),
            parent: PhoneObject.root,
            filename: "IMG_0001.jpg",
            created: nil,
            modified: nil
        )
        let object = PhoneObject(handle: 1, storageID: 1, parent: PhoneObject.root, info: info, datesAreUTC: false)
        let transfer = Transfer.download(object, in: ["DCIM"], to: URL(fileURLWithPath: "/tmp/IMG_0001.jpg"))
        return QueueEntry(transfer: transfer, state: state)
    }

    @Test func aMixedBatchAddsUp() {
        let items = [
            entry(size: 1_000, state: .finished(.copied(bytes: 1_000, to: URL(fileURLWithPath: "/tmp/a.jpg")))),
            entry(size: 500, state: .finished(.skipped(.alreadyThere(URL(fileURLWithPath: "/tmp/b.jpg"))))),
            entry(size: 2_000, state: .running(progress: 0.5, bytes: 1_000, total: 2_000)),
            entry(size: 500, state: .waiting),
            entry(size: 1_000, state: .failed(.phoneFull)),
        ]
        let summary = AppModel.QueueSummary.of(items)
        // Skipped counts as done: the file is already on this Mac.
        #expect(summary.finishedFiles == 2)
        #expect(summary.totalFiles == 5)
        #expect(summary.bytesCopied == 2_500)    // copied + skipped + half of the running one
        #expect(summary.bytesTotal == 5_000)
        #expect(summary.countText == "2 of 5")
        #expect(summary.bytesText != nil)
        #expect(summary.fraction == 0.5)
    }

    @Test func anUnknownSizeFallsBackToCountingFiles() {
        let items = [
            entry(size: nil, state: .waiting),
            entry(size: 1_000, state: .finished(.copied(bytes: 1_000, to: URL(fileURLWithPath: "/tmp/a.jpg")))),
        ]
        let summary = AppModel.QueueSummary.of(items)
        #expect(summary.bytesCopied == nil)
        #expect(summary.bytesTotal == nil)
        #expect(summary.fraction == 0.5)
    }

    @Test func anEmptyQueueHasNoFraction() {
        let summary = AppModel.QueueSummary.of([])
        #expect(summary.totalFiles == 0)
        #expect(summary.fraction == nil)
        #expect(summary.bytesText == nil)
    }

    @Test func aFinishedBatchIsWhole() {
        let items = [
            entry(size: 1_000, state: .finished(.copied(bytes: 1_000, to: URL(fileURLWithPath: "/tmp/a.jpg")))),
            entry(size: 1_000, state: .finished(.replaced(bytes: 1_000, at: URL(fileURLWithPath: "/tmp/b.jpg")))),
        ]
        let summary = AppModel.QueueSummary.of(items)
        #expect(summary.fraction == 1)
        #expect(summary.countText == "2 of 2")
    }
}
