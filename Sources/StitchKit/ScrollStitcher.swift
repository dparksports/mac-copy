import CoreGraphics
import Foundation

/// One finished image of a scrolling capture: the whole conversation, or one part of it.
public struct CapturedImage: Sendable, Equatable {
    public let png: Data
    public let width: Int
    public let height: Int

    public init(png: Data, width: Int, height: Int) {
        self.png = png
        self.width = width
        self.height = height
    }
}

/// Joins frames of a screen that scrolls toward older content into one tall image, by
/// matching each frame to the one before it.
///
/// No two swipes scroll by the same amount, so the content itself is the only ruler: each new
/// frame is placed where its rows agree with the last one placed. Everything fixed on the
/// screen (toolbars, the message box, a pinned date, a floating button) is found from what
/// changes between frames and left out, and each row of the picture is taken from a frame in
/// which it sat well inside the scrolling part of the screen.
///
/// Rows become final as the screen scrolls on, and long captures are cut into parts of at
/// most `maxPartHeight` rows, so memory stays at one part however long the conversation is.
public final class ScrollStitcher {
    public enum Reason: Sendable, Equatable {
        /// The screen moved further between the two frames than leaves anything to match.
        case tooFar
        /// Nothing gives a definite answer: a blank screen, or two places that fit equally well.
        case ambiguous
    }

    public enum Outcome: Sendable, Equatable {
        /// The first frame, which everything else is placed against.
        case placed
        /// Older content came into view: the screen scrolled by `pixels`.
        case advanced(pixels: Int)
        /// Newer content came back into view, as when the screen springs back from going past
        /// the top. Nothing is placed; the next frame is matched against this one.
        case backward(pixels: Int)
        /// The same content in the same place.
        case unchanged
        /// Not placed. The next frame is matched against the last one that was.
        case rejected(Reason)
    }

    public let width: Int
    public let height: Int
    public let maxPartHeight: Int

    private var first: ScreenFrame?
    /// The frame that shows the oldest content so far, and where its screen row 0 sits.
    private var oldest: ScreenFrame?
    private var oldestOrigin = 0
    /// The last frame that was matched, and where it sits.
    private var latest: (frame: ScreenFrame, origin: Int)?
    /// The frame the screen came to rest on, which is the last one once it has stopped moving,
    /// and where it sits. Nil from the moment the screen moves until `settle` or a frame like
    /// the one before it says it has stopped again.
    private var settled: (frame: ScreenFrame, origin: Int)?
    /// The last frame that was matched; the next one is matched against it.
    private var reference: Signature?
    /// Canvas row of screen row 0 in the reference frame. It counts down as older content
    /// comes into view, since older content sits higher in the picture, and back up when the
    /// screen springs back.
    private var referenceOrigin = 0
    public private(set) var bandTop: Int
    public private(set) var bandBottom: Int
    private var changeCount: [Int]
    private var movedPairs = 0
    private var blocks: [Int: Block] = [:]
    /// Canvas rows from here down won't be written again.
    private var finalLine = 0
    /// Finished parts, newest first, since that's the order they complete in.
    private var parts: [CapturedImage] = []
    /// Canvas row below which every part is finished; nil until the first part is.
    private var flushedTo: Int?

    /// Tallest image kept whole. Beyond this it's cut into parts, because some viewers give
    /// up on images past about this height.
    public static let viewerLimit = 30_000

    public init(width: Int, height: Int, maxPartHeight: Int = ScrollStitcher.viewerLimit) {
        precondition(width > 0 && height > 0 && maxPartHeight > 0)
        self.width = width
        self.height = height
        self.maxPartHeight = maxPartHeight
        // Until the frames have shown which rows scroll, a sensible guess: below a status bar
        // and title, above a message box.
        bandTop = height / 10
        bandBottom = height * 9 / 10
        changeCount = [Int](repeating: 0, count: height)
    }

    /// Canvas row of screen row 0 in the frame that shows the oldest content so far.
    public private(set) var origin = 0

    /// Where the screen is showing now, on the same scale as `origin`: it goes down as older
    /// content comes into view and comes back up when the screen springs back.
    public var position: Int { referenceOrigin }

    /// Rows of the picture so far, from the oldest content seen to the bottom.
    public var assembledHeight: Int { bandBottom - (origin + bandTop) }

    /// The same in screens.
    public var screens: Double { Double(assembledHeight) / Double(bandHeight) }

    /// The rows that come and go as the screen scrolls.
    public var bandHeight: Int { bandBottom - bandTop }

    /// The strip at the top of the scrolling part where apps pin things, such as a date that
    /// stays put under the title until the day before pushes it away.
    public var topMargin: Int { max(24, bandHeight / 12) }

    /// The strip at the bottom where floating buttons sit.
    public var bottomMargin: Int { max(48, bandHeight / 8) }

    /// How far the screen may move between two frames without losing the thread.
    public var longestSafeStep: Int { bandHeight - topMargin - bottomMargin }

    /// How far the screen may spring back before rows already settled would be at stake.
    private var springbackAllowance: Int { max(64, longestSafeStep / 2) }

    // MARK: Adding frames

    public func add(_ frame: ScreenFrame) -> Outcome {
        precondition(frame.width == width && frame.height == height, "the screen changed size")
        let signature = Signature(frame)
        guard let previous = reference else {
            first = frame
            oldest = frame
            oldestOrigin = 0
            reference = signature
            referenceOrigin = 0
            origin = 0
            // Its scrolling part, with the newest rows below it. The strip at its top is left
            // for whatever frame shows those rows lower down, or for `finish`.
            write(frame, screenRows: (bandTop + topMargin)..<bandBottom, atOrigin: 0)
            finalLine = finalLine(forOrigin: 0)
            return .placed
        }
        switch match(previous, signature) {
        case .failure(let reason):
            return .rejected(reason)
        case .success(let pixels):
            settled = nil
            if pixels < 0 {
                // Further back than rows already settled allow: rather than place anything
                // over them, stop following until the screen is where it was.
                guard referenceOrigin - oldestOrigin - pixels <= springbackAllowance else { return .rejected(.tooFar) }
                referenceOrigin -= pixels
                reference = signature
                latest = (frame: frame, origin: referenceOrigin)
                return .backward(pixels: -pixels)
            }
            referenceOrigin -= pixels
            reference = signature
            latest = (frame: frame, origin: referenceOrigin)
            if pixels == 0 {
                // Coming to rest after moving. The frame goes in again, over whatever a frame on
                // the way showed stretched or blurred, and marks where the screen came to rest.
                write(frame, screenRows: (bandTop + topMargin)..<(bandBottom - bottomMargin), atOrigin: referenceOrigin)
                settled = latest
                return .unchanged
            }
            noteChanges(previous, signature)
            write(frame, screenRows: (bandTop + topMargin)..<(bandBottom - bottomMargin), atOrigin: referenceOrigin)
            if referenceOrigin < oldestOrigin {
                oldest = frame
                oldestOrigin = referenceOrigin
                origin = referenceOrigin
            }
            finalLine = finalLine(forOrigin: referenceOrigin)
            flushParts()
            return .advanced(pixels: pixels)
        }
    }

    /// Says the screen is at rest on the last frame matched, as a capture that has swiped
    /// twice without moving anything knows, where the frames alone may not have shown it: a
    /// clock ticking or a cursor blinking keeps any two from being alike.
    public func settle() {
        settled = latest
    }

    /// A guess from the first frame at where the scrolling part sits, adopted until the
    /// frames themselves have shown which rows really scroll — which they do with the first
    /// pair that matches, and keep doing from there. It narrows the search, so a pane that
    /// shares the screen with the scrolling part doesn't out-weigh it row for row; it never
    /// overrides what the frames go on to say.
    public func adopt(_ band: Range<Int>) {
        let top = max(0, min(height - 64, band.lowerBound))
        let bottom = max(top + 64, min(height, band.upperBound))
        bandTop = top
        bandBottom = bottom
    }

    /// The picture, oldest part first. The strips at the very top and bottom that no frame
    /// had well in view are filled from the frames that show them at all.
    public func finish() -> [CapturedImage] {
        guard let oldest, let first else { return [] }
        // The strip at the top of the scrolling part is taken from the frame the screen came
        // to rest on: it shows those rows as they are, where a frame from a drag may have
        // shown them stretched. When the screen went past the start and sprang back, it came
        // to rest below the oldest frame, and this strip bridges the two. When a capture
        // ends with the screen at rest on the oldest frame it has — a reading pause
        // mid-list, a capture stopped by the person — this strip is the one part of that
        // frame placement never wrote, and without it the picture begins a strip too low.
        if let settled {
            write(settled.frame, screenRows: bandTop..<(bandTop + topMargin), atOrigin: settled.origin)
        }
        write(oldest, screenRows: bandTop..<bandBottom, atOrigin: oldestOrigin, onlyMissing: true)
        write(first, screenRows: bandTop..<bandBottom, atOrigin: 0, onlyMissing: true)
        let top = (settled?.origin ?? origin) + bandTop
        let bottom = flushedTo ?? bandBottom
        var remaining: [CapturedImage] = []
        var start = top
        while start < bottom {
            let end = min(bottom, start + maxPartHeight)
            remaining.append(render(rows: start..<end))
            start = end
        }
        parts.reverse()
        let everything = remaining + parts
        blocks.removeAll()
        parts.removeAll()
        return everything
    }

    /// The rows still being worked on, scaled to fit within `maxHeight` rows, for showing
    /// while the picture grows. Finished parts aren't in it: they've been let go of.
    public func preview(maxHeight: Int) -> CGImage? {
        guard oldest != nil else { return nil }
        let top = (settled?.origin ?? origin) + bandTop
        let rows = bandBottom - top
        guard rows > 0, maxHeight > 0 else { return nil }
        let scale = min(Double(maxHeight) / Double(rows), 1)
        let previewWidth = max(1, Int((Double(width) * scale).rounded()))
        let previewHeight = max(1, Int((Double(rows) * scale).rounded()))
        var pixels = [UInt8](repeating: 0xFF, count: previewWidth * previewHeight * ScreenFrame.bytesPerPixel)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress, width: previewWidth, height: previewHeight, bitsPerComponent: 8,
                bytesPerRow: previewWidth * ScreenFrame.bytesPerPixel, space: Self.colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            for (index, block) in blocks {
                // CoreGraphics counts rows from the bottom up.
                let blockTop = index * Self.rowsPerBlock
                let rect = CGRect(
                    x: 0, y: Double(bandBottom - blockTop - Self.rowsPerBlock) * scale,
                    width: Double(width) * scale, height: Double(Self.rowsPerBlock) * scale
                )
                block.pixels.withUnsafeBytes { blockRaw in
                    guard let base = blockRaw.baseAddress,
                          let provider = CGDataProvider(dataInfo: nil, data: base, size: blockRaw.count, releaseData: { _, _, _ in }),
                          let image = CGImage(
                            width: width, height: Self.rowsPerBlock, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                            space: Self.colorSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
                          ) else { return }
                    context.draw(image, in: rect)
                }
            }
            return true
        }
        guard drawn else { return nil }
        return ScreenFrame(width: previewWidth, height: previewHeight, pixels: pixels).cgImage()
    }

    // MARK: Matching

    private enum Match {
        case success(Int)
        case failure(Reason)
    }

    /// How far the screen scrolled from `a` to `b`: positive when older content came into
    /// view, negative when it went back the other way. Only rows well inside the scrolling
    /// part of both frames are compared, so none of the things apps keep still can weigh on
    /// the answer.
    private func match(_ a: Signature, _ b: Signature) -> Match {
        let limit = longestSafeStep - Self.minimumOverlap
        guard limit >= 0 else { return .failure(.tooFar) }
        // Coarse: every eighth row, blurred, for every eighth offset either way. An offset where
        // only a few faint rows line up says nothing, so it's left out of what follows.
        var coarse: [(offset: Int, value: Double, weight: Double)] = []
        for offset in stride(from: -limit, through: limit, by: 8) {
            let (sum, weight) = score(a, b, offset: offset, rowStep: 8, blurred: true)
            guard weight > 0 else { continue }
            coarse.append((offset, sum / weight, weight))
        }
        let evidence = (coarse.map(\.weight).max() ?? 0) / 4
        let scored: [(offset: Int, value: Double)] = coarse.filter { $0.weight >= evidence }.map { ($0.offset, $0.value) }
        // Blurred or not, the coarse look can't always tell a few pixels off from a wrong
        // answer, so the best few places, each well apart from the others, are all looked at
        // closer before one is chosen.
        var candidates: [(offset: Int, value: Double)] = []
        for entry in scored.sorted(by: { $0.value < $1.value }) {
            if candidates.allSatisfy({ abs(entry.offset - $0.offset) > 16 }) {
                candidates.append(entry)
            }
            if candidates.count == 4 { break }
        }
        guard !scored.isEmpty, !candidates.isEmpty else { return .failure(.ambiguous) }
        // Closer in, on the sharp rows: every other row for every other offset around each
        // place, then every row for every offset around the best of those.
        var narrowed: [(offset: Int, value: Double)] = []
        for candidate in candidates {
            narrowed.append(refine(a, b, from: candidate.offset, value: candidate.value, spread: 8, step: 2, rowStep: 2, limit: limit))
        }
        guard let nearest = narrowed.min(by: { $0.value < $1.value }) else { return .failure(.ambiguous) }
        let close = nearest.value + Self.closeEnough
        var refined: [(offset: Int, value: Double)] = []
        for entry in narrowed where entry.value <= close {
            refined.append(refine(a, b, from: entry.offset, value: entry.value, spread: 2, step: 1, rowStep: 1, limit: limit))
        }
        guard let winner = refined.min(by: { $0.value < $1.value }) else { return .failure(.ambiguous) }
        // Rows that agree are the same pixels, so a good match is very good. Anything poorer
        // means the content went by; a close second place means two answers would do.
        guard winner.value <= Self.plausibleMatch else { return .failure(.tooFar) }
        var runnerUp = Double.infinity
        for entry in scored + refined where abs(entry.offset - winner.offset) > 16 {
            runnerUp = min(runnerUp, entry.value)
        }
        guard runnerUp >= winner.value + 1.5, runnerUp >= winner.value * 1.5 else { return .failure(.ambiguous) }
        return .success(winner.offset)
    }

    /// The best of the offsets within `spread` of `offset`, every `step` ones, comparing every
    /// `rowStep` row. Where nothing has any weight the place stays where it was.
    private func refine(
        _ a: Signature, _ b: Signature, from offset: Int, value: Double, spread: Int, step: Int, rowStep: Int, limit: Int
    ) -> (offset: Int, value: Double) {
        var best = (offset: offset, value: value)
        for candidate in stride(from: max(-limit, offset - spread), through: min(limit, offset + spread), by: step) {
            let (sum, weight) = score(a, b, offset: candidate, rowStep: rowStep)
            guard weight > 0, sum / weight < best.value else { continue }
            best = (candidate, sum / weight)
        }
        return best
    }

    private static let minimumOverlap = 48
    /// Weighted mean difference, in brightness steps, that a pair of rows must agree within to
    /// be the same content.
    private static let plausibleMatch = 20.0
    /// How much poorer than the best a place can be after the first closer look and still be
    /// looked at closer still.
    private static let closeEnough = 10.0

    /// Weighted mean difference, in brightness steps, between the rows of `b` and the rows of
    /// `a` they came from when the screen scrolled by `offset`. Blank rows weigh nothing; rows
    /// with something in them, in either frame, weigh more.
    private func score(_ a: Signature, _ b: Signature, offset: Int, rowStep: Int, blurred: Bool = false) -> (sum: Double, weight: Double) {
        var sum = 0.0
        var weight = 0.0
        guard offset <= longestSafeStep - Self.minimumOverlap, offset >= Self.minimumOverlap - longestSafeStep else { return (0, 0) }
        let firstRow = bandTop + topMargin + max(0, offset)
        let lastRow = bandBottom - bottomMargin + min(0, offset)
        guard firstRow < lastRow else { return (0, 0) }
        let columns = a.columns
        let aRows = blurred ? a.blurred : a.values
        let bRows = blurred ? b.blurred : b.values
        aRows.withUnsafeBufferPointer { aValues in
            bRows.withUnsafeBufferPointer { bValues in
                var row = firstRow + (rowStep - firstRow % rowStep) % rowStep
                while row < lastRow {
                    let inA = (row - offset) * columns
                    let inB = row * columns
                    var difference = 0
                    var low = 255
                    var high = 0
                    var otherLow = 255
                    var otherHigh = 0
                    for column in 0..<columns {
                        let pa = Int(aValues[inA + column])
                        let pb = Int(bValues[inB + column])
                        difference += pa > pb ? pa - pb : pb - pa
                        if pa < low { low = pa }
                        if pa > high { high = pa }
                        if pb < otherLow { otherLow = pb }
                        if pb > otherHigh { otherHigh = pb }
                    }
                    let ink = max(min(high - low, 64), min(otherHigh - otherLow, 64))
                    sum += Double(ink * difference) / Double(columns)
                    weight += Double(ink)
                    row += rowStep
                }
            }
        }
        return (sum, weight)
    }

    /// Learns which rows scroll from a pair of frames that did, and narrows the band to them.
    /// A row counts if it changed in at least half of the pairs seen, so a clock that ticks
    /// once doesn't. A few rows at either edge are trimmed, where one change in two is a
    /// coincidence of what was passing.
    private func noteChanges(_ a: Signature, _ b: Signature) {
        let columns = a.columns
        a.values.withUnsafeBufferPointer { aValues in
            b.values.withUnsafeBufferPointer { bValues in
                for row in 0..<height {
                    let start = row * columns
                    for column in 0..<columns {
                        let pa = Int(aValues[start + column])
                        let pb = Int(bValues[start + column])
                        if pa - pb > 12 || pb - pa > 12 {
                            changeCount[row] += 1
                            break
                        }
                    }
                }
            }
        }
        movedPairs += 1
        let scrolling = changeCount.indices.filter { changeCount[$0] * 2 >= movedPairs }
        guard scrolling.count >= 16 else { return }
        let trim = min(scrolling.count / 50, 4)
        let top = scrolling[trim]
        let bottom = scrolling[scrolling.count - 1 - trim] + 1
        guard bottom - top >= 64 else { return }
        bandTop = top
        bandBottom = bottom
    }

    // MARK: Writing

    private static let rowsPerBlock = 64
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    private final class Block {
        var pixels: [UInt8]
        /// One bit a row, set once the row has something in it.
        var written: UInt64 = 0

        init(rowBytes: Int) {
            pixels = [UInt8](repeating: 0, count: rowBytes * ScrollStitcher.rowsPerBlock)
        }
    }

    private var rowBytes: Int { width * ScreenFrame.bytesPerPixel }

    /// Where the final line falls for a frame placed at `origin`. Rows below the strip where
    /// floating buttons sit can't be written over by a later frame that scrolls on, only by
    /// one that springs back, so they're held for as far as a spring-back can reach.
    private func finalLine(forOrigin origin: Int) -> Int {
        origin + bandBottom - bottomMargin + springbackAllowance
    }

    /// Puts the frame's rows in `screenRows` into the picture, in place.
    private func write(_ frame: ScreenFrame, screenRows: Range<Int>, atOrigin origin: Int, onlyMissing: Bool = false) {
        let bytes = rowBytes
        frame.pixels.withUnsafeBufferPointer { source in
            for screenRow in screenRows {
                let canvasRow = origin + screenRow
                let (block, index) = block(for: canvasRow)
                let rowInBlock = canvasRow - index * Self.rowsPerBlock
                if onlyMissing, block.written >> rowInBlock & 1 == 1 { continue }
                let start = source.baseAddress! + screenRow * bytes
                block.pixels.withUnsafeMutableBufferPointer { destination in
                    (destination.baseAddress! + rowInBlock * bytes).update(from: start, count: bytes)
                }
                block.written |= 1 << UInt64(rowInBlock)
            }
        }
    }

    /// The block holding a canvas row, and the block's index. Rows are negative up top and `/`
    /// rounds toward zero, so the division is floored by hand.
    private func block(for canvasRow: Int) -> (Block, Int) {
        let index = canvasRow >= 0 ? canvasRow / Self.rowsPerBlock : (canvasRow - Self.rowsPerBlock + 1) / Self.rowsPerBlock
        if let block = blocks[index] { return (block, index) }
        let block = Block(rowBytes: rowBytes)
        blocks[index] = block
        return (block, index)
    }

    /// Encodes the parts that have become whole, from the bottom up, and lets go of their rows.
    private func flushParts() {
        while finalLine <= (flushedTo ?? bandBottom) - maxPartHeight {
            let bottom = flushedTo ?? bandBottom
            parts.append(render(rows: (bottom - maxPartHeight)..<bottom))
            flushedTo = bottom - maxPartHeight
        }
    }

    /// One part of the picture between two canvas rows, top row first.
    private func render(rows: Range<Int>) -> CapturedImage {
        let height = rows.count
        precondition(height > 0)
        var pixels = [UInt8](repeating: 0, count: height * rowBytes)
        pixels.withUnsafeMutableBufferPointer { out in
            for (index, canvasRow) in rows.enumerated() {
                let blockIndex = canvasRow >= 0 ? canvasRow / Self.rowsPerBlock : (canvasRow - Self.rowsPerBlock + 1) / Self.rowsPerBlock
                guard let block = blocks[blockIndex] else { continue }
                let rowInBlock = canvasRow - blockIndex * Self.rowsPerBlock
                let start = rowInBlock * rowBytes
                let destination = out.baseAddress! + index * rowBytes
                block.pixels.withUnsafeBufferPointer { source in
                    destination.update(from: source.baseAddress! + start, count: rowBytes)
                }
            }
        }
        // Blocks wholly inside the part go; one straddling its top edge still has rows above.
        blocks = blocks.filter { index, _ in
            let blockTop = index * Self.rowsPerBlock
            let blockBottom = blockTop + Self.rowsPerBlock
            return !(blockTop >= rows.lowerBound && blockBottom <= rows.upperBound)
        }
        return CapturedImage(png: ScreenFrame(width: width, height: height, pixels: pixels).png(), width: width, height: height)
    }
}

/// A frame reduced to what matching needs: the brightness of every fourth pixel or so, and the
/// same rows each averaged with the four rows above and the four below, so that a few pixels
/// off makes little difference where a first, coarse look only needs to find the place.
struct Signature {
    let columns: Int
    let values: [UInt8]
    let blurred: [UInt8]

    init(_ frame: ScreenFrame) {
        let step = max(1, frame.width / 270)
        let columns = (frame.width + step - 1) / step
        let rows = frame.height
        var values = [UInt8](repeating: 0, count: columns * rows)
        frame.pixels.withUnsafeBufferPointer { pixels in
            for row in 0..<rows {
                for column in 0..<columns {
                    let x = min(column * step, frame.width - 1)
                    let at = (row * frame.width + x) * ScreenFrame.bytesPerPixel
                    let red = Int(pixels[at])
                    let green = Int(pixels[at + 1])
                    let blue = Int(pixels[at + 2])
                    values[row * columns + column] = UInt8((red + green + blue) / 3)
                }
            }
        }
        var blurred = [UInt8](repeating: 0, count: columns * rows)
        values.withUnsafeBufferPointer { sharp in
            blurred.withUnsafeMutableBufferPointer { soft in
                for row in 0..<rows {
                    let top = max(0, row - 4)
                    let bottom = min(rows, row + 5)
                    for column in 0..<columns {
                        var sum = 0
                        for other in top..<bottom {
                            sum += Int(sharp[other * columns + column])
                        }
                        soft[row * columns + column] = UInt8(sum / (bottom - top))
                    }
                }
            }
        }
        self.columns = columns
        self.values = values
        self.blurred = blurred
    }
}
