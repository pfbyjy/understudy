import AppKit

// Two pools of stage light meet at a single star.
func artwork() {
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
                            xRadius: 186, yRadius: 186)
    NSGradient(starting: NSColor(srgbRed: 0.25, green: 0.21, blue: 0.43, alpha: 1),
               ending: NSColor(srgbRed: 0.05, green: 0.04, blue: 0.14, alpha: 1))!
        .draw(in: tile, angle: -78)
    NSColor.white.withAlphaComponent(0.15).setStroke()
    tile.lineWidth = 5
    tile.stroke()

    let left = NSBezierPath(ovalIn: NSRect(x: 169, y: 272, width: 480, height: 480))
    let right = NSBezierPath(ovalIn: NSRect(x: 375, y: 272, width: 480, height: 480))
    NSGradient(starting: NSColor(srgbRed: 0.98, green: 0.82, blue: 1, alpha: 1),
               ending: NSColor(srgbRed: 0.58, green: 0.36, blue: 0.98, alpha: 1))!
        .draw(in: left, angle: -70)
    NSGradient(starting: NSColor(srgbRed: 0.64, green: 0.56, blue: 1, alpha: 1),
               ending: NSColor(srgbRed: 0.35, green: 0.71, blue: 1, alpha: 1))!
        .draw(in: right, angle: -110)

    left.addClip()
    NSColor.white.setFill()
    right.fill()
    let star = NSBezierPath()
    star.move(to: NSPoint(x: 512, y: 657))
    star.curve(to: NSPoint(x: 620, y: 512), controlPoint1: NSPoint(x: 532, y: 551),
               controlPoint2: NSPoint(x: 539, y: 541))
    star.curve(to: NSPoint(x: 512, y: 367), controlPoint1: NSPoint(x: 539, y: 483),
               controlPoint2: NSPoint(x: 532, y: 473))
    star.curve(to: NSPoint(x: 404, y: 512), controlPoint1: NSPoint(x: 492, y: 473),
               controlPoint2: NSPoint(x: 485, y: 483))
    star.curve(to: NSPoint(x: 512, y: 657), controlPoint1: NSPoint(x: 485, y: 541),
               controlPoint2: NSPoint(x: 492, y: 551))
    star.close()
    NSColor(srgbRed: 0.27, green: 0.19, blue: 0.55, alpha: 1).setFill()
    star.fill()
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let factor = CGFloat(pixels) / 1024
        context.cgContext.scaleBy(x: factor, y: factor)
        artwork()
        NSGraphicsContext.restoreGraphicsState()

        let suffix = scale == 2 ? "@2x" : ""
        let file = folder.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        try rep.representation(using: .png, properties: [:])!.write(to: file)
    }
}
