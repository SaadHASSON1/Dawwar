import AppKit
import SwiftUI

/// The converter window, managed by hand so the app can live in the menu bar only
/// (no Dock icon) and open / hide the window exactly when we want.
@MainActor
final class MainWindow: NSObject, NSWindowDelegate {
    static let shared = MainWindow()
    var model: AppModel!
    private var window: NSWindow?

    var isVisible: Bool { window?.isVisible ?? false }

    func show() {
        let w = window ?? make()
        if !w.isVisible {
            model.bloomed = false
            w.center()
        }
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { self.model.bloomed = true }
    }

    func hide() {
        window?.orderOut(nil)
    }

    private func make() -> NSWindow {
        let size = NSSize(width: 380, height: 470)
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                         styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "دوّار"
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.appearance = NSAppearance(named: .darkAqua)
        w.backgroundColor = .black
        w.delegate = self
        w.contentView = NSHostingView(rootView: ContentView(model: model).frame(width: size.width, height: size.height))
        window = w
        return w
    }

    func windowWillClose(_ notification: Notification) {
        model.bloomed = false
    }
}

/// Settings in their own small window.
@MainActor
enum SettingsWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 560),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "إعدادات دوّار"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.appearance = NSAppearance(named: .darkAqua)
            let host = NSHostingView(rootView: SettingsView(s: SettingsModel.shared).padding(.top, 18).background(SettingsBackground()))
            w.contentView = host
            w.setContentSize(host.fittingSize)
            w.center()
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}
