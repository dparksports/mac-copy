import CoreGraphics
import Foundation
import Testing

@testable import StitchKit

/// What one frame says about where a screen's scrolling part probably is: bars at its
/// edges left out, panes split at their seams. Motion proves it; these are the guesses.
@Suite struct ScreenLayoutTests {
    /// A frame of one flat strip, one textured middle running right up to it, one flat strip.
    private func striped(width: Int = 240, height: Int = 520) -> ScreenFrame {
        ScreenFrame.rendering(width: width, height: height) { context in
            let w = CGFloat(width), h = CGFloat(height)
            context.translateBy(x: 0, y: h)
            context.scaleBy(x: 1, y: -1)
            context.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.12, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: w, height: 40))
            context.setFillColor(CGColor(srgbRed: 0.9, green: 0.9, blue: 0.86, alpha: 1))
            context.fill(CGRect(x: 0, y: 40, width: w, height: h - 80))
            // Texture right up against both strips, so the flat walk stops at the strips
            // and not at a margin of plain fill.
            for band in 0..<22 {
                let y = 44 + CGFloat(band * 20)
                context.setFillColor(CGColor(srgbRed: 0.25, green: 0.26, blue: 0.3, alpha: 1))
                context.fill(CGRect(x: 16 + CGFloat((band * 37) % 80), y: y, width: CGFloat(40 + (band * 29) % 90), height: 5))
            }
            context.setFillColor(CGColor(srgbRed: 0.25, green: 0.26, blue: 0.3, alpha: 1))
            context.fill(CGRect(x: 24, y: 471, width: 100, height: 5))
            context.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.12, alpha: 1))
            context.fill(CGRect(x: 0, y: h - 40, width: w, height: 40))
        }
    }

    @Test func barsAtTheEdgesAreLeftOutOfEveryGuess() {
        let layout = ScreenLayout(frame: striped())

        // The strips themselves and the few flat rows up against them: anything edge-run
        // and flat is a bar, which is what a navigation strip is.
        #expect(layout.topBarRows == 44)
        #expect(layout.bottomBarRows == 44)
        // One textured middle, no material change inside it: one stretch to try.
        #expect(layout.regions == [ScreenLayout.Region(top: 44, bottom: 476)])
    }

    @Test func panesAreSplitAtTheirSeam() {
        // A dark pane above a light one, textured both, edge to edge: no bars to strip,
        // one boundary to find.
        let frame = ScreenFrame.rendering(width: 240, height: 520) { context in
            context.translateBy(x: 0, y: 520)
            context.scaleBy(x: 1, y: -1)
            for (top, bottom, light) in [(0, 260, false), (260, 520, true)] {
                let base = light ? 0.9 : 0.25
                context.setFillColor(CGColor(srgbRed: base, green: base, blue: base * 0.94, alpha: 1))
                context.fill(CGRect(x: 0, y: CGFloat(top), width: 240, height: CGFloat(bottom - top)))
                // Texture clear to the pane's own edges, so no flat run at the screen's
                // edge reads as a bar.
                let shade = light ? 0.15 : 0.75
                for band in 0..<12 {
                    let topEdge = top + 2 + band * 22
                    guard topEdge + 5 <= bottom - 2 else { continue }
                    context.setFillColor(CGColor(srgbRed: shade, green: shade, blue: shade, alpha: 1))
                    context.fill(CGRect(x: 12 + CGFloat((band * 53) % 90), y: CGFloat(topEdge), width: CGFloat(50 + (band * 37) % 80), height: 5))
                }
                context.setFillColor(CGColor(srgbRed: shade, green: shade, blue: shade, alpha: 1))
                context.fill(CGRect(x: 12, y: CGFloat(bottom - 7), width: 60, height: 5))
            }
        }

        let layout = ScreenLayout(frame: frame)

        #expect(layout.topBarRows == 0 && layout.bottomBarRows == 0)
        #expect(layout.regions.count == 2)
        let seam = layout.regions[0].bottom
        #expect(layout.regions[1].top == seam)
        #expect((244...276).contains(seam), "the seam landed at \(seam), not at 260")
        #expect(layout.regions[0].top == 0 && layout.regions[1].bottom == 520)
    }

    @Test func aPlainChatIsOneStretchUnderItsTitle() {
        // The ordinary case: a full-screen chat, its title dark above a light list that
        // runs to the bottom of the screen. The title is textured, so no bar is stripped;
        // its boundary is the one seam — the list's own bubbles, dense runs against airy
        // ones, band without ever becoming one.
        let layout = ScreenLayout(frame: SimulatedConversation(bubbles: 60).frame())

        #expect(layout.topBarRows == 0)
        #expect(layout.regions.count == 1)
        #expect((56...88).contains(layout.regions[0].top), "the list was guessed to start at \(layout.regions[0].top), not at 72")
        #expect(layout.regions[0].bottom == 502, "the list was guessed to end at \(layout.regions[0].bottom)")
    }
}
