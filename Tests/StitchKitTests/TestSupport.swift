import CoreGraphics
import Foundation
import Testing
@testable import StitchKit

/// A screen that is all black, as one from an app that forbids screenshots comes back.
struct BlankScreen: ScrollingScreen {
    func capture() async throws -> ScreenFrame {
        ScreenFrame(width: 240, height: 520, rgba: (0, 0, 0, 255))
    }

    func swipe(x1: Int, y1: Int, x2: Int, y2: Int, millis: Int) async throws {}
}

extension ScreenFrame {
    /// The pixels of one row.
    func row(_ y: Int) -> [UInt8] {
        Array(pixels[(y * width * 4)..<((y + 1) * width * 4)])
    }

    /// The pixels of one row, only in `columns`.
    func row(_ y: Int, columns: Range<Int>) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(columns.count * 4)
        for x in columns {
            let at = (y * width + x) * 4
            out.append(contentsOf: pixels[at..<(at + 4)])
        }
        return out
    }
}

func picture(from images: [CapturedImage]) throws -> ScreenFrame {
    try ScreenFrame(png: try #require(images.first).png)
}

/// Which row of the conversation the picture starts at, and which of its rows aren't the
/// list's. The first row with something in it says where the picture starts, since few rows
/// of the list look alike. The floating button may cover the newest rows, and the first
/// `covered` rows, where a date pinned under the title sits when the capture stopped
/// partway down, are left out of the count.
func check(_ picture: ScreenFrame, against chat: SimulatedConversation, covered: Int = 0) -> (startsAt: Int, wrong: [Int]) {
    let list = chat.content
    let blank = list.row(0)
    let rows = Array(stride(from: covered, to: picture.height, by: 7))
    var startsAt = 0
    for row in rows {
        let probe = picture.row(row)
        guard probe != blank else { continue }
        let alike = (0..<list.height).filter { !chat.floatingButtonRows.contains($0) && list.row($0) == probe }
        if alike.count == 1 {
            startsAt = alike[0] - row
            break
        }
    }
    var wrong: [Int] = []
    for row in rows {
        let listRow = row + startsAt
        if listRow < 0 {
            if picture.row(row) != blank { wrong.append(row) }
        } else if listRow >= list.height {
            wrong.append(row)
        } else if !chat.floatingButtonRows.contains(listRow), list.row(listRow) != picture.row(row) {
            wrong.append(row)
        }
    }
    return (startsAt, wrong)
}


/// A unique temporary directory; the caller removes it when done.
func makeTemporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("maccopy-stitch-tests-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
