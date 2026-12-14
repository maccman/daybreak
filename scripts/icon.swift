import AppKit

// Draw in a 1024-point coordinate system with the origin at bottom left.
func color(_ n: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(n >> 16) / 255, green: CGFloat(n >> 8 & 255) / 255, blue: CGFloat(n & 255) / 255, alpha: 1)
}
func paint(_ shape: NSBezierPath, _ colors: [Int], _ angle: CGFloat = 90) {
    NSGradient(colors: colors.map(color))!.draw(in: shape, angle: angle)
}
func render(_ pixels: Int, to url: URL) throws {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = ctx
    let scale = CGFloat(pixels) / 1024
    ctx.cgContext.scaleBy(x: scale, y: scale)
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = .black.withAlphaComponent(0.23)
    shadow.shadowOffset = NSSize(width: 0, height: -10)
    shadow.shadowBlurRadius = 20
    shadow.set()
    color(0xeb5218).setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    tile.addClip()
    paint(tile, [0xdb411c, 0xff6720, 0xff983f], 65)
    paint(NSBezierPath(ovalIn: NSRect(x: 310, y: 298, width: 404, height: 404)), [0xffb123, 0xffdb67, 0xfff8d7])
    for i in -3...3 {
        let a = CGFloat(i) * .pi / 7
        let line = NSBezierPath()
        line.move(to: .init(x: 512 + sin(a) * 257, y: 500 + cos(a) * 257))
        line.line(to: .init(x: 512 + sin(a) * 313, y: 500 + cos(a) * 313))
        line.lineWidth = 28
        line.lineCapStyle = .round
        color(0xfff6de).setStroke()
        line.stroke()
    }
    let left = NSBezierPath()
    left.move(to: .init(x: 90, y: 555))
    left.line(to: .init(x: 890, y: 46))
    left.line(to: .init(x: 90, y: 46))
    left.close()
    paint(left, [0xffb987, 0xffebd6, 0xfffdfa], 140)
    let right = NSBezierPath()
    right.move(to: .init(x: 934, y: 555))
    right.line(to: .init(x: 134, y: 46))
    right.line(to: .init(x: 934, y: 46))
    right.close()
    paint(right, [0xffdec4, 0xfff6e8, 0xffffff], 70)
    tile.lineWidth = 12
    NSColor.white.withAlphaComponent(0.19).setStroke()
    tile.stroke()
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])!.write(to: url)
}
let folder = URL(fileURLWithPath: "build/AppIcon.iconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for multiplier in 1...2 {
        let name = "icon_\(size)x\(size)" + (multiplier == 2 ? "@2x" : "") + ".png"
        try render(size * multiplier, to: folder.appendingPathComponent(name))
    }
}
