import AppKit
// App icon: a night-sky squircle with two counter-rotating aurora orbits and a bright "spark".

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let inset = s * 0.1
    let box = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let squircle = CGPath(roundedRect: box, cornerWidth: box.width * 0.225, cornerHeight: box.width * 0.225, transform: nil)

    // Background: flat graphite with the faintest top-to-bottom shade
    ctx.saveGState()
    ctx.addPath(squircle); ctx.clip()
    let bg = CGGradient(colorsSpace: cs, colors: [color(0.17, 0.17, 0.19), color(0.10, 0.10, 0.11)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: box.maxY), end: CGPoint(x: 0, y: box.minY), options: [])
    ctx.restoreGState()

    let c = CGPoint(x: s / 2, y: s / 2)
    func arc(radius: CGFloat, width: CGFloat, from: CGFloat, to: CGFloat, _ col: CGColor) {
        let path = CGMutablePath()
        path.addArc(center: c, radius: radius, startAngle: from, endAngle: to, clockwise: false)
        ctx.addPath(path)
        ctx.setStrokeColor(col)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
    let R = box.width * 0.29
    let blue = color(0.25, 0.52, 1.0)
    arc(radius: R, width: box.width * 0.085, from: .pi * 0.62, to: .pi * 2.38, blue)            // big orbit
    arc(radius: R * 0.55, width: box.width * 0.05, from: .pi * 1.62, to: .pi * 3.15, color(1, 1, 1, 0.9)) // inner orbit
    let a = CGFloat.pi * 2.38
    let spark = CGPoint(x: c.x + cos(a) * R, y: c.y + sin(a) * R)
    let d = box.width * 0.075
    ctx.setFillColor(color(1, 1, 1))
    ctx.fillEllipse(in: CGRect(x: spark.x - d / 2, y: spark.y - d / 2, width: d, height: d))

    // Hairline rim
    ctx.addPath(squircle)
    ctx.setStrokeColor(color(1, 1, 1, 0.10))
    ctx.setLineWidth(max(1, s * 0.004))
    ctx.strokePath()

    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

let dir = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! render(px).write(to: URL(fileURLWithPath: "\(dir)/icon_\(name).png"))
}
if CommandLine.arguments.count > 2 {
    try! render(512).write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
}
