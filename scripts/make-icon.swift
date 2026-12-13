// Draws Utopia's app icon and writes it as an .iconset folder.
//   swift scripts/make-icon.swift build/AppIcon.iconset
import AppKit

func draw(size: Int) -> Data? {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let cg = context.cgContext
    let s = CGFloat(size) / 1024
    cg.scaleBy(x: s, y: s)

    // The rounded square every macOS icon sits on.
    let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: plate, cornerWidth: 186, cornerHeight: 186, transform: nil)
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: CGColor(gray: 0, alpha: 0.35))
    cg.addPath(shape)
    cg.setFillColor(CGColor(red: 0.05, green: 0.07, blue: 0.13, alpha: 1))
    cg.fillPath()
    cg.restoreGState()

    cg.saveGState()
    cg.addPath(shape)
    cg.clip()
    let space = CGColorSpaceCreateDeviceRGB()
    let background = CGGradient(colorsSpace: space, colors: [
        CGColor(red: 0.12, green: 0.16, blue: 0.29, alpha: 1), CGColor(red: 0.04, green: 0.05, blue: 0.10, alpha: 1),
    ] as CFArray, locations: [0, 1])!
    cg.drawLinearGradient(background, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // A "U" drawn like two branches that join: the letter and a commit graph at once.
    let u = CGMutablePath()
    u.move(to: CGPoint(x: 338, y: 700))
    u.addLine(to: CGPoint(x: 338, y: 500))
    u.addArc(center: CGPoint(x: 512, y: 500), radius: 174, startAngle: .pi, endAngle: 0, clockwise: false)
    u.addLine(to: CGPoint(x: 686, y: 700))
    cg.addPath(u)
    cg.setLineWidth(92)
    cg.setLineCap(.round)
    cg.replacePathWithStrokedPath()
    cg.clip()
    let stroke = CGGradient(colorsSpace: space, colors: [
        CGColor(red: 0.23, green: 0.63, blue: 1.0, alpha: 1), CGColor(red: 0.78, green: 0.47, blue: 0.87, alpha: 1),
    ] as CFArray, locations: [0, 1])!
    cg.drawLinearGradient(stroke, start: CGPoint(x: 290, y: 512), end: CGPoint(x: 734, y: 512), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    cg.restoreGState()

    // The commit dots at the two branch tips.
    for x in [CGFloat(338), 686] {
        cg.setFillColor(CGColor(red: 0.05, green: 0.07, blue: 0.13, alpha: 1))
        cg.fillEllipse(in: CGRect(x: x - 27, y: 700 - 27, width: 54, height: 54))
        cg.setFillColor(CGColor(gray: 1, alpha: 0.95))
        cg.fillEllipse(in: CGRect(x: x - 15, y: 700 - 15, width: 30, height: 30))
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    FileHandle.standardError.write("usage: make-icon.swift <output.iconset>\n".data(using: .utf8)!)
    exit(2)
}
let out = URL(fileURLWithPath: arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    guard let data = draw(size: points * scale) else {
        FileHandle.standardError.write("could not draw \(name)\n".data(using: .utf8)!)
        exit(1)
    }
    try data.write(to: out.appendingPathComponent(name))
}
