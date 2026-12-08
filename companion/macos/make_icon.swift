// Draws the Ask AI icon: AppIcon.icns next to this file for the Mac app, and
// icon.tga in the addon folder for the in-game addon list.
// Run with:  swift make_icon.swift
import AppKit

func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// A four-point sparkle with curved-in sides.
func sparkle(center: CGPoint, radius: CGFloat, pinch: CGFloat = 0.16) -> NSBezierPath {
    let path = NSBezierPath()
    for i in 0..<4 {
        let angle = CGFloat(i) * .pi / 2 + .pi / 2
        let tip = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
        if i == 0 { path.move(to: tip) }
        let next = angle + .pi / 2
        let nextTip = CGPoint(x: center.x + cos(next) * radius, y: center.y + sin(next) * radius)
        let mid = angle + .pi / 4
        let control = CGPoint(x: center.x + cos(mid) * radius * pinch, y: center.y + sin(mid) * radius * pinch)
        path.curve(to: nextTip, controlPoint1: control, controlPoint2: control)
    }
    path.close()
    return path
}

/// Draws the icon on a 1024-point canvas.
func drawIcon() {
    // Rounded tile, sized like other macOS app icons.
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: tile, xRadius: 186, yRadius: 186)

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = 28
    shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.set()
    color(0x241452).setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGradient(colors: [color(0x1A1147), color(0x4B2BB8), color(0x3F7BEA)])!.draw(in: shape, angle: 60)

    // Soft highlight across the top.
    NSGraphicsContext.saveGraphicsState()
    shape.addClip()
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.18), NSColor.white.withAlphaComponent(0)])!
        .draw(in: NSRect(x: 100, y: 560, width: 824, height: 364), angle: -90)
    NSGraphicsContext.restoreGraphicsState()

    // Chat bubble with a tail.
    let bubble = NSBezierPath(roundedRect: NSRect(x: 236, y: 380, width: 552, height: 388), xRadius: 112, yRadius: 112)
    let tail = NSBezierPath()
    tail.move(to: CGPoint(x: 330, y: 420))
    tail.curve(to: CGPoint(x: 276, y: 262), controlPoint1: CGPoint(x: 336, y: 340), controlPoint2: CGPoint(x: 312, y: 292))
    tail.curve(to: CGPoint(x: 492, y: 388), controlPoint1: CGPoint(x: 372, y: 280), controlPoint2: CGPoint(x: 442, y: 322))
    tail.close()
    bubble.append(tail)

    NSGraphicsContext.saveGraphicsState()
    let bubbleShadow = NSShadow()
    bubbleShadow.shadowColor = color(0x0D0730, 0.45)
    bubbleShadow.shadowBlurRadius = 30
    bubbleShadow.shadowOffset = NSSize(width: 0, height: -14)
    bubbleShadow.set()
    color(0xFBFAFF).setFill()
    bubble.fill()
    NSGraphicsContext.restoreGraphicsState()

    // Sparkles: the "AI" in the bubble.
    NSGradient(colors: [color(0xF7A531), color(0xFFD45C)])!
        .draw(in: sparkle(center: CGPoint(x: 478, y: 566), radius: 150), angle: 90)
    color(0x6B43E0).setFill()
    sparkle(center: CGPoint(x: 664, y: 668), radius: 62).fill()
    color(0x3F7BEA).setFill()
    sparkle(center: CGPoint(x: 668, y: 474), radius: 40).fill()
}

/// `cropToTile` drops the margin and shadow so the tile fills the image (for the in-game icon).
func bitmap(pixels: Int, cropToTile: Bool = false) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let scale = NSAffineTransform()
    if cropToTile {
        scale.scale(by: CGFloat(pixels) / 824)
        scale.translateX(by: -100, yBy: -100)
    } else {
        scale.scale(by: CGFloat(pixels) / 1024)
    }
    scale.concat()
    drawIcon()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func render(pixels: Int) -> Data {
    bitmap(pixels: pixels).representation(using: .png, properties: [:])!
}

/// World of Warcraft reads TGA textures: 32-bit, uncompressed, power-of-two size.
func tga(pixels: Int) -> Data {
    let rep = bitmap(pixels: pixels, cropToTile: true)
    let source = rep.bitmapData!
    var out = Data([0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                    UInt8(pixels & 0xFF), UInt8(pixels >> 8), UInt8(pixels & 0xFF), UInt8(pixels >> 8), 32, 8])
    for row in (0..<pixels).reversed() {          // TGA rows run bottom to top
        for column in 0..<pixels {
            let p = source + row * rep.bytesPerRow + column * 4
            let alpha = Int(p[3])
            // The bitmap is premultiplied; TGA wants plain colour values.
            func plain(_ v: UInt8) -> UInt8 { alpha == 0 ? 0 : UInt8(min(255, Int(v) * 255 / alpha)) }
            out.append(contentsOf: [plain(p[2]), plain(p[1]), plain(p[0]), UInt8(alpha)])
        }
    }
    return out
}

let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let iconset = here.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    try render(pixels: points).write(to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    try render(pixels: points * 2).write(to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", here.appendingPathComponent("AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)

// In-game icon for the addon list, at the addon's top level.
try tga(pixels: 128).write(to: here.appendingPathComponent("../../icon.tga").standardizedFileURL)
print(iconutil.terminationStatus == 0 ? "Wrote AppIcon.icns" : "iconutil failed")
