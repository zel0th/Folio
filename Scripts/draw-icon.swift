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

    // A wide, softly bound open book, with rounded page corners and a
    // continuous leather lip. The bookmark and three strokes identify Folio.
    let cover = NSBezierPath()
    cover.move(to:NSPoint(x:512,y:683))
    cover.curve(to:NSPoint(x:220,y:721),controlPoint1:NSPoint(x:427,y:720),controlPoint2:NSPoint(x:290,y:733))
    cover.curve(to:NSPoint(x:186,y:684),controlPoint1:NSPoint(x:198,y:717),controlPoint2:NSPoint(x:186,y:705))
    cover.line(to:NSPoint(x:186,y:349))
    cover.curve(to:NSPoint(x:220,y:308),controlPoint1:NSPoint(x:186,y:323),controlPoint2:NSPoint(x:198,y:309))
    cover.curve(to:NSPoint(x:473,y:306),controlPoint1:NSPoint(x:303,y:303),controlPoint2:NSPoint(x:400,y:325))
    cover.curve(to:NSPoint(x:512,y:290),controlPoint1:NSPoint(x:489,y:302),controlPoint2:NSPoint(x:499,y:290))
    cover.curve(to:NSPoint(x:551,y:306),controlPoint1:NSPoint(x:525,y:290),controlPoint2:NSPoint(x:535,y:302))
    cover.curve(to:NSPoint(x:804,y:308),controlPoint1:NSPoint(x:624,y:325),controlPoint2:NSPoint(x:721,y:303))
    cover.curve(to:NSPoint(x:838,y:349),controlPoint1:NSPoint(x:826,y:309),controlPoint2:NSPoint(x:838,y:323))
    cover.line(to:NSPoint(x:838,y:684))
    cover.curve(to:NSPoint(x:804,y:721),controlPoint1:NSPoint(x:838,y:705),controlPoint2:NSPoint(x:826,y:717))
    cover.curve(to:NSPoint(x:512,y:683),controlPoint1:NSPoint(x:734,y:733),controlPoint2:NSPoint(x:597,y:720))
    cover.close()
    let bookShadow = NSShadow()
    bookShadow.shadowColor = rgb(0.52, 0.18, 0.02, 0.24)
    bookShadow.shadowBlurRadius = 22
    bookShadow.shadowOffset = NSSize(width:0,height:-12)
    bookShadow.set()
    rgb(0.96, 0.55, 0.16).setFill(); cover.fill(); NSShadow().set()
    NSGradient(starting:rgb(1.0,0.82,0.52),ending:rgb(0.92,0.47,0.11))!.draw(in: cover,angle:-75)
    cover.lineWidth=2.3; rgb(0.98,0.75,0.40,0.6).setStroke();cover.stroke()
    
    // Rounded backing is visible on the sides and underneath, without
    // enclosing the open book in a square. Both leaves meet without a gap.
    let left = NSBezierPath()
    left.move(to:NSPoint(x:512,y:676))
    left.curve(to:NSPoint(x:258,y:746),controlPoint1:NSPoint(x:439,y:727),controlPoint2:NSPoint(x:341,y:756))
    left.curve(to:NSPoint(x:218,y:704),controlPoint1:NSPoint(x:232,y:743),controlPoint2:NSPoint(x:218,y:727))
    left.line(to:NSPoint(x:218,y:374))
    left.curve(to:NSPoint(x:259,y:337),controlPoint1:NSPoint(x:218,y:345),controlPoint2:NSPoint(x:235,y:335))
    left.curve(to:NSPoint(x:483,y:324),controlPoint1:NSPoint(x:337,y:349),controlPoint2:NSPoint(x:429,y:361))
    left.curve(to:NSPoint(x:512,y:307),controlPoint1:NSPoint(x:498,y:314),controlPoint2:NSPoint(x:505,y:307))
    left.close()
    let right = NSBezierPath()
    right.move(to:NSPoint(x:512,y:676))
    right.curve(to:NSPoint(x:766,y:746),controlPoint1:NSPoint(x:585,y:727),controlPoint2:NSPoint(x:683,y:756))
    right.curve(to:NSPoint(x:806,y:704),controlPoint1:NSPoint(x:792,y:743),controlPoint2:NSPoint(x:806,y:727))
    right.line(to:NSPoint(x:806,y:374))
    right.curve(to:NSPoint(x:765,y:337),controlPoint1:NSPoint(x:806,y:345),controlPoint2:NSPoint(x:789,y:335))
    right.curve(to:NSPoint(x:541,y:324),controlPoint1:NSPoint(x:687,y:349),controlPoint2:NSPoint(x:595,y:361))
    right.curve(to:NSPoint(x:512,y:307),controlPoint1:NSPoint(x:526,y:314),controlPoint2:NSPoint(x:519,y:307))
    right.close()
    let pageShadow=NSShadow()
    pageShadow.shadowColor=rgb(0.57,0.26,0.035,0.18)
    pageShadow.shadowBlurRadius=6; pageShadow.shadowOffset=NSSize(width:0,height:-4)
    pageShadow.set()
    rgb(1,0.97,0.90).setFill();left.fill();right.fill(); NSShadow().set()
    NSGradient(colors:[rgb(1,0.98,0.94),rgb(1,0.97,0.90),rgb(0.95,0.86,0.76)],atLocations:[0,0.72,1],colorSpace:.sRGB)!.draw(in:left,angle:0)
    NSGradient(colors:[rgb(0.96,0.88,0.78),rgb(1,0.99,0.95),rgb(1,1,0.98)],atLocations:[0,0.24,1],colorSpace:.sRGB)!.draw(in:right,angle:0)

    // Small leather bookmark; softened corners, contained within page.
    let bookmark = NSBezierPath()
    bookmark.move(to:NSPoint(x:699,y:742))
    bookmark.curve(to:NSPoint(x:742,y:745),controlPoint1:NSPoint(x:714,y:744),controlPoint2:NSPoint(x:729,y:745))
    bookmark.line(to:NSPoint(x:742,y:589))
    bookmark.curve(to:NSPoint(x:735,y:586),controlPoint1:NSPoint(x:742,y:584),controlPoint2:NSPoint(x:738,y:583))
    bookmark.line(to:NSPoint(x:722,y:601))
    bookmark.curve(to:NSPoint(x:717,y:601),controlPoint1:NSPoint(x:720,y:603),controlPoint2:NSPoint(x:719,y:603))
    bookmark.line(to:NSPoint(x:706,y:586))
    bookmark.curve(to:NSPoint(x:699,y:589),controlPoint1:NSPoint(x:703,y:583),controlPoint2:NSPoint(x:699,y:584))
    bookmark.close()
    NSGradient(starting:rgb(0.97,0.34,0.12),ending:rgb(0.89,0.19,0.055))!.draw(in:bookmark,angle:-90)
    if pixels >= 64 {
        for offset: CGFloat in [0,47,94] {
            let line=NSBezierPath()
            line.move(to:NSPoint(x:268,y:620-offset))
            line.curve(to:NSPoint(x:446,y:591-offset),controlPoint1:NSPoint(x:328,y:633-offset),controlPoint2:NSPoint(x:403,y:619-offset))
            line.lineCapStyle = .round; line.lineWidth=9.5
            rgb(0.56,0.38,0.24,0.35).setStroke(); line.stroke()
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
