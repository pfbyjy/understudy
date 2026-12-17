import AppKit

private func color(_ rgb: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
}

// Original comedy and tragedy artwork for the app bundle and the settings header.
private func mask(at center: CGPoint, angle: CGFloat, comedy: Bool) {
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    let context = NSGraphicsContext.current!.cgContext
    let scale = context.ctm.a
    context.translateBy(x: center.x, y: center.y)
    context.rotate(by: angle * .pi / 180)

    let face = NSBezierPath()
    face.move(to: .init(x: -181, y: 204))
    face.curve(to: .init(x: 0, y: 176), controlPoint1: .init(x: -115, y: 201), controlPoint2: .init(x: -54, y: 176))
    face.curve(to: .init(x: 181, y: 204), controlPoint1: .init(x: 54, y: 176), controlPoint2: .init(x: 115, y: 201))
    face.curve(to: .init(x: 206, y: 171), controlPoint1: .init(x: 202, y: 205), controlPoint2: .init(x: 207, y: 196))
    face.curve(to: .init(x: 0, y: -236), controlPoint1: .init(x: 201, y: -108), controlPoint2: .init(x: 92, y: -236))
    face.curve(to: .init(x: -206, y: 171), controlPoint1: .init(x: -92, y: -236), controlPoint2: .init(x: -201, y: -108))
    face.curve(to: .init(x: -181, y: 204), controlPoint1: .init(x: -207, y: 196), controlPoint2: .init(x: -202, y: 205))
    face.close()
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = color(0x120A38).withAlphaComponent(0.55)
    shadow.shadowBlurRadius = 24 * scale
    shadow.shadowOffset = NSSize(width: 0, height: -14 * scale)
    shadow.set()
    color(0x261554).setFill()
    face.fill()
    NSGraphicsContext.restoreGraphicsState()

    let tones = comedy ? [0xFFFFFF, 0xFFF2F9, 0xDBBCFE] : [0xAEF3FF, 0x81ADFE, 0x9964F1]
    NSGradient(colors: tones.map { color(UInt32($0)) })!.draw(in: face, angle: -70)
    NSColor.white.withAlphaComponent(0.45).setStroke()
    face.lineWidth = 5
    face.stroke()

    color(0x24154A).setFill()
    for side: CGFloat in [-1, 1] {
        let eye = NSBezierPath()
        let baseline: CGFloat = comedy ? 39 : 70
        let peak: CGFloat = comedy ? 136 : -21
        let inner: CGFloat = comedy ? 66 : 100
        eye.move(to: .init(x: side * 39, y: baseline))
        eye.curve(to: .init(x: side * 148, y: baseline), controlPoint1: .init(x: side * 45, y: peak),
                  controlPoint2: .init(x: side * 142, y: peak))
        eye.curve(to: .init(x: side * 39, y: baseline), controlPoint1: .init(x: side * 106, y: inner),
                  controlPoint2: .init(x: side * 81, y: inner))
        eye.close()
        eye.fill()
    }
    let mouth = NSBezierPath()
    let edge: CGFloat = comedy ? -39 : -120
    let outer: CGFloat = comedy ? -197 : 31
    let inside: CGFloat = comedy ? -74 : -69
    mouth.move(to: .init(x: -105, y: edge))
    mouth.curve(to: .init(x: 105, y: edge), controlPoint1: .init(x: -75, y: outer), controlPoint2: .init(x: 75, y: outer))
    mouth.curve(to: .init(x: -105, y: edge), controlPoint1: .init(x: 40, y: inside), controlPoint2: .init(x: -40, y: inside))
    mouth.close()
    mouth.fill()
}

func artwork() {
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(colors: [color(0x7656C4), color(0x3D2678), color(0x201439)])!.draw(in: tile, angle: -76)
    NSColor.white.withAlphaComponent(0.2).setStroke()
    tile.lineWidth = 5
    tile.stroke()
    tile.addClip()
    mask(at: .init(x: 649, y: 605), angle: -13, comedy: false)
    mask(at: .init(x: 379, y: 447), angle: 14, comedy: true)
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
