// Draws MacCopy's app icon and packs it as an .icns.
//
// On Apple's macOS icon grid — an 824×824 rounded square centred on a 1024 canvas — a phone and
// a laptop carry the same warm picture, mid-copy, with two bold arrows between them on an
// azure-to-indigo gradient. Devices and arrows are gradient-filled with soft drop shadows, so
// the picture keeps its depth down to the smallest size.
//
// Usage: swift Scripts/make-icon.swift [ICONSET-DIRECTORY]
//
// Writes the iconset's PNGs to the directory (default .build/AppIcon.iconset), then packs
// Resources/MacCopy.icns with iconutil. Passing a directory keeps the packing out, so a
// preview can be drawn without touching the repository.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// iconutil insists the folder be named *.iconset.
let iconsetDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".build/AppIcon.iconset"
let pack = CommandLine.arguments.count <= 1

let canvas: CGFloat = 1024
// Apple's macOS icon grid: the shape is 824×824, centred, with this corner radius.
let shape = CGRect(x: 100, y: 100, width: 824, height: 824)
let corner: CGFloat = 185

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}
func rgba(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat) -> CGColor {
    CGColor(red: red / 255, green: green / 255, blue: blue / 255, alpha: alpha)
}

func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func fill(_ ctx: CGContext, _ path: CGPath, _ color: CGColor) {
    ctx.setFillColor(color)
    ctx.addPath(path)
    ctx.fillPath()
}

func gradientFill(_ ctx: CGContext, _ path: CGPath, _ colors: [CGColor], _ start: CGPoint, _ end: CGPoint) {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    ctx.drawLinearGradient(gradient, start: start, end: end, options: [])
    ctx.restoreGState()
}

/// A gradient-filled shape that casts a soft shadow. Shadows don't follow clipped gradient
/// draws, so an opaque shape is filled first to carry the shadow and the gradient paints over it.
func shadowedGradient(_ ctx: CGContext, _ path: CGPath, _ colors: [CGColor], _ start: CGPoint, _ end: CGPoint, dy: CGFloat, blur: CGFloat, alpha: CGFloat) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: dy), blur: blur, color: rgba(4, 16, 52, alpha))
    fill(ctx, path, rgba(8, 14, 38, 1))
    ctx.restoreGState()
    gradientFill(ctx, path, colors, start, end)
}

/// A thin light edge, as if light catches the rim of the device.
func rim(_ ctx: CGContext, _ rect: CGRect, _ radius: CGFloat) {
    ctx.setLineWidth(3)
    ctx.setStrokeColor(color(0xFFFFFF, 0.3))
    ctx.addPath(rounded(rect, radius))
    ctx.strokePath()
}

// The warm "photo" both screens show: the same picture, mid-copy.
func photoScreen(_ ctx: CGContext, _ rect: CGRect, _ radius: CGFloat) {
    gradientFill(ctx, rounded(rect, radius), [color(0xFFC24D), color(0xFF7E68), color(0xD24FB8)],
                 CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.minY))
    // A small soft sun, upper-centre, and a horizon band: reads as a picture, not a swatch.
    fill(ctx, CGPath(ellipseIn: CGRect(x: rect.midX - rect.width * 0.11, y: rect.maxY - rect.height * 0.44, width: rect.width * 0.22, height: rect.width * 0.22), transform: nil), color(0xFFFFFF, 0.45))
    gradientFill(ctx, rounded(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height * 0.34), 0), [color(0x7A2B86, 0), color(0x46145C, 0.55)],
                 CGPoint(x: rect.midX, y: rect.maxY - rect.height * 0.5), CGPoint(x: rect.midX, y: rect.minY))
}

/// One arrow: a chunky rounded shaft plus a triangular head, both centred on `y`.
func arrow(_ ctx: CGContext, shaft: CGRect, headTip: CGFloat, headBase: CGFloat, y: CGFloat, headHalf: CGFloat, colors: [CGColor]) {
    shadowedGradient(ctx, rounded(shaft, shaft.height / 2), colors,
                     CGPoint(x: shaft.midX, y: shaft.maxY), CGPoint(x: shaft.midX, y: shaft.minY), dy: -8, blur: 14, alpha: 0.3)
    let head = CGMutablePath()
    head.move(to: CGPoint(x: headBase, y: y - headHalf))
    head.addLine(to: CGPoint(x: headTip, y: y))
    head.addLine(to: CGPoint(x: headBase, y: y + headHalf))
    head.closeSubpath()
    shadowedGradient(ctx, head, colors, CGPoint(x: (headBase + headTip) / 2, y: y - headHalf), CGPoint(x: (headBase + headTip) / 2, y: y + headHalf), dy: -8, blur: 14, alpha: 0.3)
}

func draw(in ctx: CGContext) {
    // The rounded square: diagonal azure-to-indigo.
    gradientFill(ctx, rounded(shape, corner),
                 [color(0x7FB7FF), color(0x2E6FE0), color(0x0A3AA6)],
                 CGPoint(x: shape.minX, y: shape.maxY), CGPoint(x: shape.maxX, y: shape.minY))

    // A glow behind the devices, and a gentle darkening toward the bottom.
    ctx.saveGState()
    ctx.addPath(rounded(shape, corner)); ctx.clip()
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let glow = CGGradient(colorsSpace: space, colors: [color(0xBFDCFF, 0.4), color(0xBFDCFF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 470, y: 620), startRadius: 0, endCenter: CGPoint(x: 470, y: 620), endRadius: 430, options: [])
    let dim = CGGradient(colorsSpace: space, colors: [rgba(6, 20, 64, 0), rgba(6, 20, 64, 0.25)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(dim, start: CGPoint(x: 512, y: 520), end: CGPoint(x: 512, y: shape.minY), options: [])
    ctx.restoreGState()

    // The phone, left: charcoal body with a light rim and a photo screen.
    shadowedGradient(ctx, rounded(CGRect(x: 182, y: 296, width: 172, height: 448), 40),
                     [color(0x4A5060), color(0x1A1D26)],
                     CGPoint(x: 268, y: 744), CGPoint(x: 268, y: 296), dy: -26, blur: 46, alpha: 0.4)
    rim(ctx, CGRect(x: 183.5, y: 297.5, width: 169, height: 445), 39)
    photoScreen(ctx, CGRect(x: 200, y: 316, width: 136, height: 380), 26)
    fill(ctx, rounded(CGRect(x: 234, y: 300, width: 68, height: 9), 4.5), color(0xFFFFFF, 0.85))

    // The laptop, right: lid with photo screen, deck below.
    shadowedGradient(ctx, rounded(CGRect(x: 470, y: 330, width: 366, height: 296), 26),
                     [color(0x4A5060), color(0x1A1D26)],
                     CGPoint(x: 653, y: 626), CGPoint(x: 653, y: 330), dy: -26, blur: 46, alpha: 0.4)
    rim(ctx, CGRect(x: 471.5, y: 331.5, width: 363, height: 293), 25)
    photoScreen(ctx, CGRect(x: 492, y: 350, width: 322, height: 242), 14)
    shadowedGradient(ctx, rounded(CGRect(x: 440, y: 296, width: 426, height: 40), 18),
                     [color(0x565C6E), color(0x2A2E3A)],
                     CGPoint(x: 653, y: 336), CGPoint(x: 653, y: 296), dy: -16, blur: 30, alpha: 0.35)
    fill(ctx, rounded(CGRect(x: 588, y: 318, width: 130, height: 9), 4.5), color(0xFFFFFF, 0.25))

    // Two bold, mirrored arrows in the gap, light from above; tips just reach the devices.
    let arrowColors = [color(0xFFFFFF), color(0xB9D9FF)]
    arrow(ctx, shaft: CGRect(x: 366, y: 540, width: 76, height: 40), headTip: 476, headBase: 436, y: 560, headHalf: 32, colors: arrowColors)
    arrow(ctx, shaft: CGRect(x: 380, y: 446, width: 76, height: 40), headTip: 346, headBase: 386, y: 466, headHalf: 32, colors: arrowColors)
}

func render(size: Int, name: String) {
    let context = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.scaleBy(x: CGFloat(size) / canvas, y: CGFloat(size) / canvas)
    draw(in: context)
    let image = context.makeImage()!
    let url = URL(fileURLWithPath: iconsetDir).appendingPathComponent(name)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
}

try? FileManager.default.createDirectory(atPath: iconsetDir, withIntermediateDirectories: true)
let sizes: [(size: Int, name: String)] = [
    (16, "icon_16x16.png"), (32, "icon_16x16@2x.png"), (32, "icon_32x32.png"), (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"), (256, "icon_128x128@2x.png"), (256, "icon_256x256.png"), (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"), (1024, "icon_512x512@2x.png"),
]
for entry in sizes {
    render(size: entry.size, name: entry.name)
}
print("Wrote \(sizes.count) PNGs to \(iconsetDir)/")

if pack {
    try? FileManager.default.createDirectory(atPath: "Resources", withIntermediateDirectories: true)
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    task.arguments = ["-c", "icns", iconsetDir, "-o", "Resources/MacCopy.icns"]
    try task.run()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else {
        print("iconutil failed")
        exit(1)
    }
    print("Packed Resources/MacCopy.icns")
}
