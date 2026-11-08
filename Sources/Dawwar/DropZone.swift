import AppKit
import SwiftUI

/// AppKit layer over the wheel that handles drops, hover and clicks.
/// Being a real NSDraggingDestination lets us swap the dragged file's big preview
/// for a small glowing ball while it's over the wheel, so it never hides the slices.
struct WheelDropZone: NSViewRepresentable {
    let model: AppModel
    let geometry: WheelGeometry

    func makeNSView(context: Context) -> DropZoneView {
        let v = DropZoneView()
        v.model = model
        v.geometry = geometry
        return v
    }

    func updateNSView(_ v: DropZoneView, context: Context) {
        v.model = model
        v.geometry = geometry
    }
}

final class DropZoneView: NSView {
    var model: AppModel!
    var geometry: WheelGeometry!
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }   // match SwiftUI's top-left origin

    /// Only the round wheel is ours; the square's corners let clicks through to whatever is beneath.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let g = geometry, let sv = superview else { return super.hitTest(point) }
        let p = convert(point, from: sv)
        return hypot(p.x - g.center.x, p.y - g.center.y) <= g.outer + 8 ? super.hitTest(point) : nil
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    private func point(_ windowPoint: NSPoint) -> CGPoint { convert(windowPoint, from: nil) }

    // MARK: Mouse

    override func mouseMoved(with e: NSEvent) {
        MainActor.assumeIsolated {
            // Only write when the slice actually changes: every write re-renders the wheel.
            let i = model.files.isEmpty || model.isWorking ? nil : geometry.index(at: point(e.locationInWindow))
            if model.hovered != i { model.hovered = i }
        }
    }
    override func mouseExited(with e: NSEvent) { MainActor.assumeIsolated { if model.hovered != nil { model.hovered = nil } } }
    override func mouseDown(with e: NSEvent) {}
    override func mouseUp(with e: NSEvent) {
        let p = point(e.locationInWindow)
        MainActor.assumeIsolated {
            if model.isWorking {                      // click the centre to cancel
                if geometry.isCenter(p) { model.cancelJob() }
                return
            }
            guard !model.isFloating else { return }   // Finder wheel is drop-only
            if let i = geometry.index(at: p), i < model.targets.count { model.convert(to: model.targets[i]) }
            else if geometry.isCenter(p) { model.openPanel() }
        }
    }

    // MARK: Dragging

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        MainActor.assumeIsolated { model.dropTargeted = true }
        shrinkToBall(sender)
        return update(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        MainActor.assumeIsolated { model.dropTargeted = false; model.hovered = nil }
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let p = point(sender.draggingLocation)
        let urls = (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                          options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else { return false }
        MainActor.assumeIsolated {
            let index = geometry.index(at: p)
            model.dropTargeted = false
            model.didDrop = true
            model.hovered = nil
            model.handleDrop(urls, on: index)
        }
        return true
    }

    private func update(_ sender: NSDraggingInfo) -> NSDragOperation {
        let p = point(sender.draggingLocation)
        MainActor.assumeIsolated {
            // Holding a different key mid-drag flips the wheel right here too.
            if let m = WheelMode(flags: NSEvent.modifierFlags), m != model.mode {
                withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { model.mode = m }
                Haptics.bump()
            }
            let i = geometry.index(at: p)
            if model.hovered != i { model.hovered = i }
        }
        return .copy
    }

    /// Replace each dragged item's image with a small orb centred on the pointer.
    private func shrinkToBall(_ sender: NSDraggingInfo) {
        sender.draggingFormation = .pile
        sender.animatesToDestination = false
        let mode = MainActor.assumeIsolated { model.mode }
        let ball = Self.ball(mode)
        let p = point(sender.draggingLocation)
        var i = 0
        sender.enumerateDraggingItems(options: [], for: self, classes: [NSURL.self], searchOptions: [:]) { item, _, _ in
            let d: CGFloat = 26
            let off = CGFloat(min(i, 3)) * 3
            item.draggingFrame = NSRect(x: p.x - d / 2 + off, y: p.y - d / 2 - off, width: d, height: d)
            item.imageComponentsProvider = {
                let c = NSDraggingImageComponent(key: .icon)
                c.contents = ball
                c.frame = NSRect(x: 0, y: 0, width: d, height: d)
                return [c]
            }
            i += 1
        }
    }

    static func ball(_ mode: WheelMode) -> NSImage {
        let size = NSSize(width: 26, height: 26)
        return NSImage(size: size, flipped: false) { r in
            let colors = Theme.colors(mode).map { NSColor($0) }
            let inner = r.insetBy(dx: 4, dy: 4)
            // glow
            NSGraphicsContext.current?.cgContext.setShadow(offset: .zero, blur: 6, color: colors[0].withAlphaComponent(0.9).cgColor)
            let path = NSBezierPath(ovalIn: inner)
            NSGradient(colors: colors)?.draw(in: path, angle: -45)
            NSGraphicsContext.current?.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
            NSColor.white.withAlphaComponent(0.9).setStroke()
            path.lineWidth = 1.5
            path.stroke()
            // highlight
            NSColor.white.withAlphaComponent(0.55).setFill()
            NSBezierPath(ovalIn: NSRect(x: inner.minX + 4, y: inner.midY + 1, width: 6, height: 4)).fill()
            return true
        }
    }
}
