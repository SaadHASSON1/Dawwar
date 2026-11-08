import AppKit
import SwiftUI

/// Watches system-wide drags. When the user drags files (from Finder, Desktop, anywhere)
/// while holding Shift, a floating wheel pops up around the pointer.
@MainActor
final class DragWatcher {
    static let shared = DragWatcher()

    let model: AppModel = { let m = AppModel(); m.isFloating = true; return m }()
    private var panel: NSPanel?
    private var monitors: [Any] = []
    private var changeCountAtMouseDown = 0
    private var showing = false
    private var hideWork: DispatchWorkItem?
    /// While the wheel is up, our own panel is under the pointer, so global monitors go quiet.
    /// A light 60 Hz poll keeps reading the modifier keys and notices when the button is released.
    private var poll: Timer?
    private var released = false

    static let panelSize = NSSize(width: 340, height: 430)
    static let wheelCenterFromTop: CGFloat = 14 + 30 + 10 + 150

    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "floatingWheel") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "floatingWheel") }
    }

    func start() {
        guard monitors.isEmpty else { return }
        let drag = NSPasteboard(name: .drag)
        changeCountAtMouseDown = drag.changeCount

        // Global monitors run on the main thread; handle inline (no Task per event) and bail out
        // immediately for ordinary drags — window moves, text selection — that don't hold ⇧/⌃/⌘.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown, handler: { _ in
            MainActor.assumeIsolated { DragWatcher.shared.changeCountAtMouseDown = NSPasteboard(name: .drag).changeCount }
        }) { monitors.append(m) }

        if let m = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged, handler: { e in
            guard WheelMode(flags: e.modifierFlags) != nil else { return }
            MainActor.assumeIsolated { DragWatcher.shared.dragged() }
        }) { monitors.append(m) }

        if let m = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { _ in
            MainActor.assumeIsolated { DragWatcher.shared.mouseUp() }
        }) { monitors.append(m) }
    }

    private func startPolling() {
        poll?.invalidate()
        released = false
        // Runs only while the wheel is on screen (a drag is in progress); stops on release.
        let t = Timer(timeInterval: 1 / 60, repeats: true) { _ in
            MainActor.assumeIsolated { DragWatcher.shared.tick() }
        }
        t.tolerance = 0.004   // let macOS coalesce wake-ups
        RunLoop.main.add(t, forMode: .common)
        poll = t
    }

    private func tick() {
        guard showing else { poll?.invalidate(); poll = nil; return }
        if NSEvent.pressedMouseButtons & 1 == 0 {
            poll?.invalidate(); poll = nil
            mouseUp()
            return
        }
        guard !model.didDrop, !model.isWorking, let mode = WheelMode(flags: NSEvent.modifierFlags),
              mode != model.mode else { return }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { model.mode = mode }
        Haptics.bump()
    }

    private func dragged() {
        guard enabled, !showing, !model.isWorking, let mode = WheelMode(flags: NSEvent.modifierFlags) else { return }
        model.mode = mode
        let pb = NSPasteboard(name: .drag)
        guard pb.changeCount != changeCountAtMouseDown,
              let urls = pb.readObjects(forClasses: [NSURL.self],
                                        options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else { return }
        show(for: urls)
    }

    private func show(for urls: [URL]) {
        hideWork?.cancel()
        model.load(urls)
        model.didDrop = false
        let panel = self.panel ?? makePanel()
        let mouse = NSEvent.mouseLocation
        let s = Self.panelSize
        panel.setFrameOrigin(NSPoint(x: mouse.x - s.width / 2,
                                     y: mouse.y - (s.height - Self.wheelCenterFromTop)))
        model.bloomed = false
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        showing = true
        startPolling()
        DispatchQueue.main.async { [self] in model.bloomed = true }
    }

    private func mouseUp() {
        guard showing, !released else { return }
        released = true
        // Let the drop land and the conversion start before deciding.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [self] in
            if model.didDrop && model.status != .idle {
                waitThenHide()
            } else {
                hide()
            }
        }
    }

    private var isFailed: Bool { if case .failed = model.status { true } else { false } }

    private func waitThenHide() {
        if model.isWorking {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in waitThenHide() }
            return
        }
        let work = DispatchWorkItem { [self] in hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (isFailed ? 4 : 1.8), execute: work)
    }

    private func hide() {
        guard let panel else { return }
        model.bloomed = false   // slices fold back into the centre
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.32; panel.animator().alphaValue = 0 },
                                             completionHandler: { [self] in
            Task { @MainActor in
                panel.orderOut(nil)
                showing = false
                released = false
                model.clear()
            }
        })
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: Self.panelSize),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.isMovable = false
        p.hidesOnDeactivate = false
        let host = NSHostingView(rootView: FloatingWheelView(model: model))
        host.frame = NSRect(origin: .zero, size: Self.panelSize)
        p.contentView = host
        panel = p
        return p
    }
}

struct FloatingWheelView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 10) {
            ModeBar(model: model, interactive: false)
                .frame(height: 30)
                .padding(.top, 14)
                .opacity(model.showJobCard ? 0 : 1)
            ZStack {
                if model.showJobCard {
                    JobCard(model: model)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                } else {
                    WheelView(model: model, size: 300)
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                }
            }
            .frame(width: 300, height: 300)
            .animation(.spring(response: 0.45, dampingFraction: 0.8), value: model.showJobCard)
            if !model.showJobCard && model.status != .idle {
                StatusLine(model: model, onGlass: true)
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .glass(Capsule())
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 400)
                    .transition(.scale(scale: 0.8, anchor: .top).combined(with: .opacity))
            }
            Spacer(minLength: 0)
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.75), value: model.status)
        .frame(width: DragWatcher.panelSize.width, height: DragWatcher.panelSize.height)
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// Compact card a long job folds into, so the big wheel isn't left hovering over the screen.
struct JobCard: View {
    @Bindable var model: AppModel

    var title: String { if case .working(let s) = model.status { s } else { "" } }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                if let t = model.thumbnail {
                    Image(nsImage: t).resizable().scaledToFill()
                        .frame(width: 46, height: 46)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                ProgressRing(diameter: 58, colors: Theme.colors(model.mode), progress: model.progress, lineWidth: 3)
            }
            .frame(width: 60, height: 60)

            VStack(alignment: .leading, spacing: 5) {
                Text(model.nameText).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(title).font(.system(size: 11)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.12))
                        Capsule().fill(Theme.gradient(model.mode))
                            .frame(width: g.size.width * (model.progress ?? 0.05))
                            .animation(.easeOut(duration: 0.25), value: model.progress)
                    }
                }
                .frame(height: 5)
            }
            .foregroundStyle(.white)
            .frame(width: 130, alignment: .leading)

            VStack(spacing: 6) {
                Text(model.progress.map { "\(Int($0 * 100))%" } ?? "…")
                    .font(.system(size: 13, weight: .bold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
                Button { model.cancelJob() } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(.white.opacity(0.15)))
                }
                .buttonStyle(.plain)
                .help("إلغاء")
            }
            .frame(width: 40)
        }
        .padding(14)
        .glass(RoundedRectangle(cornerRadius: 24, style: .continuous), tint: Theme.night.opacity(0.6))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Theme.rim, lineWidth: 0.8))
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
        .environment(\.layoutDirection, .rightToLeft)
    }
}
