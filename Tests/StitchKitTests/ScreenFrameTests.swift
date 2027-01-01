import Foundation
import Testing
@testable import StitchKit

/// Pixels and files, back and forth.
@Suite struct ScreenFrameTests {
    @Test func aFrameGoesToPNGAndBackUnchanged() throws {
        var pixels = [UInt8](repeating: 0, count: 60 * 40 * 4)
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            pixels[offset] = UInt8(offset % 251)
            pixels[offset + 1] = UInt8((offset / 7) % 253)
            pixels[offset + 2] = UInt8((offset / 13) % 249)
            pixels[offset + 3] = 255
        }
        let frame = ScreenFrame(width: 60, height: 40, pixels: pixels)
        let back = try ScreenFrame(png: frame.png())
        #expect(back == frame)
    }

    @Test func aBlankFrameIsOneThatIsAllBlack() {
        #expect(ScreenFrame(width: 4, height: 4, rgba: (0, 0, 0, 255)).isBlank)
        #expect(!ScreenFrame(width: 4, height: 4, rgba: (0, 0, 1, 255)).isBlank)
    }

    @Test func somethingThatIsntAPNGIsUndecodable() {
        #expect(throws: StitchError.undecodable("not a PNG")) {
            try ScreenFrame(png: Data("hello".utf8))
        }
    }
}
