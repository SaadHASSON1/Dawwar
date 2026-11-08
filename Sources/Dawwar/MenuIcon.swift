import AppKit

/// Menu-bar glyph drawn from the app logo: a big orbit, a small counter-orbit and a spark.
/// Template image, so macOS tints it for light / dark menu bars automatically.
enum MenuIcon {
    static func make(size: CGFloat = 18) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
            let c = NSPoint(x: r.midX, y: r.midY)
            let k = size / 18
            NSColor.black.set()

            let outer = NSBezierPath()
            outer.appendArc(withCenter: c, radius: 6.6 * k, startAngle: 112, endAngle: 68 + 360, clockwise: false)
            outer.lineWidth = 1.9 * k
            outer.lineCapStyle = .round
            outer.stroke()

            let inner = NSBezierPath()
            inner.appendArc(withCenter: c, radius: 3.2 * k, startAngle: 290, endAngle: 150 + 360, clockwise: false)
            inner.lineWidth = 1.6 * k
            inner.lineCapStyle = .round
            inner.stroke()

            // spark at the open end of the big orbit
            let a = 68.0 * .pi / 180
            let s = NSPoint(x: c.x + cos(a) * 6.6 * k, y: c.y + sin(a) * 6.6 * k)
            let d = 3.6 * k
            NSBezierPath(ovalIn: NSRect(x: s.x - d / 2, y: s.y - d / 2, width: d, height: d)).fill()
            return true
        }
        img.isTemplate = true
        return img
    }
}
