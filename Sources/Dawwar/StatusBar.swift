import AppKit
import SwiftUI

/// Menu-bar icon with a native NSPopover: opens centred under the icon with the little
/// pointer, and uses the system's own "pop out of the icon" animation, like Apple's extras.
@MainActor
final class StatusBar: NSObject, NSPopoverDelegate {
    static let shared = StatusBar()
    private var item: NSStatusItem?
    private let popover = NSPopover()
    private var outsideClick: Any?

    func install() {
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = MenuIcon.make()
        item.button?.image?.accessibilityDescription = "دوّار"
        item.button?.target = self
        item.button?.action = #selector(toggle(_:))
        self.item = item

        popover.behavior = .transient        // closes when you click elsewhere
        popover.animates = true              // system pop-out animation
        popover.delegate = self
        let host = NSHostingController(rootView: MenuPanel(state: MenuState.shared, settings: SettingsModel.shared))
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
    }

    @objc private func toggle(_ sender: Any?) {
        if popover.isShown { close() } else { show() }
    }

    func show() {
        guard let button = item?.button else { return }
        MenuState.shared.shown = false
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        button.highlight(true)
        // Rows slide in just after the popover starts growing.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { MenuState.shared.shown = true }
    }

    func close() {
        popover.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        item?.button?.highlight(false)
        MenuState.shared.shown = false
    }
}
