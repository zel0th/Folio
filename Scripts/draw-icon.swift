import AppKit
import Foundation

guard CommandLine.arguments.count == 2 else { fatalError("Expected iconset path") }
let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r, green: g, blue: b, alpha: a)
}

func drawIcon(pixels: Int, filename: String) throws {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let context = NSGraphicsContext.current!.cgContext
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)

    let tile = NSBezierPath(roundedRect: NSRect(x: 66, y: 66, width: 892, height: 892), xRadius: 204, yRadius: 204)
    let shadow = NSShadow()
    shadow.shadowColor = .black.withAlphaComponent(0.24)
    shadow.shadowBlurRadius = 22
    shadow.shadowOffset = NSSize(width: 0, height: -9)
    shadow.set()
    rgb(0.96, 0.39, 0.04).setFill()
    tile.fill()
    NSShadow().set()
    NSGradient(starting: rgb(1.0, 0.63, 0.14), ending: rgb(0.95, 0.30, 0.015))!.draw(in: tile, angle: -75)
    NSColor.white.withAlphaComponent(0.12).setStroke()
    tile.lineWidth = 3
    tile.stroke()

    // A quiet inset sheet is the translucent navigation layer behind the book.
    let glass = NSBezierPath(roundedRect: NSRect(x: 249, y: 260, width: 540, height: 525), xRadius: 69, yRadius: 69)
    let rotation = AffineTransform(rotationByDegrees: -7)
    glass.transform(using: rotation)
    NSColor.white.withAlphaComponent(0.10).setFill()
    glass.fill()
    NSColor.white.withAlphaComponent(0.16).setStroke()
    glass.lineWidth = 3
    glass.stroke()

    let bookShadow = NSShadow()
    bookShadow.shadowColor = .black.withAlphaComponent(0.30)
    bookShadow.shadowBlurRadius = 28
    bookShadow.shadowOffset = NSSize(width: 0, height: -14)
    bookShadow.set()
    let cover = NSBezierPath(roundedRect: NSRect(x: 235, y: 228, width: 554, height: 539), xRadius: 44, yRadius: 44)
    rgb(0.84, 0.30, 0.035).setFill()
    cover.fill()
    NSShadow().set()

    let left = NSBezierPath()
    left.move(to: NSPoint(x: 270, y: 720))
    left.curve(to: NSPoint(x: 504, y: 681), controlPoint1: NSPoint(x: 348, y: 739), controlPoint2: NSPoint(x: 443, y: 729))
    left.line(to: NSPoint(x: 504, y: 281))
    left.curve(to: NSPoint(x: 270, y: 318), controlPoint1: NSPoint(x: 432, y: 328), controlPoint2: NSPoint(x: 354, y: 340))
    left.close()
    NSGradient(starting: rgb(0.99, 0.93, 0.83), ending: rgb(1.0, 0.99, 0.96))!.draw(in: left, angle: 0)

    let right = NSBezierPath()
    right.move(to: NSPoint(x: 520, y: 681))
    right.curve(to: NSPoint(x: 754, y: 720), controlPoint1: NSPoint(x: 582, y: 729), controlPoint2: NSPoint(x: 676, y: 739))
    right.line(to: NSPoint(x: 754, y: 318))
    right.curve(to: NSPoint(x: 520, y: 281), controlPoint1: NSPoint(x: 668, y: 340), controlPoint2: NSPoint(x: 592, y: 328))
    right.close()
    NSGradient(starting: rgb(1.0, 0.95, 0.87), ending: rgb(1.0, 1.0, 0.98))!.draw(in: right, angle: 0)

    let bookmark = NSBezierPath()
    bookmark.move(to: NSPoint(x: 658, y: 728))
    bookmark.line(to: NSPoint(x: 706, y: 729))
    bookmark.line(to: NSPoint(x: 706, y: 566))
    bookmark.line(to: NSPoint(x: 682, y: 588))
    bookmark.line(to: NSPoint(x: 658, y: 566))
    bookmark.close()
    rgb(0.92, 0.25, 0.055).setFill()
    bookmark.fill()

    if pixels >= 64 {
        for offset: CGFloat in [0, 49, 98] {
            let line = NSBezierPath()
            line.move(to: NSPoint(x: 315, y: 614 - offset))
            line.curve(to: NSPoint(x: 456, y: 594 - offset), controlPoint1: NSPoint(x: 362, y: 620 - offset), controlPoint2: NSPoint(x: 414, y: 610 - offset))
            line.lineCapStyle = .round
            line.lineWidth = 10
            rgb(0.49, 0.29, 0.16, 0.34).setStroke()
            line.stroke()
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    let png = bitmap.representation(using: .png, properties: [:])!
    try png.write(to: destination.appendingPathComponent(filename))
}

for size in [16, 32, 128, 256, 512] {
    try drawIcon(pixels: size, filename: "icon_\(size)x\(size).png")
    try drawIcon(pixels: size * 2, filename: "icon_\(size)x\(size)@2x.png")
}
