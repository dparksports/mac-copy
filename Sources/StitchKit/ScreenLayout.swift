import Foundation

/// What one frame says about where a screen's scrolling part probably is: edge strips that
/// look like bars, and the seams between panes — the boundary a chat in a half-screen window
/// makes with whatever is behind it. Motion is what proves it; this only aims the first
/// swipes, and the moment anything moves, the stitcher's own measurement of the rows that
/// scrolled is what takes over from there.
public struct ScreenLayout: Sendable, Equatable {
    /// A stretch of the screen that could be the scrolling part.
    public struct Region: Sendable, Equatable {
        /// The region's first row.
        public let top: Int
        /// One past the region's last row.
        public let bottom: Int

        init(top: Int, bottom: Int) {
            self.top = top
            self.bottom = bottom
        }

        public var height: Int { bottom - top }
    }

    /// Stretches of the screen that could be scrolling, top to bottom. Bar-like strips at
    /// the screen's edges are left out of every one of them.
    public let regions: [Region]
    /// Rows at the top of the screen that look like a bar, as `screencap` shows them: a
    /// navigation gesture's strip, a solid status background.
    public let topBarRows: Int
    /// The same at the bottom.
    public let bottomBarRows: Int

    public init(frame: ScreenFrame) {
        let signature = Signature(frame)
        let columns = signature.columns
        var means = [Double](repeating: 0, count: frame.height)
        var spreads = [Int](repeating: 0, count: frame.height)
        for row in 0..<frame.height {
            var sum = 0
            var low = 255
            var high = 0
            for column in 0..<columns {
                let value = Int(signature.values[row * columns + column])
                sum += value
                low = min(low, value)
                high = max(high, value)
            }
            means[row] = Double(sum) / Double(columns)
            spreads[row] = high - low
        }

        // A bar is a run of rows that hardly differ across the screen, against one of its
        // edges. Only edge runs count: a stretch of plain wallpaper mid-list is content,
        // whatever it looks like, and never rules anything out.
        let flatSpread = 8
        let leastBarRows = 10
        let mostBarRows = frame.height / 3
        var topBar = 0
        while topBar < mostBarRows, spreads[topBar] <= flatSpread { topBar += 1 }
        if topBar < leastBarRows { topBar = 0 }
        var bottomBar = 0
        while bottomBar < mostBarRows, spreads[frame.height - 1 - bottomBar] <= flatSpread { bottomBar += 1 }
        if bottomBar < leastBarRows { bottomBar = 0 }

        // A seam is where the screen's material changes: one pane giving way to another, as
        // a half-screen window's edge does. Long windows either side of a row are compared,
        // long enough that a line of text against a bubble's padding averages out of them —
        // and the change has to hold a window further out too, and be a change in the
        // first place that a list's own banding never manages: a run of dense little
        // bubbles against an airy stretch reads as a mild difference up close that fades
        // further out, while one material giving way to another is a stark change however
        // far out it's measured.
        let window = min(64, max(16, frame.height / 16))
        var found: [(row: Int, jump: Double)] = []
        var row = topBar + window
        while row < frame.height - bottomBar - window {
            let above = Self.mean(of: means, in: row - window..<row)
            let below = Self.mean(of: means, in: row..<row + window)
            let jump = abs(above - below)
            let furtherAbove = Self.mean(of: means, in: row - 2 * window..<row - window)
            let furtherBelow = Self.mean(of: means, in: row + window..<row + 2 * window)
            if jump >= 60, abs(furtherAbove - furtherBelow) >= 60 {
                found.append((row, jump))
            }
            row += max(2, window / 8)
        }
        // Each pane boundary shows as a cluster of rows past the threshold; the strongest
        // of a cluster is where the seam is put. A handful is plenty: a screen with more
        // panes than this isn't a layout anyone reads a chat in.
        var seams: [(row: Int, jump: Double)] = []
        for candidate in found {
            if let last = seams.last, candidate.row - last.row < window {
                if candidate.jump > last.jump { seams[seams.count - 1] = candidate }
            } else {
                seams.append(candidate)
            }
        }
        seams.sort { $0.jump > $1.jump }
        seams = Array(seams.prefix(6)).sorted { $0.row < $1.row }

        // Between the bars and the seams lie the parts of the screen that could be
        // scrolling. Too short a stretch can't hold a conversation, so it isn't offered.
        var edges = [topBar]
        edges.append(contentsOf: seams.map(\.row))
        edges.append(frame.height - bottomBar)
        var regions: [Region] = []
        for (top, bottom) in zip(edges, edges.dropFirst()) {
            if bottom - top >= max(90, frame.height / 6) {
                regions.append(Region(top: top, bottom: bottom))
            }
        }
        if regions.isEmpty {
            regions = [Region(top: topBar, bottom: frame.height - bottomBar)]
        }
        self.regions = regions
        self.topBarRows = topBar
        self.bottomBarRows = bottomBar
    }

    private static func mean(of values: [Double], in rows: Range<Int>) -> Double {
        let rows = rows.clamped(to: values.indices)
        guard !rows.isEmpty else { return 0 }
        var sum = 0.0
        for row in rows { sum += values[row] }
        return sum / Double(rows.count)
    }
}
