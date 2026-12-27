// Draws the app icon: a prompt whose cursor is a route to three hosts.
// Run from the project folder: swift Tools/make-icon.swift && iconutil -c icns AppIcon.iconset -o Resources/AppIcon.icns && rm -r AppIcon.iconset
import AppKit

func draw(_ pixels: Int) -> Data {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    let context = NSGraphicsContext.current!.cgContext
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)

    // Apple's grid: an 824-point plate in the middle of 1024.
    let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.3).cgColor)
    NSColor.black.setFill()
    plate.fill()
    context.restoreGState()
    NSGradient(colors: [NSColor(srgbRed: 0.36, green: 0.30, blue: 0.86, alpha: 1), NSColor(srgbRed: 0.24, green: 0.55, blue: 0.86, alpha: 1), NSColor(srgbRed: 0.25, green: 0.74, blue: 0.70, alpha: 1)])!
        .draw(in: plate, angle: -60)

    func line(_ width: CGFloat, _ alpha: CGFloat, _ build: (NSBezierPath) -> Void) {
        let path = NSBezierPath()
        path.lineWidth = width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        build(path)
        NSColor.white.withAlphaComponent(alpha).setStroke()
        path.stroke()
    }
    line(74, 1) { $0.move(to: NSPoint(x: 268, y: 662)); $0.line(to: NSPoint(x: 424, y: 512)); $0.line(to: NSPoint(x: 268, y: 362)) }
    let start = NSPoint(x: 540, y: 512), hosts = [NSPoint(x: 744, y: 690), NSPoint(x: 744, y: 512), NSPoint(x: 744, y: 334)]
    for host in hosts {
        line(30, 0.75) { $0.move(to: start); $0.curve(to: host, controlPoint1: NSPoint(x: 650, y: 512), controlPoint2: NSPoint(x: 630, y: host.y)) }
    }
    NSColor.white.setFill()
    for (point, radius) in [(start, 40.0)] + hosts.map({ ($0, 52.0) }) {
        NSBezierPath(ovalIn: NSRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return image.representation(using: .png, properties: [:])!
}

try FileManager.default.createDirectory(atPath: "AppIcon.iconset", withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: URL(fileURLWithPath: "AppIcon.iconset/icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: URL(fileURLWithPath: "AppIcon.iconset/icon_\(size)x\(size)@2x.png"))
}
