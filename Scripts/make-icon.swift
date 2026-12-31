// Draws MacCopy's app icon (Mint Helper) and packs it as an .icns.
//
// On Apple's macOS icon grid — an 824×824 rounded square centred on a 1024 canvas — a
// friendly cream-and-mint personal helper robot with twin coral-tipped antennae and happy
// curved LED eyes carries two stacked sunset photos on a teal-to-cobalt gradient.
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

func stroke(_ ctx: CGContext, _ path: CGPath, _ color: CGColor, width: CGFloat) {
    ctx.setStrokeColor(color)
    ctx.setLineWidth(width)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.addPath(path)
    ctx.strokePath()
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

/// A thin light edge, as if light catches the rim of the robot.
func rim(_ ctx: CGContext, _ rect: CGRect, _ radius: CGFloat, width: CGFloat = 4, alpha: CGFloat = 0.6) {
    ctx.setLineWidth(width)
    ctx.setStrokeColor(color(0xFFFFFF, alpha))
    ctx.addPath(rounded(rect, radius))
    ctx.strokePath()
}

func drawArc(_ ctx: CGContext, center: CGPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat, width: CGFloat, color: CGColor) {
    let path = CGMutablePath()
    path.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
    stroke(ctx, path, color, width: width)
}

/// A framed sunset photo card carried by the robot.
func drawPhotoCard(_ ctx: CGContext, rect: CGRect, radius: CGFloat, angle: CGFloat) {
    ctx.saveGState()
    let center = CGPoint(x: rect.midX, y: rect.midY)
    ctx.translateBy(x: center.x, y: center.y)
    ctx.rotate(by: angle)
    ctx.translateBy(x: -center.x, y: -center.y)

    let frame = rect.insetBy(dx: -12, dy: -12)
    shadowedGradient(ctx, rounded(frame, radius + 8), [color(0xFFFFFF), color(0xEEF4FF)],
                     CGPoint(x: frame.midX, y: frame.maxY), CGPoint(x: frame.midX, y: frame.minY),
                     dy: -12, blur: 24, alpha: 0.35)

    gradientFill(ctx, rounded(rect, radius),
                 [color(0xFFD25A), color(0xFF7B6B), color(0xC947B0)],
                 CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.minY))

    let sunSize = rect.width * 0.20
    fill(ctx, CGPath(ellipseIn: CGRect(x: rect.midX - sunSize / 2 + rect.width * 0.1, y: rect.maxY - rect.height * 0.44, width: sunSize, height: sunSize), transform: nil), color(0xFFF6D6, 0.75))

    let mtn = CGMutablePath()
    mtn.move(to: CGPoint(x: rect.minX, y: rect.minY))
    mtn.addLine(to: CGPoint(x: rect.minX + rect.width * 0.35, y: rect.minY + rect.height * 0.42))
    mtn.addLine(to: CGPoint(x: rect.minX + rect.width * 0.62, y: rect.minY + rect.height * 0.18))
    mtn.addLine(to: CGPoint(x: rect.minX + rect.width * 0.80, y: rect.minY + rect.height * 0.34))
    mtn.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
    mtn.closeSubpath()
    ctx.saveGState()
    ctx.addPath(rounded(rect, radius))
    ctx.clip()
    fill(ctx, mtn, color(0x46155E, 0.55))
    ctx.restoreGState()

    ctx.restoreGState()
}

func draw(in ctx: CGContext) {
    // The rounded square: diagonal mint-teal to deep-teal.
    gradientFill(ctx, rounded(shape, corner),
                 [color(0x6EE7D8), color(0x1FA8A0), color(0x0D5C6E)],
                 CGPoint(x: shape.minX, y: shape.maxY), CGPoint(x: shape.maxX, y: shape.minY))

    // A soft glow behind the robot, and a gentle darkening toward the bottom.
    ctx.saveGState()
    ctx.addPath(rounded(shape, corner)); ctx.clip()
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let glow = CGGradient(colorsSpace: space, colors: [color(0xD6FFF8, 0.45), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 630), startRadius: 0, endCenter: CGPoint(x: 512, y: 630), endRadius: 430, options: [])
    let dim = CGGradient(colorsSpace: space, colors: [rgba(6, 20, 64, 0), rgba(6, 20, 64, 0.25)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(dim, start: CGPoint(x: 512, y: 500), end: CGPoint(x: 512, y: shape.minY), options: [])
    ctx.restoreGState()

    // Twin coral-tipped antennae.
    for (x, rot) in [(414.0, 0.22), (610.0, -0.22)] {
        ctx.saveGState()
        ctx.translateBy(x: x, y: 744)
        ctx.rotate(by: rot)
        let stalk = rounded(CGRect(x: -11, y: 0, width: 22, height: 58), 11)
        shadowedGradient(ctx, stalk, [color(0xFFF6EA), color(0xD4CFC4)], CGPoint(x: 0, y: 58), CGPoint(x: 0, y: 0), dy: -6, blur: 12, alpha: 0.2)
        let tip = CGPath(ellipseIn: CGRect(x: -22, y: 42, width: 44, height: 44), transform: nil)
        shadowedGradient(ctx, tip, [color(0xFF9F7A), color(0xFF5F6D)], CGPoint(x: 0, y: 86), CGPoint(x: 0, y: 42), dy: -6, blur: 14, alpha: 0.3)
        ctx.restoreGState()
    }

    // Mint ear pods.
    for x in [238.0, 734.0] {
        let ear = rounded(CGRect(x: x, y: 486, width: 52, height: 122), 26)
        shadowedGradient(ctx, ear, [color(0x78F2DD), color(0x28B8A5)], CGPoint(x: x + 26, y: 608), CGPoint(x: x + 26, y: 486), dy: -10, blur: 18, alpha: 0.3)
    }

    // Chubby body.
    let body = rounded(CGRect(x: 334, y: 196, width: 356, height: 224), 112)
    shadowedGradient(ctx, body, [color(0xFFFDF8), color(0xDDD6C8)], CGPoint(x: 512, y: 420), CGPoint(x: 512, y: 196), dy: -20, blur: 36, alpha: 0.35)

    // Rounded cream head.
    let headRect = CGRect(x: 270, y: 386, width: 484, height: 368)
    shadowedGradient(ctx, rounded(headRect, 166), [color(0xFFFDF9), color(0xE4DDD0)], CGPoint(x: 512, y: 754), CGPoint(x: 512, y: 386), dy: -24, blur: 40, alpha: 0.38)
    rim(ctx, headRect.insetBy(dx: 2, dy: 2), 164)

    // Dark glass visor.
    let visorRect = CGRect(x: 320, y: 446, width: 384, height: 236)
    gradientFill(ctx, rounded(visorRect, 108), [color(0x273542), color(0x131D26)], CGPoint(x: 512, y: 682), CGPoint(x: 512, y: 446))

    // Happy curved LED eyes (^ ^), coral blush, and smile.
    drawArc(ctx, center: CGPoint(x: 426, y: 548), radius: 36, startAngle: 0.2, endAngle: .pi - 0.2, width: 16, color: color(0x7CFFE6))
    drawArc(ctx, center: CGPoint(x: 598, y: 548), radius: 36, startAngle: 0.2, endAngle: .pi - 0.2, width: 16, color: color(0x7CFFE6))
    fill(ctx, CGPath(ellipseIn: CGRect(x: 356, y: 498, width: 48, height: 26), transform: nil), color(0xFF8C82, 0.55))
    fill(ctx, CGPath(ellipseIn: CGRect(x: 620, y: 498, width: 48, height: 26), transform: nil), color(0xFF8C82, 0.55))
    drawArc(ctx, center: CGPoint(x: 512, y: 520), radius: 30, startAngle: .pi + 0.35, endAngle: -0.35, width: 13, color: color(0x7CFFE6))

    // Two stacked sunset photo cards carried in front.
    drawPhotoCard(ctx, rect: CGRect(x: 382, y: 206, width: 158, height: 126), radius: 16, angle: 0.12)
    drawPhotoCard(ctx, rect: CGRect(x: 484, y: 214, width: 158, height: 126), radius: 16, angle: -0.08)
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
