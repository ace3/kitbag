// Makes every icon size, for the app and the Chrome extension, from the drawing in Resources/AppIcon.png.
// Run from the project folder: swift Tools/make-icon.swift && iconutil -c icns AppIcon.iconset -o Resources/AppIcon.icns && rm -r AppIcon.iconset
import AppKit

let drawing = NSImage(contentsOfFile: "Resources/AppIcon.png")!
/// Small icons show only the kitten's head and paws. As parts of the drawing, from its bottom left.
let whole = NSRect(x: 0, y: 0, width: 1, height: 1), head = NSRect(x: 0.19, y: 0.37, width: 0.62, height: 0.62)

func draw(_ pixels: Int, shown points: Int) -> Data {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    NSGraphicsContext.current!.imageInterpolation = .high
    let context = NSGraphicsContext.current!.cgContext
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)

    // Apple's grid: an 824-point plate in the middle of 1024.
    let plate = NSRect(x: 100, y: 100, width: 824, height: 824), shape = NSBezierPath(roundedRect: plate, xRadius: 185, yRadius: 185)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.3).cgColor)
    NSColor.black.setFill()
    shape.fill()
    context.restoreGState()
    shape.addClip()
    let part = points <= 32 ? head : whole, size = drawing.size
    drawing.draw(in: plate, from: NSRect(x: part.minX * size.width, y: part.minY * size.height, width: part.width * size.width, height: part.height * size.height), operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    return image.representation(using: .png, properties: [:])!
}

try FileManager.default.createDirectory(atPath: "AppIcon.iconset", withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try draw(size, shown: size).write(to: URL(fileURLWithPath: "AppIcon.iconset/icon_\(size)x\(size).png"))
    try draw(size * 2, shown: size).write(to: URL(fileURLWithPath: "AppIcon.iconset/icon_\(size)x\(size)@2x.png"))
}
for size in [16, 32, 48, 128] { try draw(size, shown: size).write(to: URL(fileURLWithPath: "Extension/icons/\(size).png")) }
