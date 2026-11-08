import AppKit
import SwiftUI

/// ⌃ wheel: things you do *with* files rather than to them.
@MainActor
enum FileActions {

    /// Returns a short status line on success.
    static func run(_ files: [URL], _ target: Target, floating: Bool = false) async throws -> (String, [URL]) {
        guard let first = files.first else { return ("", []) }
        // Dialogs need the app active. From the Finder wheel, activating would also pull the main
        // Dawwar window forward beside the wheel — so tuck it away first (it's one click away in the menu bar).
        if floating, [.airdrop, .copyTo, .moveTo].contains(target.action) {
            MainWindow.shared.hide()
        }
        switch target.action {
        case .airdrop:
            guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: files) else {
                throw ConvertError("AirDrop مو متاح هلأ — تأكد إنو الـ Wi-Fi والبلوتوث شغالين")
            }
            NSApp.activate()
            service.perform(withItems: files)
            return ("انفتح AirDrop", [])

        case .float:
            FloatShelf.show(files)
            return ("الملف عايم عالشاشة — اسحبو لوين ما بدك", [])

        case .copyTo, .moveTo:
            let move = target.action == .moveTo
            guard let dir = chooseFolder(move ? "نقل إلى هون" : "نسخ إلى هون") else {
                throw Notice(text: "انلغى")
            }
            var outs: [URL] = []
            for f in files {
                let dest = unique(dir.appendingPathComponent(f.lastPathComponent))
                if move { try FileManager.default.moveItem(at: f, to: dest) }
                else { try FileManager.default.copyItem(at: f, to: dest) }
                outs.append(dest)
            }
            NSWorkspace.shared.activateFileViewerSelecting(outs)
            return ((move ? "انتقل " : "انتسخ ") + "\(files.count) ← \(dir.lastPathComponent)", outs)

        case .copyPath:
            let text = files.map(\.path).joined(separator: "\n")
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            return (files.count == 1 ? "انتسخ المسار" : "انتسخت \(files.count) مسارات", [])

        case .terminal:
            let dir = first.hasDirectoryPath ? first : first.deletingLastPathComponent()
            let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
                ?? URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
            try await NSWorkspace.shared.open([dir], withApplicationAt: terminal, configuration: .init())
            return ("انفتح Terminal بـ \(dir.lastPathComponent)", [])

        case .zip:
            let name = files.count == 1 ? first.deletingPathExtension().lastPathComponent : "أرشيف"
            let out = unique(first.deletingLastPathComponent().appendingPathComponent(name).appendingPathExtension("zip"))
            if files.count == 1 {
                try await Converter.run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", first.path, out.path])
            } else {
                try await Converter.run("/usr/bin/zip", ["-q", "-r", "-j", out.path] + files.map(\.path))
            }
            return (out.lastPathComponent, [out])

        case .quickLook:
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
            p.arguments = ["-p"] + files.map(\.path)
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            return ("معاينة", [])

        default:
            throw ConvertError("إجراء مو معروف")
        }
    }

    static func chooseFolder(_ prompt: String) -> URL? {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func unique(_ url: URL) -> URL {
        var u = url, n = 2
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        while FileManager.default.fileExists(atPath: u.path) {
            u = url.deletingLastPathComponent().appendingPathComponent("\(base) \(n)")
            if !ext.isEmpty { u = u.appendingPathExtension(ext) }
            n += 1
        }
        return u
    }
}

// MARK: - Float shelf

/// A small always-on-top glass card holding files, so you can drag them somewhere later.
@MainActor
final class FloatShelf: NSObject, NSWindowDelegate {
    private static var open: [FloatShelf] = []
    private let panel: NSPanel
    let files: [URL]

    static func show(_ files: [URL]) {
        let s = FloatShelf(files: files)
        open.append(s)
    }

    private init(files: [URL]) {
        self.files = files
        let size = NSSize(width: 132, height: 150)
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.delegate = self
        let host = NSHostingView(rootView: ShelfView(files: files, close: { [weak self] in self?.close() }))
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        let m = NSEvent.mouseLocation
        let offset = CGFloat(Self.open.count % 5) * 16
        panel.setFrameOrigin(NSPoint(x: m.x + 40 + offset, y: m.y - size.height / 2 - offset))
        panel.orderFrontRegardless()
    }

    func close() {
        panel.orderOut(nil)
        Self.open.removeAll { $0 === self }
    }
}

struct ShelfView: View {
    let files: [URL]
    let close: () -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 6) {
                ZStack {
                    ForEach(Array(files.prefix(3).enumerated().reversed()), id: \.offset) { i, f in
                        Image(nsImage: NSWorkspace.shared.icon(forFile: f.path))
                            .resizable().scaledToFit()
                            .frame(width: 70, height: 70)
                            .rotationEffect(.degrees(Double(i) * 7))
                            .offset(x: CGFloat(i) * 5)
                    }
                }
                .frame(height: 80)
                .overlay(DragOut(files: files))
                Text(files.count == 1 ? "\u{2066}\(files[0].lastPathComponent)\u{2069}" : "\(files.count) ملفات")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(1).truncationMode(.middle)
                    .padding(.horizontal, 8)
            }
            .frame(width: 124, height: 142)
            .glass(RoundedRectangle(cornerRadius: 26, style: .continuous), tint: Theme.night.opacity(0.55))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Theme.rim, lineWidth: 1))
            .shadow(color: .black.opacity(0.3), radius: 12, y: 6)

            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 9, weight: .heavy))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(.black.opacity(0.55)))
            }
            .buttonStyle(.plain)
            .offset(x: 2, y: 2)
        }
        .frame(width: 132, height: 150)
    }
}

/// AppKit drag source so *all* files travel together (SwiftUI's onDrag only carries one).
struct DragOut: NSViewRepresentable {
    let files: [URL]
    func makeNSView(context: Context) -> DragOutView { DragOutView(files: files) }
    func updateNSView(_ v: DragOutView, context: Context) { v.files = files }
}

final class DragOutView: NSView, NSDraggingSource {
    var files: [URL]
    init(files: [URL]) { self.files = files; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }

    override func mouseDragged(with event: NSEvent) {
        let items = files.enumerated().map { i, url -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            item.setDraggingFrame(NSRect(x: bounds.midX - 32 + CGFloat(i) * 4, y: bounds.midY - 32, width: 64, height: 64),
                                  contents: icon)
            return item
        }
        beginDraggingSession(with: items, event: event, source: self)
    }
    override func mouseDown(with event: NSEvent) {}

    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation {
        [.copy, .move, .generic]
    }
}
