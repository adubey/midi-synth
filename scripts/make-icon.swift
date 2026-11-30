// Draws the app icon (drum pads over piano keys) and writes Support/AppIcon.icns.
// Usage: swift scripts/make-icon.swift   (run from the project root)
import AppKit

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// Draws the icon on a 1024-point canvas.
func drawIcon() {
    // Tile
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowOffset = NSSize(width: 0, height: -14)
    shadow.shadowBlurRadius = 28
    shadow.shadowColor = color(0x000000, 0.4)
    shadow.set()
    color(0x1B1C4B).setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [color(0x3A3F9E), color(0x15153A)])!.draw(in: tile, angle: -90)

    // Drum pads: 4 x 2, lit in warm-to-cool colours
    let padColors: [[UInt32]] = [
        [0x2EE6A6, 0x35C8F5, 0x6C8CFF, 0xB07CFF],
        [0xFF5C8A, 0xFF8A4C, 0xFFC247, 0xB8E04A],
    ]
    let padSize: CGFloat = 140, gap: CGFloat = 24, left: CGFloat = 196
    for row in 0..<2 {
        for col in 0..<4 {
            let rect = NSRect(x: left + CGFloat(col) * (padSize + gap),
                              y: 520 + CGFloat(1 - row) * (padSize + gap), width: padSize, height: padSize)
            let path = NSBezierPath(roundedRect: rect, xRadius: 26, yRadius: 26)
            let base = padColors[row][col]
            NSGradient(colors: [color(base), color(base, 0.72)])!.draw(in: path, angle: -90)
            color(0xFFFFFF, 0.28).setStroke()
            path.lineWidth = 3
            path.stroke()
        }
    }

    // Piano keys
    let keysLeft: CGFloat = 196, keysWidth: CGFloat = 632, keysBottom: CGFloat = 176, keysHeight: CGFloat = 300
    let whiteWidth = keysWidth / 7
    for i in 0..<7 {
        let rect = NSRect(x: keysLeft + CGFloat(i) * whiteWidth + 3, y: keysBottom, width: whiteWidth - 6, height: keysHeight)
        let key = NSBezierPath()
        key.appendRoundedRect(rect, xRadius: 14, yRadius: 14)
        NSGradient(colors: [color(0xFFFFFF), color(0xD9DCF2)])!.draw(in: key, angle: -90)
    }
    for i in [1, 2, 4, 5, 6] {
        let rect = NSRect(x: keysLeft + CGFloat(i) * whiteWidth - 30, y: keysBottom + 110, width: 60, height: 190)
        let key = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        NSGradient(colors: [color(0x2A2A45), color(0x0B0B18)])!.draw(in: key, angle: -90)
    }
}

func png(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let scale = NSAffineTransform()
    scale.scale(by: CGFloat(pixels) / 1024)
    scale.concat()
    drawIcon()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let iconset = fm.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? fm.removeItem(at: iconset)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try png(pixels: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try png(pixels: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try png(pixels: 1024).write(to: URL(fileURLWithPath: "Support/AppIcon-preview.png"))

let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", "Support/AppIcon.icns"]
try task.run()
task.waitUntilExit()
print(task.terminationStatus == 0 ? "Wrote Support/AppIcon.icns" : "iconutil failed")
