import ADBKit
import CoreGraphics
import Foundation

/// A conversation the way a chat app draws it: a tall list of bubbles with date markers, under
/// a title bar and above a message box, with a date pinned under the title and a floating button
/// in the corner. Everything is rectangles, so no fonts are involved, and every line of "text"
/// is its own pattern, so no two stretches of the list look alike.
///
/// Drawn at 240 by 520 and scaled up whole, so every edge stays on a pixel.
public final class SimulatedConversation {
    public static let unitWidth = 240
    public static let unitHeight = 520
    public static let unitBand = 72..<460

    public let scale: Int
    public let width: Int
    public let screenHeight: Int
    public let bandTop: Int
    public let bandBottom: Int
    /// The list by itself, as one tall picture.
    public let content: ScreenFrame
    /// Row of the list shown at the top of the scrolling part. 0 is the oldest message.
    public private(set) var offset: Int
    /// How far the whole list is dragged down past its top, as a phone lets it go before it
    /// springs back.
    public var pull = 0
    private let pinnedHeight = 20
    private let floatingSide = 32

    public var bandHeight: Int { bandBottom - bandTop }
    public var oldest: Int { 0 }
    public var newest: Int { max(0, content.height - bandHeight) }

    public init(scale: Int = 1, bubbles: Int = 60, seed: UInt64 = 7) {
        precondition(scale >= 1)
        self.scale = scale
        width = Self.unitWidth * scale
        screenHeight = Self.unitHeight * scale
        bandTop = Self.unitBand.lowerBound * scale
        bandBottom = Self.unitBand.upperBound * scale
        content = Self.list(bubbles: bubbles, seed: seed, scale: scale)
        offset = max(0, content.height - (bandBottom - bandTop))
    }

    /// Scrolls to show `row` of the list at the top of the scrolling part.
    public func scrollTo(_ row: Int) {
        offset = min(max(0, row), max(0, content.height - bandHeight))
    }

    /// What the screen looks like now.
    public func frame() -> ScreenFrame {
        let list = content
        let shown = offset - pull
        let scale = CGFloat(scale)
        let w = CGFloat(Self.unitWidth)
        let screenHeight = CGFloat(Self.unitHeight)
        let topBar = CGFloat(Self.unitBand.lowerBound)
        let bottomBar = CGFloat(Self.unitBand.upperBound)
        let pinnedHeight = CGFloat(pinnedHeight)
        let floatingSide = CGFloat(floatingSide)
        return ScreenFrame.rendering(width: width, height: self.screenHeight) { context in
            // Coordinates from here on are in the 240 by 520 the conversation is laid out in,
            // from the top left, the way a list is.
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: 0, y: screenHeight)
            context.scaleBy(x: 1, y: -1)

            // Status bar and title.
            Self.fill(context, CGRect(x: 0, y: 0, width: w, height: topBar), (0x07, 0x5E, 0x54))
            Self.fill(context, CGRect(x: 96, y: 6, width: 48, height: 12), (0xFF, 0xFF, 0xFF))
            for index in 0..<5 {
                Self.fill(context, CGRect(x: 16 + index * 12, y: 40, width: 8, height: 8), (0xFF, 0xFF, 0xFF))
            }

            // The list, only within its own part of the screen: above and below it stay as
            // drawn, as a real app's views would. Past the top of the list there's background.
            context.saveGState()
            context.clip(to: CGRect(x: 0, y: topBar, width: w, height: bottomBar - topBar))
            Self.fill(context, CGRect(x: 0, y: topBar, width: w, height: bottomBar - topBar), (0xEE, 0xE8, 0xDF))
            // A picture is drawn right way up in ordinary coordinates, and these are flipped,
            // so the list gets its own upright frame to be drawn in.
            // The list's row 0, in the layout's own units; `shown` counts scaled pixels.
            let listTop = topBar - CGFloat(shown) / scale
            context.translateBy(x: 0, y: listTop + CGFloat(list.height) / scale)
            context.scaleBy(x: 1, y: -1)
            context.draw(list.cgImage()!, in: CGRect(x: 0, y: 0, width: w, height: CGFloat(list.height) / scale))
            context.restoreGState()

            // The date pinned under the title, once the list has moved at all.
            if shown > 0 {
                Self.fill(context, CGRect(x: w / 2 - 36, y: topBar + 2, width: 72, height: pinnedHeight - 6), (0xDD, 0xDD, 0xE4))
                Self.fill(context, CGRect(x: w / 2 - 24, y: topBar + 8, width: 48, height: 6), (0x33, 0x33, 0x44))
            }

            // The message box.
            Self.fill(context, CGRect(x: 0, y: bottomBar, width: w, height: screenHeight - bottomBar), (0xFF, 0xFF, 0xFF))
            Self.fill(context, CGRect(x: 8, y: bottomBar + 14, width: w - 64, height: 28), (0xF0, 0xF0, 0xF4))
            Self.fill(context, CGRect(x: w - 44, y: bottomBar + 14, width: 28, height: 28), (0x07, 0x5E, 0x54))

            // The floating button, once there's something to jump back down to.
            if shown > 0 {
                context.setFillColor(CGColor(red: 0.03, green: 0.37, blue: 0.33, alpha: 1))
                context.fillEllipse(in: CGRect(x: w - 12 - floatingSide, y: bottomBar - 12 - floatingSide, width: floatingSide, height: floatingSide))
            }
        }
    }

    /// Rows of the list, from the top of the list down, that the floating button hides when
    /// the list is scrolled to the bottom.
    public var floatingButtonRows: Range<Int> { (content.height - (12 + floatingSide) * scale)..<(content.height - 12 * scale) }

    /// Columns the floating button covers.
    public var floatingButtonColumns: Range<Int> { (width - (12 + floatingSide) * scale)..<(width - 12 * scale) }

    private static func fill(_ context: CGContext, _ rect: CGRect, _ color: (UInt8, UInt8, UInt8)) {
        context.setFillColor(red: Double(color.0) / 255, green: Double(color.1) / 255, blue: Double(color.2) / 255, alpha: 1)
        context.fill(rect)
    }

    private static func round(_ context: CGContext, _ rect: CGRect, radius: CGFloat) {
        context.beginPath()
        context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
    }

    /// The list: bubbles of one to four lines, a line being three to six word-shaped blocks,
    /// with a date marker every dozen bubbles.
    private static func list(bubbles: Int, seed: UInt64, scale: Int) -> ScreenFrame {
        struct Layout {
            var bubbles: [(rect: CGRect, mine: Bool, lines: [[CGRect]])] = []
            var markers: [CGRect] = []
            var height: CGFloat = 0
        }
        var state = seed == 0 ? 1 : seed
        func random(_ upper: UInt64) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % upper)
        }
        let width = unitWidth
        var layout = Layout()
        var y: CGFloat = 6
        let lineHeight: CGFloat = 16
        for index in 0..<bubbles {
            if index > 0, index % 12 == 0 {
                layout.markers.append(CGRect(x: CGFloat(width / 2 - 40), y: y, width: 80, height: 20))
                y += 32
            }
            let mine = random(2) == 1
            let lines = 1 + random(4)
            var lineRects: [[CGRect]] = []
            for _ in 0..<lines {
                var rects: [CGRect] = []
                var x: CGFloat = 10
                let words = 3 + random(4)
                for _ in 0..<words {
                    let wordWidth = CGFloat(10 + random(28))
                    guard x + wordWidth < CGFloat(width) - 20 else { break }
                    rects.append(CGRect(x: x, y: 0, width: wordWidth, height: 9))
                    x += wordWidth + 5
                }
                lineRects.append(rects)
            }
            let widest = lineRects.map { $0.last.map { $0.maxX } ?? 0 }.max() ?? 60
            let bubbleWidth = min(CGFloat(width - 24), widest + 14)
            let bubbleHeight = CGFloat(lines) * lineHeight + 12
            let x: CGFloat = mine ? CGFloat(width) - 12 - bubbleWidth : 12
            let rect = CGRect(x: x, y: y, width: bubbleWidth, height: bubbleHeight)
            var placed: [[CGRect]] = []
            for (lineIndex, line) in lineRects.enumerated() {
                placed.append(line.map { word in
                    CGRect(x: word.minX, y: rect.minY + 6 + CGFloat(lineIndex) * lineHeight, width: word.width, height: word.height)
                })
            }
            layout.bubbles.append((rect: rect, mine: mine, lines: placed))
            y += bubbleHeight + 10
        }
        layout.height = y + 6
        let height = Int(layout.height.rounded(.up))
        return ScreenFrame.rendering(width: width * scale, height: height * scale) { context in
            context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            context.translateBy(x: 0, y: layout.height)
            context.scaleBy(x: 1, y: -1)
            fill(context, CGRect(x: 0, y: 0, width: CGFloat(width), height: layout.height), (0xEE, 0xE8, 0xDF))
            for marker in layout.markers {
                round(context, marker, radius: 10)
                context.setFillColor(CGColor(red: 0.87, green: 0.87, blue: 0.89, alpha: 1))
                context.fillPath()
                fill(context, CGRect(x: marker.minX + 16, y: marker.minY + 7, width: 48, height: 6), (0x33, 0x33, 0x44))
            }
            for bubble in layout.bubbles {
                round(context, bubble.rect, radius: 12)
                context.setFillColor(bubble.mine ? CGColor(red: 0.86, green: 0.97, blue: 0.78, alpha: 1) : CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                context.fillPath()
                for line in bubble.lines {
                    for word in line {
                        fill(context, word, (0x22, 0x22, 0x28))
                    }
                }
            }
        }
    }
}

/// The simulated conversation as something a capture can drive, and as the screen of a
/// `SimulatedAdbd`. Each swipe starts the list moving, with a fling that carries it a quarter
/// of the drag again, and each capture is a moment later with the list half the rest of the way
/// there. At the top of the list the screen is dragged past its end and springs back.
public final class SimulatedChatScreen: ScrollingScreen, SimulatedDisplay, @unchecked Sendable {
    public let chat: SimulatedConversation
    private let lock = NSLock()
    private var target: Int
    private var pull = 0
    private var pullTarget = 0
    private var swipes = 0
    /// How many times the usual distance the list goes per swipe, to lose the thread on purpose.
    public var distanceMultiplier = 1
    /// After this many swipes, a call comes in and takes the screen over.
    public var takeoverAfterSwipes: Int?
    private var takeoverFrame: ScreenFrame?
    public private(set) var captures = 0

    public init(_ chat: SimulatedConversation = SimulatedConversation()) {
        self.chat = chat
        target = chat.offset
    }

    public var swipeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return swipes
    }

    // MARK: For a capture

    public func capture() async throws -> ScreenFrame {
        shown()
    }

    public func swipe(x1: Int, y1: Int, x2: Int, y2: Int, millis: Int) async throws {
        startSwipe(drag: y2 - y1)
    }

    // MARK: For a simulated phone

    public func screenPNG() -> Data {
        shown().png()
    }

    public func drag(x1: Int, y1: Int, x2: Int, y2: Int, millis: Int) {
        startSwipe(drag: y2 - y1)
    }

    /// What this look finds on the screen: a moment has passed and the list is half the rest
    /// of the way to where it's going, unless something else has taken the screen.
    private func shown() -> ScreenFrame {
        lock.lock()
        defer { lock.unlock() }
        captures += 1
        if let takeoverFrame { return takeoverFrame }
        if chat.offset != target {
            chat.scrollTo(chat.offset + (target - chat.offset) / 2 + (target > chat.offset ? 1 : -1))
        }
        if pull != pullTarget {
            pull += (pullTarget - pull) / 2 + (pullTarget > pull ? 1 : -1)
        }
        chat.pull = pull
        return chat.frame()
    }

    private func startSwipe(drag: Int) {
        lock.lock()
        defer { lock.unlock() }
        swipes += 1
        if let takeoverAfterSwipes, swipes >= takeoverAfterSwipes {
            takeoverFrame = ScreenFrame(width: chat.width, height: chat.screenHeight, rgba: (0xCC, 0x11, 0x11, 255))
            return
        }
        let drag = drag * distanceMultiplier
        let goal = chat.offset - drag - drag / 4
        if goal <= 0 {
            target = 0
            pull = max(pull, 60)
            pullTarget = 0
        } else {
            target = goal
            pullTarget = 0
        }
    }
}
