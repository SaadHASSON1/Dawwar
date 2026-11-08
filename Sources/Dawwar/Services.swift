import AppKit

/// Finder right-click → Quick Actions / Services → "حوّل بـ دوّار".
/// Declared in Info.plist (NSServices); macOS hands us the selected files on a pasteboard.
@MainActor
final class ServiceProvider: NSObject {
    static let shared = ServiceProvider()

    @objc func openFiles(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = (pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else {
            error.pointee = "ما في ملفات" as NSString
            return
        }
        MainWindow.shared.model.load(urls)
        MainWindow.shared.show()
    }
}
