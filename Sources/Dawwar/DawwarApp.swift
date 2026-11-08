import ImageIO
import PDFKit
import AVFoundation
import SwiftUI

@main
struct DawwarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        // Menu-bar-only app. The status item + popover live in StatusBar; the window in MainWindow.
        Settings { EmptyView() }
    }
}

@MainActor
@Observable
final class MenuState {
    static let shared = MenuState()
    var recents: [URL] = Recents.items
    /// Drives the staggered fade/slide-in each time the panel opens.
    var shown = false
}

/// Menu-bar panel. A real NSMenu can't animate, so this is a small glass window whose
/// whole frame fades in while the rows slide up one after another.
struct MenuPanel: View {
    @Bindable var state: MenuState
    @Bindable var settings: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            row(0) {
                HStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 34, height: 34)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("دوّار").font(.system(size: 15, weight: .bold, design: .rounded))
                        Text("محوّل ملفات مجاني").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }

            row(1) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("اسحب ملف من الـ Finder واضغط:").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    ForEach(WheelMode.allCases, id: \.self) { m in
                        HStack(spacing: 8) {
                            Text(m.key)
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .frame(width: 24, height: 22)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.gradient(m)))
                            Text(m == .formats ? "تحويل الصيغة" : m == .tools ? "أدوات" : "إجراءات")
                                .font(.system(size: 12.5, weight: .medium))
                            Spacer()
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.primary.opacity(0.06)))
            }

            if !state.recents.isEmpty {
                row(2) { RecentsList(items: state.recents) }
            }

            row(2) {
                VStack(alignment: .leading, spacing: 7) {
                    Toggle(isOn: $settings.floatingEnabled) {
                        Text("الدولاب العائم أثناء السحب").font(.system(size: 12.5))
                    }
                    Toggle(isOn: Binding(get: { settings.openAtLogin }, set: { settings.setOpenAtLogin($0) })) {
                        Text("يفتح مع تشغيل الماك").font(.system(size: 12.5))
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            row(3) {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        MenuButton(title: "فتح النافذة", icon: "macwindow") { StatusBar.shared.close(); MainWindow.shared.show() }
                        MenuButton(title: "الإعدادات", icon: "gearshape") { StatusBar.shared.close(); SettingsWindow.show() }
                    }
                    MenuButton(title: "إنهاء دوّار", icon: "power") { NSApp.terminate(nil) }
                        .keyboardShortcut("q")
                }
            }
        }
        .padding(14)
        .frame(width: 260)
        .environment(\.layoutDirection, .rightToLeft)
    }

    func row<C: View>(_ i: Int, @ViewBuilder _ content: () -> C) -> some View {
        content()
            .opacity(state.shown ? 1 : 0)
            .offset(y: state.shown ? 0 : 8)
            .animation(.spring(response: 0.38, dampingFraction: 0.82).delay(state.shown ? 0.03 + Double(i) * 0.045 : 0),
                       value: state.shown)
    }
}

struct MenuButton: View {
    let title: String
    let icon: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                Text(title).font(.system(size: 12, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor let model = AppModel()
    private var launchedAtLogin = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        let ev = NSAppleEventManager.shared().currentAppleEvent
        launchedAtLogin = ev?.eventID == kAEOpenApplication
            && ev?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        // Fallback: login items start within the first couple of minutes after boot.
        if ProcessInfo.processInfo.systemUptime < 150 { launchedAtLogin = true }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let env = ProcessInfo.processInfo.environment
        // Dev aid: Dawwar --test <formats|tools> <file[,file…]> <label…> runs jobs headless and prints results.
        let args = CommandLine.arguments
        // Dev aids for the newer features: --size <file> <bytes> · --crop <f1,f2> · --organize <pdf>
        if let i = args.firstIndex(of: "--size"), args.count > i + 2 {
            let f = URL(fileURLWithPath: args[i + 1]), b = Int(args[i + 2]) ?? 1_000_000
            Task { @MainActor in
                do { let o = try await SizeTarget.compress(f, to: b); print("OK size:", o.lastPathComponent, Converter.fileSize(o), "<=", b) }
                catch let n as Notice { print("NOTICE size:", n.text, n.files.map { Converter.fileSize($0) }) }
                catch { print("FAIL size:", error.localizedDescription) }
                exit(0)
            }
            return
        }
        if let i = args.firstIndex(of: "--crop"), args.count > i + 1 {
            let fs = args[i + 1].split(separator: ",").map { URL(fileURLWithPath: String($0)) }
            MainActor.assumeIsolated {
                do {
                    let m = try CropModel(url: fs[0], others: Array(fs.dropFirst()))
                    m.rect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
                    let outs = m.save() ?? []
                    for o in outs {
                        let src = CGImageSourceCreateWithURL(o as CFURL, nil)!
                        let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as! [CFString: Any]
                        print("OK crop:", o.lastPathComponent, p[kCGImagePropertyPixelWidth]!, "x", p[kCGImagePropertyPixelHeight]!)
                    }
                } catch { print("FAIL crop:", error) }
            }
            exit(0)
        }
        if let i = args.firstIndex(of: "--organize"), args.count > i + 1 {
            MainActor.assumeIsolated {
                do {
                    let m = try PageOrganizerModel(url: URL(fileURLWithPath: args[i + 1]))
                    m.move(4, before: 0)      // last page to the front
                    m.rotate(1)
                    m.delete(2)
                    print("order:", m.pages.map(\.id), "rot:", m.pages.map(\.rotation))
                    if let o = m.save(), let d = PDFDocument(url: o) {
                        print("OK organize:", o.lastPathComponent, "pages", d.pageCount, "rotations", (0..<d.pageCount).map { d.page(at: $0)!.rotation })
                    }
                } catch { print("FAIL organize:", error) }
            }
            exit(0)
        }
        if let i = args.firstIndex(of: "--trim"), args.count > i + 3 {
            let f = URL(fileURLWithPath: args[i + 1])
            let r = CMTimeRange(start: CMTime(seconds: Double(args[i + 2]) ?? 0, preferredTimescale: 600),
                                end: CMTime(seconds: Double(args[i + 3]) ?? 1, preferredTimescale: 600))
            Task {
                do { let o = try await Trimmer.export(f, range: r); print("OK trim:", o.lastPathComponent) }
                catch { print("FAIL trim:", error.localizedDescription) }
                exit(0)
            }
            return
        }
        if let i = args.firstIndex(of: "--test"), args.count > i + 3 {
            let mode = WheelMode(rawValue: args[i + 1]) ?? .formats
            let files = args[i + 2].split(separator: ",").map { URL(fileURLWithPath: String($0)) }
            let labels = Array(args[(i + 3)...])
            Task { @MainActor in
                let kind = FileKind.detect(files[0])
                for l in labels {
                    guard let t = Catalog.items(for: kind, mode: mode).first(where: { $0.label == l }) else { print("NO \(l)"); continue }
                    let start = Date()
                    let last = OutputBuffer()
                    let report: @Sendable (Double) -> Void = { p in last.append(Data(" \(Int(p * 100))".utf8)) }
                    do {
                        let work = Task { @MainActor in
                            try await Job.$report.withValue(report) {
                                mode == .formats ? try await Converter.convert(files[0], with: t) : try await FileTools.run(files, t)
                            }
                        }
                        if let c = env["DAWWAR_CANCEL_AFTER"].flatMap(Double.init) {
                            Task { try? await Task.sleep(for: .seconds(c)); work.cancel() }
                        }
                        let outs = try await work.value
                        let ticks = last.text.split(separator: " ")
                        print("OK \(kind) \(l): \(outs.map { "\($0.lastPathComponent) \((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)B" }.joined(separator: ", ")) [\(String(format: "%.1fs", Date().timeIntervalSince(start))), progress ticks: \(ticks.count), last: \(ticks.last ?? "-")]")
                    } catch let n as Notice { print("NOTICE \(l): \(n.text)") }
                    catch { print("FAIL \(kind) \(l): \(error.localizedDescription)") }
                }
                exit(0)
            }
            return
        }
        MainActor.assumeIsolated {
            MainWindow.shared.model = model
            if env["DAWWAR_SNAPSHOT"] == nil { StatusBar.shared.install() }
            NSApp.servicesProvider = ServiceProvider.shared
            NSUpdateDynamicServices()
            DragWatcher.shared.start()
            if env["DAWWAR_SNAPSHOT"] == nil {
                SettingsModel.shared.enableLoginOnFirstRun()
                // Opened by hand → show the window. Opened at login → stay quietly in the menu bar.
                if !launchedAtLogin { MainWindow.shared.show() }
            }
        }
        // Dev aid: DAWWAR_SNAPSHOT=/path.png [DAWWAR_FILE=/some/file] renders the window to an image.
        if let shot = env["DAWWAR_SNAPSHOT"] {
            Task { @MainActor in
                if let f = env["DAWWAR_FILE"] { model.load([URL(fileURLWithPath: f)]) }
                if let m = env["DAWWAR_MODE"].flatMap(WheelMode.init(rawValue:)) { model.mode = m }
                if let i = env["DAWWAR_HOVER"].flatMap(Int.init) { model.hovered = i }
                try? await Task.sleep(for: .seconds(Double(env["DAWWAR_DELAY"] ?? "1.5") ?? 1.5))
                model.bloomed = true
                // Offscreen render (Liquid Glass itself isn't captured, everything else is).
                MenuState.shared.shown = true
                AppModel.snapshotting = true
                var content: AnyView = env["DAWWAR_MENU"] != nil
                    ? AnyView(MenuPanel(state: MenuState.shared, settings: SettingsModel.shared).background(Color(white: 0.15)).environment(\.colorScheme, .dark))
                    : AnyView(ContentView(model: model).frame(width: 380, height: 470))
                if env["DAWWAR_VIEW"] == "settings" { content = AnyView(SettingsView(s: SettingsModel.shared)) }
                if env["DAWWAR_VIEW"] == "crop", let f = env["DAWWAR_FILE"], let cm = try? CropModel(url: URL(fileURLWithPath: f)) {
                    cm.aspect = .square
                    content = AnyView(CropView(m: cm) { _ in }.frame(width: 760, height: 560))
                }
                if env["DAWWAR_VIEW"] == "card" {
                    model.status = .working("جاري التحويل إلى MP4…"); model.progress = 0.42
                    content = AnyView(JobCard(model: model).padding(30).background(Color(white: 0.3)))
                }
                let renderer = ImageRenderer(content: content)
                renderer.scale = 2
                if let cg = renderer.cgImage {
                    try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?
                        .write(to: URL(fileURLWithPath: shot))
                }
                NSApp.terminate(nil)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // Double-clicking the app again while it runs → bring the window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated { MainWindow.shared.show() }
        return false
    }

    // Files opened via "Open With" / dropped on the app icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            model.load(urls)
            MainWindow.shared.show()
        }
    }
}

struct ContentView: View {
    @Bindable var model: AppModel

    var body: some View {
        ZStack {
            Background(model: model)

            VStack(spacing: 0) {
                Spacer(minLength: 30)
                WheelView(model: model, size: 300)
                Spacer(minLength: 10)
                ModeBar(model: model)
                StatusLine(model: model)
                    .frame(height: 40)
                    .padding(.horizontal, 18)
                    .padding(.top, 6)
                    .padding(.bottom, 10)
            }

            if let result = model.results.first, let thumb = model.resultThumbnail {
                ResultBadge(model: model, url: result, thumb: thumb)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, 14).padding(.bottom, 96)
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.2, anchor: .topLeading)
                            .combined(with: .offset(x: -110, y: -100))
                            .combined(with: .opacity),
                        removal: .scale(scale: 0.6).combined(with: .opacity)))
            }

            if !model.files.isEmpty {
                Button { withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { model.clear() } } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 26, height: 26)
                        .glass(Circle(), tint: Theme.night.opacity(0.5))
                }
                .buttonStyle(.plain)
                .contentShape(Circle())
                .keyboardShortcut(.cancelAction)     // Esc clears too
                .help("مسح (Esc)")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                // Below the window's title-bar strip: clicks up there go to window dragging, not buttons.
                .padding(.top, 34).padding(.trailing, 12)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.68), value: model.results)
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: model.files.isEmpty)
        .environment(\.layoutDirection, .leftToRight)
        .onAppear {
            model.bloomed = true
            ModifierKeys.install(model)
        }
    }
}

/// Holding ⇧ / ⌘ / ⌃ inside the window flips the wheel, same as when dragging from Finder.
@MainActor
enum ModifierKeys {
    private static var monitor: Any?
    static func install(_ model: AppModel) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { e in
            if let m = WheelMode(flags: e.modifierFlags), m != model.mode {
                withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { model.mode = m }
                Haptics.bump()
            }
            return e
        }
    }
}

extension WheelMode {
    init?(flags: NSEvent.ModifierFlags) {
        let f = flags.intersection(.deviceIndependentFlagsMask)
        if f.contains(.control) { self = .actions }
        else if f.contains(.command) { self = .tools }
        else if f.contains(.shift) { self = .formats }
        else { return nil }
    }
}

/// Deep night sky with slow drifting aurora light.
/// Plain graphite with a faint wash of the current wheel's colour at the top.
struct Background: View {
    @Bindable var model: AppModel

    var body: some View {
        ZStack {
            Color(red: 0.075, green: 0.075, blue: 0.085)
            RadialGradient(colors: [Theme.accent(model.mode).opacity(0.10), .clear],
                           center: .top, startRadius: 0, endRadius: 380)
        }
        .animation(.easeInOut(duration: 0.4), value: model.mode)
        .ignoresSafeArea()
    }
}

struct StatusLine: View {
    @Bindable var model: AppModel
    var onGlass = false

    var body: some View {
        HStack(spacing: 6) {
            switch model.status {
            case .idle:
                Text(model.files.isEmpty
                     ? "اسحب ملف على الصيغة اللي بدك ياها، أو كبسة بالنص لتختار ملف"
                     : "\(model.kind.arabicName) — \(model.mode == .formats ? "اختار الصيغة" : model.mode == .tools ? "اختار أداة" : "اختار إجراء")")
            case .working(let s):
                Text(s)
            case .done(let s):
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.mint)
                Text(s)
            case .failed(let s):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                Text(s)
            }
        }
        .font(.system(size: 13, weight: .medium, design: .rounded))
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .foregroundStyle(.white.opacity(0.92))
        .shadow(color: .black.opacity(onGlass ? 0 : 0.25), radius: 2, y: 1)
        .contentTransition(.opacity)
        .frame(maxWidth: .infinity)
        .id(model.status)
        .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: model.status)
    }
}

struct ResultBadge: View {
    @Bindable var model: AppModel
    let url: URL
    let thumb: NSImage

    var body: some View {
        VStack(spacing: 4) {
            Image(nsImage: thumb).resizable().scaledToFill()
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.85), lineWidth: 1.5))
                .shadow(color: .black.opacity(0.3), radius: 10, y: 5)
                .rotationEffect(.degrees(-4))
                .overlay(alignment: .bottomTrailing) {
                    if url.hasDirectoryPath {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white, Theme.violet)
                            .padding(5).glass(Circle(), tint: Theme.night.opacity(0.5))
                            .offset(x: 8, y: 6)
                    }
                }
            FileChip(text: model.results.count > 1 ? "\(model.results.count) ملفات" : "\u{2066}\(url.lastPathComponent)\u{2069}")
                .frame(maxWidth: 150)
        }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .onTapGesture { model.revealResults() }
        .help("اسحبه لأي مكان، أو كبسة لتشوفه بالـ Finder")
    }
}
