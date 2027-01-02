import CoreGraphics
import Foundation
import ImageIO

/// Something that went wrong on the image side of a capture, phrased for the person at the Mac.
public enum StitchError: Error, LocalizedError, Sendable, Equatable {
    /// The PNG that came back couldn't be turned into pixels.
    case undecodable(String)
    /// The app on the phone doesn't allow screenshots: everything came back black.
    case blank

    public var errorDescription: String? {
        switch self {
        case .undecodable(let detail):
            return "A screen image couldn't be read. (\(detail))"
        case .blank:
            return "The app on the phone doesn't allow screenshots, so everything came back black."
        }
    }
}

/// One frame of the phone's screen as pixels rather than a file: 8-bit RGBA, four bytes a
/// pixel in the order red, green, blue, alpha, row after row from the top.
public struct ScreenFrame: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let pixels: [UInt8]

    public static let bytesPerPixel = 4

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(width > 0 && height > 0 && pixels.count == width * height * Self.bytesPerPixel)
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    /// A frame of one solid color.
    public init(width: Int, height: Int, rgba: (UInt8, UInt8, UInt8, UInt8)) {
        var pixels = [UInt8](repeating: 0, count: width * height * Self.bytesPerPixel)
        for offset in stride(from: 0, to: pixels.count, by: Self.bytesPerPixel) {
            pixels[offset] = rgba.0
            pixels[offset + 1] = rgba.1
            pixels[offset + 2] = rgba.2
            pixels[offset + 3] = rgba.3
        }
        self.init(width: width, height: height, pixels: pixels)
    }

    /// Decodes a PNG of the screen, such as `screencap` writes.
    public init(png: Data) throws {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw StitchError.undecodable("not a PNG")
        }
        self.init(image: image)
    }

    /// Draws `image` into pixels.
    public init(image: CGImage) {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * Self.bytesPerPixel)
        pixels.withUnsafeMutableBytes { raw in
            guard let context = Self.context(width: width, height: height, data: raw.baseAddress) else { return }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        self.init(width: width, height: height, pixels: pixels)
    }

    /// The frame as a CoreGraphics image.
    public func cgImage() -> CGImage? {
        let data = Data(pixels) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 8 * Self.bytesPerPixel,
            bytesPerRow: width * Self.bytesPerPixel,
            space: Self.colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    /// The frame as a PNG file.
    public func png() -> Data {
        let data = NSMutableData()
        guard let image = cgImage(),
              let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? (data as Data) : Data()
    }

    /// Whether every pixel is black, which is what an app that forbids screenshots produces.
    public var isBlank: Bool {
        for channel in stride(from: 0, to: pixels.count, by: Self.bytesPerPixel) {
            if pixels[channel] != 0 || pixels[channel + 1] != 0 || pixels[channel + 2] != 0 { return false }
        }
        return true
    }

    /// The pixel rows in `range`, as pixels for an image of the same width.
    public func rows(_ range: Range<Int>) -> [UInt8] {
        let start = range.lowerBound * width * Self.bytesPerPixel
        let end = range.upperBound * width * Self.bytesPerPixel
        return Array(pixels[start..<end])
    }

    /// The same picture, top-to-bottom.
    public func flipped() -> ScreenFrame {
        var turned = pixels
        let stride = width * Self.bytesPerPixel
        for y in 0..<height / 2 {
            let top = y * stride
            let bottom = (height - 1 - y) * stride
            for i in 0..<stride {
                turned.swapAt(top + i, bottom + i)
            }
        }
        return ScreenFrame(width: width, height: height, pixels: turned)
    }

    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    private static func context(width: Int, height: Int, data: UnsafeMutableRawPointer?) -> CGContext? {
        guard let data else { return nil }
        return CGContext(
            data: data,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * Self.bytesPerPixel,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    /// Pixels for an image of `width` and `height` drawn into a bitmap context.
    static func rendering(width: Int, height: Int, _ draw: (CGContext) -> Void) -> ScreenFrame {
        var pixels = [UInt8](repeating: 0, count: width * height * Self.bytesPerPixel)
        pixels.withUnsafeMutableBytes { raw in
            guard let context = context(width: width, height: height, data: raw.baseAddress) else { return }
            draw(context)
        }
        return ScreenFrame(width: width, height: height, pixels: pixels)
    }
}
