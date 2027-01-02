import CoreGraphics
import Foundation

@testable import StitchKit

/// A chat in a half-screen window over a still browser page, with the browser's tab strip
/// above and a navigation bar below — the layout a phone keeps a chat in when something
/// else is playing behind it. A swipe lands inside the window or it does nothing at all,
/// the way a finger outside a window does: this is what a capture's first swipes have to
/// find for themselves.
final class SplitChatScreen: ScrollingScreen, @unchecked Sendable {
    let chat: SimulatedConversation
    /// The rows of the screen the chat window covers.
    let windowTop = 210
    let windowBottom = 470
    /// A window that rolls toward its start when pushed up: the newest message sits at the
    /// window's top, the oldest at its bottom, and a downward pull only moves the window.
    let inverted: Bool
    private let lock = NSLock()
    /// Row of the list shown at the top of the window. 0 is the oldest message.
    private var offset: Int
    private var target: Int
    /// Inverted only: how far the window has rolled from its newest end, and where the
    /// last push left it going — the list arrives there only as the capture looks, the
    /// way a real list animates.
    private var scrolled = 0
    private var scrolledTarget = 0
    private var swipes = 0
    private var down = 0
    private var up = 0
    private var outside = 0
    private var captures = 0

    init(_ chat: SimulatedConversation = SimulatedConversation(bubbles: 14), inverted: Bool = false) {
        self.chat = chat
        self.inverted = inverted
        offset = max(0, chat.content.height - (windowBottom - windowTop))
        target = offset
    }

    var swipeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return swipes
    }

    var downSwipes: Int {
        lock.lock()
        defer { lock.unlock() }
        return down
    }

    var upSwipes: Int {
        lock.lock()
        defer { lock.unlock() }
        return up
    }

    /// Swipes that fell outside the window's own rows and did nothing.
    var outsideSwipes: Int {
        lock.lock()
        defer { lock.unlock() }
        return outside
    }

    var captureCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return captures
    }

    /// Inverted only: rolls the window away from its newest end before the capture starts.
    func preRoll(_ rows: Int) {
        lock.lock()
        defer { lock.unlock() }
        let most = max(0, chat.content.height - (windowBottom - windowTop))
        scrolled = min(max(rows, 0), most)
        scrolledTarget = scrolled
    }

    // MARK: For a capture

    func capture() async throws -> ScreenFrame {
        lock.lock()
        defer { lock.unlock() }
        captures += 1
        if offset != target {
            offset += (target - offset) / 2 + (target > offset ? 1 : -1)
        }
        if scrolled != scrolledTarget {
            scrolled += (scrolledTarget - scrolled) / 2 + (scrolledTarget > scrolled ? 1 : -1)
        }
        return draw()
    }

    func swipe(x1: Int, y1: Int, x2: Int, y2: Int, millis: Int) async throws {
        lock.lock()
        defer { lock.unlock() }
        swipes += 1
        let drag = y2 - y1
        // Outside the window's own rows, a finger does nothing, whichever way the window
        // rolls: the page behind isn't the chat, and bars don't scroll.
        guard y1 > windowTop + 8, y2 > windowTop + 8, y1 < windowBottom - 8, y2 < windowBottom - 8 else {
            outside += 1
            return
        }
        if inverted {
            if drag < 0 {
                up += 1
                // A push up rolls toward the start: the fling carries a quarter again.
                let most = max(0, chat.content.height - (windowBottom - windowTop))
                scrolledTarget = min(most, scrolledTarget - drag - (-drag) / 4)
            } else {
                down += 1
            }
            return
        }
        guard drag > 0 else {
            up += 1
            return
        }
        // The same arithmetic as a full-screen chat: a drag carries a fling a quarter of
        // itself again, and the list arrives at it only as the capture looks.
        target = max(0, offset - drag - drag / 4)
    }

    // MARK: Drawing

    private func draw() -> ScreenFrame {
        let list = chat.content
        let width = chat.width
        let height = chat.screenHeight
        let windowTop = CGFloat(self.windowTop)
        let windowBottom = CGFloat(self.windowBottom)
        return ScreenFrame.rendering(width: width, height: height) { context in
            let w = CGFloat(width)
            let h = CGFloat(height)
            context.translateBy(x: 0, y: h)
            context.scaleBy(x: 1, y: -1)

            func fill(_ rect: CGRect, _ color: (UInt8, UInt8, UInt8)) {
                context.setFillColor(red: Double(color.0) / 255, green: Double(color.1) / 255, blue: Double(color.2) / 255, alpha: 1)
                context.fill(rect)
            }

            // The browser's tab strip, flat the way a bar is.
            fill(CGRect(x: 0, y: 0, width: w, height: 20), (0x22, 0x27, 0x2B))
            // The page behind the chat: dark, with lines of "text" — still, and nothing
            // that scrolls.
            fill(CGRect(x: 0, y: 20, width: w, height: windowTop - 20), (0x33, 0x38, 0x3D))
            for index in 0..<12 {
                let y = 30 + CGFloat(index) * 14
                fill(CGRect(x: 12 + CGFloat((index * 29) % 60), y: y, width: CGFloat(70 + (index * 41) % 130), height: 8), (0x8A, 0x92, 0x9A))
            }

            // The chat window: light, the conversation inside it, clipped to its rows.
            context.saveGState()
            context.clip(to: CGRect(x: 0, y: windowTop, width: w, height: windowBottom - windowTop))
            fill(CGRect(x: 0, y: windowTop, width: w, height: windowBottom - windowTop), (0xEE, 0xE8, 0xDF))
            if inverted {
                // Newest at the window's top, oldest at its bottom: the list drawn mirrored
                // within the window, rolled down by `scrolled`.
                let windowHeight = windowBottom - windowTop
                context.translateBy(x: 0, y: windowTop + windowHeight)
                context.scaleBy(x: 1, y: -1)
                context.draw(list.cgImage()!, in: CGRect(x: 0, y: windowHeight - CGFloat(list.height - 1 - scrolled), width: w, height: CGFloat(list.height)))
            } else {
                let listTop = windowTop - CGFloat(offset)
                context.translateBy(x: 0, y: listTop + CGFloat(list.height))
                context.scaleBy(x: 1, y: -1)
                context.draw(list.cgImage()!, in: CGRect(x: 0, y: 0, width: w, height: CGFloat(list.height)))
            }
            context.restoreGState()

            // The window's own edges, as panes have, and the navigation bar below: flat,
            // all of it, so it reads as bars rather than content.
            fill(CGRect(x: 0, y: windowTop - 3, width: w, height: 3), (0x11, 0x11, 0x11))
            fill(CGRect(x: 0, y: windowBottom, width: w, height: 3), (0x11, 0x11, 0x11))
            fill(CGRect(x: 0, y: windowBottom + 3, width: w, height: h - windowBottom - 3), (0x22, 0x27, 0x2B))
        }
    }
}

/// A screen that answers every swipe by doing nothing at all: content that could have
/// scrolled and didn't, the way a phone that ignores injected swiping looks from here.
final class StillScreen: ScrollingScreen, @unchecked Sendable {
    private let lock = NSLock()
    private let frame: ScreenFrame
    private var swipes = 0

    init() {
        // Bands of "text" on a page — enough texture to be a screen with something on it,
        // too even to be a bar and too uniform to be split into panes.
        frame = ScreenFrame.rendering(width: 240, height: 520) { context in
            context.translateBy(x: 0, y: 520)
            context.scaleBy(x: 1, y: -1)
            context.setFillColor(CGColor(srgbRed: 0.94, green: 0.93, blue: 0.9, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 240, height: 520))
            for band in 0..<26 {
                let y = CGFloat(band * 20)
                for line in 0..<3 {
                    let x = 14 + CGFloat((band * 47 + line * 61) % 90)
                    let wordWidth = CGFloat(30 + (band * 31 + line * 43) % 60)
                    context.setFillColor(CGColor(srgbRed: 0.2, green: 0.22, blue: 0.25, alpha: 1))
                    context.fill(CGRect(x: x, y: y + CGFloat(line * 6), width: wordWidth, height: 4))
                }
            }
        }
    }

    var swipeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return swipes
    }

    func capture() async throws -> ScreenFrame { frame }

    func swipe(x1: Int, y1: Int, x2: Int, y2: Int, millis: Int) async throws {
        lock.lock()
        defer { lock.unlock() }
        swipes += 1
    }
}

/// A half-screen comments/chat bottom sheet whose top header and bottom composer bar share
/// the exact same white background as the scrolling list (so `ScreenLayout` cannot split them
/// by brightness alone). Touching the header closes the sheet; touching the footer opens the
/// sending dialog.
final class HalfSheetHeaderFooterScreen: ScrollingScreen, @unchecked Sendable {
    let chat: SimulatedConversation
    let sheetTop = 210
    let listTop = 250
    let listBottom = 466
    let sheetBottom = 504
    private let lock = NSLock()
    private var scrolled = 0
    private var scrolledTarget = 0
    private var _closed = false
    private var _openedComposer = false

    init(_ chat: SimulatedConversation = SimulatedConversation(bubbles: 14)) {
        self.chat = chat
    }

    var closed: Bool { lock.withLock { _closed } }
    var openedComposer: Bool { lock.withLock { _openedComposer } }

    func scrollToBottom() {
        lock.withLock {
            let most = max(0, chat.content.height - (listBottom - listTop))
            scrolled = most
            scrolledTarget = most
        }
    }

    func capture() async throws -> ScreenFrame {
        lock.withLock {
            if scrolled != scrolledTarget {
                scrolled += (scrolledTarget - scrolled) / 2 + (scrolledTarget > scrolled ? 1 : -1)
            }
            return draw()
        }
    }

    func swipe(x1: Int, y1: Int, x2: Int, y2: Int, millis: Int) async throws {
        lock.withLock {
            let drag = y2 - y1
            if y1 >= sheetTop && y1 < listTop {
                _closed = true
                return
            }
            if y1 >= listBottom && y1 <= sheetBottom {
                _openedComposer = true
                return
            }
            guard !_closed, !_openedComposer, y1 >= listTop, y1 < listBottom else { return }
            let most = max(0, chat.content.height - (listBottom - listTop))
            if drag < 0 {
                scrolledTarget = min(most, scrolledTarget - drag - (-drag) / 4)
            } else if drag > 0 {
                // Pulling down when already at the top page closes Android's BottomSheetBehavior.
                if scrolled == 0 && scrolledTarget == 0 {
                    _closed = true
                } else {
                    scrolledTarget = max(0, scrolledTarget - drag - drag / 4)
                }
            }
        }
    }

    func pressKey(_ code: Int) async throws -> Bool {
        lock.withLock {
            switch code {
            case 122: // KEYCODE_MOVE_HOME
                scrolledTarget = 0
                return true
            case 92: // KEYCODE_PAGE_UP
                scrolledTarget = max(0, scrolledTarget - (listBottom - listTop))
                return true
            default:
                return false
            }
        }
    }

    func mouseScroll(x: Int, y: Int, vscroll: Int) async throws -> Bool {
        lock.withLock {
            guard !_closed, !_openedComposer, y >= listTop, y < listBottom else { return true }
            let most = max(0, chat.content.height - (listBottom - listTop))
            // 1 VSCROLL unit = 24px on this simulated display: positive scrolls up, negative down.
            scrolledTarget = min(most, max(0, scrolledTarget - vscroll * 24))
            return true
        }
    }

    private func draw() -> ScreenFrame {
        let list = chat.content
        let width = chat.width
        let height = chat.screenHeight
        return ScreenFrame.rendering(width: width, height: height) { context in
            let w = CGFloat(width)
            let h = CGFloat(height)
            context.translateBy(x: 0, y: h)
            context.scaleBy(x: 1, y: -1)

            func fill(_ rect: CGRect, _ color: (UInt8, UInt8, UInt8)) {
                context.setFillColor(red: Double(color.0) / 255, green: Double(color.1) / 255, blue: Double(color.2) / 255, alpha: 1)
                context.fill(rect)
            }

            // Dark video area above the half-sheet.
            fill(CGRect(x: 0, y: 0, width: w, height: CGFloat(sheetTop)), (0x18, 0x1A, 0x1E))

            if _closed {
                fill(CGRect(x: 0, y: CGFloat(sheetTop), width: w, height: h - CGFloat(sheetTop)), (0x18, 0x1A, 0x1E))
                return
            }

            // Entire white bottom sheet: same background for header, list, and footer.
            fill(CGRect(x: 0, y: CGFloat(sheetTop), width: w, height: CGFloat(sheetBottom - sheetTop)), (0xEE, 0xE8, 0xDF))

            // Header bar (title + close button) on the same background.
            fill(CGRect(x: 70, y: CGFloat(sheetTop + 16), width: 100, height: 10), (0x25, 0x28, 0x2E))
            fill(CGRect(x: w - 28, y: CGFloat(sheetTop + 12), width: 16, height: 16), (0xD0, 0xCC, 0xC4))

            // Scrollable list (inverted, newest at top).
            let listH = CGFloat(listBottom - listTop)
            context.saveGState()
            context.clip(to: CGRect(x: 0, y: CGFloat(listTop), width: w, height: listH))
            context.translateBy(x: 0, y: CGFloat(listTop) + listH)
            context.scaleBy(x: 1, y: -1)
            context.draw(list.cgImage()!, in: CGRect(x: 0, y: listH - CGFloat(list.height - 1 - scrolled), width: w, height: CGFloat(list.height)))
            context.restoreGState()

            // Footer composer pill ("Add comment...") on the same background.
            fill(CGRect(x: 12, y: CGFloat(listBottom + 8), width: w - 24, height: 22), (0xE0, 0xDC, 0xD4))

            // Gesture strip at bottom.
            fill(CGRect(x: 0, y: CGFloat(sheetBottom), width: w, height: h - CGFloat(sheetBottom)), (0xEE, 0xE8, 0xDF))
        }
    }
}
