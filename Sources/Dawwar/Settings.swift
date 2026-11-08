import AppKit
import Observation
import ServiceManagement
import SwiftUI

enum Quality: String, CaseIterable {
    case small, balanced, best
    var title: String {
        switch self { case .small: "حجم أصغر"; case .balanced: "متوازن"; case .best: "أعلى جودة" }
    }
    /// Lossy quality for normal conversions.
    var convertQuality: Double { switch self { case .small: 0.75; case .balanced: 0.88; case .best: 0.96 } }
    /// Lossy quality + max edge for the "compress" slice.
    var compressQuality: Double { switch self { case .small: 0.45; case .balanced: 0.6; case .best: 0.75 } }
    var compressMaxPixel: Int { switch self { case .small: 2048; case .balanced: 2560; case .best: 3600 } }
    var pdfDPI: CGFloat { switch self { case .small: 110; case .balanced: 150; case .best: 200 } }
    /// JPEG quality + longest image edge used when compressing PDFs (text is kept).
    var pdfImageSettings: (Double, Int) { switch self { case .small: (0.45, 1200); case .balanced: (0.6, 1700); case .best: (0.75, 2400) } }
    var videoBitsPerPixel: Double { switch self { case .small: 0.045; case .balanced: 0.07; case .best: 0.11 } }
    var videoMaxEdge: CGFloat { switch self { case .small: 1280; case .balanced: 1920; case .best: 1920 } }
}

enum SaveLocation: String, CaseIterable {
    case nextToOriginal, downloads, custom
    var title: String {
        switch self { case .nextToOriginal: "جنب الملف الأصلي"; case .downloads: "التنزيلات"; case .custom: "مجلد بختارو" }
    }
}

enum HapticStrength: String, CaseIterable {
    case off, light, medium, strong
    var title: String {
        switch self { case .off: "بدون"; case .light: "خفيف"; case .medium: "متوسط"; case .strong: "قوي" }
    }
}

/// Trackpad feedback. macOS has no intensity knob, so stronger = a firmer pattern
/// plus quick repeated pulses that the finger reads as one heavier tap.
@MainActor
enum Haptics {
    private static func pulse(_ p: NSHapticFeedbackManager.FeedbackPattern, after: Double = 0) {
        let go = { NSHapticFeedbackManager.defaultPerformer.perform(p, performanceTime: .now) }
        if after == 0 { go() } else { DispatchQueue.main.asyncAfter(deadline: .now() + after, execute: go) }
    }

    /// Crossing into a new slice.
    static func tick() {
        switch Prefs.haptics {
        case .off: break
        case .light: pulse(.alignment)
        case .medium: pulse(.levelChange)
        case .strong: pulse(.levelChange); pulse(.generic, after: 0.025)
        }
    }

    /// Ball crossing into a new slice during a drag (felt through a pressed-down trackpad).
    static func dragTick() {
        switch Prefs.haptics {
        case .off: break
        case .light: pulse(.levelChange)
        case .medium: pulse(.levelChange); pulse(.generic, after: 0.02); pulse(.levelChange, after: 0.04)
        case .strong:
            pulse(.levelChange); pulse(.generic, after: 0.016); pulse(.levelChange, after: 0.032)
            pulse(.generic, after: 0.048); pulse(.levelChange, after: 0.064)
        }
    }

    /// Switching wheels, or a job finishing.
    static func bump() {
        switch Prefs.haptics {
        case .off: break
        case .light: pulse(.levelChange)
        case .medium: pulse(.levelChange); pulse(.levelChange, after: 0.04)
        case .strong: pulse(.levelChange); pulse(.generic, after: 0.03); pulse(.levelChange, after: 0.06)
        }
    }
}

/// Plain UserDefaults reads, safe from any thread (the converters run off the main actor).
enum Prefs {
    static var d: UserDefaults { .standard }
    static var quality: Quality { Quality(rawValue: d.string(forKey: "quality") ?? "") ?? .balanced }
    static var saveLocation: SaveLocation { SaveLocation(rawValue: d.string(forKey: "saveLocation") ?? "") ?? .nextToOriginal }
    static var customFolder: URL? { d.string(forKey: "customFolder").map { URL(fileURLWithPath: $0, isDirectory: true) } }
    static var sounds: Bool { d.object(forKey: "sounds") as? Bool ?? true }
    static var haptics: HapticStrength { HapticStrength(rawValue: d.string(forKey: "haptics") ?? "") ?? .strong }
    static var revealAfter: Bool { d.object(forKey: "revealAfter") as? Bool ?? false }

    /// Folder where a result for `src` should go.
    static func outputFolder(for src: URL) -> URL {
        switch saveLocation {
        case .nextToOriginal: return src.deletingLastPathComponent()
        case .downloads:
            return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? src.deletingLastPathComponent()
        case .custom:
            if let f = customFolder, FileManager.default.fileExists(atPath: f.path) { return f }
            return src.deletingLastPathComponent()
        }
    }
}

/// Observable mirror of Prefs for the UI.
@MainActor
@Observable
final class SettingsModel {
    static let shared = SettingsModel()

    var quality = Prefs.quality { didSet { Prefs.d.set(quality.rawValue, forKey: "quality") } }
    var saveLocation = Prefs.saveLocation { didSet { Prefs.d.set(saveLocation.rawValue, forKey: "saveLocation") } }
    var customFolder = Prefs.customFolder { didSet { Prefs.d.set(customFolder?.path, forKey: "customFolder") } }
    var sounds = Prefs.sounds { didSet { Prefs.d.set(sounds, forKey: "sounds") } }
    var haptics = Prefs.haptics {
        didSet { Prefs.d.set(haptics.rawValue, forKey: "haptics"); Haptics.dragTick() }   // preview it
    }
    var revealAfter = Prefs.revealAfter { didSet { Prefs.d.set(revealAfter, forKey: "revealAfter") } }
    var floatingEnabled = DragWatcher.shared.enabled { didSet { DragWatcher.shared.enabled = floatingEnabled } }
    var openAtLogin = SMAppService.mainApp.status == .enabled
    var loginError: String?

    func setOpenAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "ما زبط: \(error.localizedDescription)"
        }
        openAtLogin = SMAppService.mainApp.status == .enabled
        if SMAppService.mainApp.status == .requiresApproval {
            loginError = "وافق عليه من إعدادات النظام ← عام ← عناصر تسجيل الدخول"
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    /// First run: turn "open at login" on by default (the whole point of a background helper).
    func enableLoginOnFirstRun() {
        guard !Prefs.d.bool(forKey: "didFirstRun") else { return }
        Prefs.d.set(true, forKey: "didFirstRun")
        if SMAppService.mainApp.status != .enabled { setOpenAtLogin(true) }
    }

    // MARK: Extra tools (ffmpeg / webp via Homebrew)

    var installing = false
    var installNote: String?
    var toolsRevision = 0        // bump to refresh the ✓ / ✗ marks

    var missingTools: [String] {
        _ = toolsRevision
        return [Tools.ffmpeg == nil ? "ffmpeg" : nil, Tools.cwebp == nil ? "webp" : nil].compactMap { $0 }
    }

    func installMissingTools() {
        guard let brew = Tools.brew else {
            installNote = "لازم Homebrew أول (مجاني). فتحتلك موقعو، انسخ أمر التنزيل والصقو بالـ Terminal."
            NSWorkspace.shared.open(URL(string: "https://brew.sh")!)
            return
        }
        let names = missingTools
        guard !names.isEmpty else { return }
        installing = true
        installNote = "عم نزّل \(names.joined(separator: " و "))… ممكن ياخد كم دقيقة"
        Task {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: brew)
            p.arguments = ["install"] + names
            var env = ProcessInfo.processInfo.environment
            env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
            p.environment = env
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            let ok: Bool = await withCheckedContinuation { cont in
                p.terminationHandler = { cont.resume(returning: $0.terminationStatus == 0) }
                do { try p.run() } catch { cont.resume(returning: false) }
            }
            installing = false
            toolsRevision += 1
            installNote = ok && missingTools.isEmpty ? "تمام! الصيغ الإضافية صارت شغالة" : "ما زبط التنزيل. جرّب بالـ Terminal: brew install \(names.joined(separator: " "))"
        }
    }

    func chooseCustomFolder() {
        NSApp.activate()
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "اختار"
        if p.runModal() == .OK, let u = p.url {
            customFolder = u
            saveLocation = .custom
        }
    }
}

// MARK: - Settings window

struct SettingsView: View {
    @Bindable var s: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("إعدادات دوّار").font(.system(size: 17, weight: .bold, design: .rounded))
                    Text("كل شي بيصير على جهازك، وما في ولا ملف بينرفع").font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
                }
            }

            section("الجودة") {
                Picker("", selection: $s.quality) {
                    ForEach(Quality.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                Text(qualityHint).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
            }

            section("وين ينحفظ الملف الجديد") {
                Picker("", selection: $s.saveLocation) {
                    ForEach(SaveLocation.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                if s.saveLocation == .custom {
                    HStack {
                        Image(systemName: "folder.fill").foregroundStyle(Theme.cyan)
                        Text(s.customFolder?.path ?? "ما اخترت مجلد").font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("تغيير…") { s.chooseCustomFolder() }.controlSize(.small)
                    }
                }
            }

            section("الاهتزاز على الـ Trackpad") {
                Picker("", selection: $s.haptics) {
                    ForEach(HapticStrength.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                Text("حط إصبعك على الـ Trackpad وجرّب").font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
            }

            section("عام") {
                toggle("يفتح لحالو مع تشغيل الماك", isOn: Binding(get: { s.openAtLogin }, set: { s.setOpenAtLogin($0) }))
                if let e = s.loginError { Text(e).font(.system(size: 11)).foregroundStyle(Theme.rose) }
                toggle("الدولاب العائم أثناء السحب من الـ Finder", isOn: $s.floatingEnabled)
                toggle("أصوات", isOn: $s.sounds)
                toggle("افتح الـ Finder على الملف بعد ما يخلص", isOn: $s.revealAfter)
            }

            section("أدوات إضافية") {
                let _ = s.toolsRevision
                HStack(spacing: 8) {
                    tool("ffmpeg", Tools.ffmpeg != nil, "MP3 · OGG · MKV · WEBM · AVI")
                    tool("webp", Tools.cwebp != nil, "WEBP")
                }
                if !s.missingTools.isEmpty {
                    HStack(spacing: 8) {
                        Button(s.installing ? "عم نزّل…" : "نزّل الناقص (مجاني)") { s.installMissingTools() }
                            .disabled(s.installing)
                            .buttonStyle(.borderedProminent).tint(Theme.blue).controlSize(.small)
                        if s.installing { ProgressView().controlSize(.small) }
                    }
                }
                if let n = s.installNote {
                    Text(n).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(22)
        .frame(width: 440)
        .foregroundStyle(.white)
        .background(SettingsBackground())
        .environment(\.layoutDirection, .rightToLeft)
        .environment(\.colorScheme, .dark)
    }

    var qualityHint: String {
        switch s.quality {
        case .small: "ملفات أصغر بكتير، والجودة بتنزل شوي"
        case .balanced: "الأفضل لأغلب الشغل"
        case .best: "أقرب شي للأصل، والملفات أكبر"
        }
    }

    func section<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
            VStack(alignment: .leading, spacing: 8) { c() }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.06)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.rim, lineWidth: 0.6))
        }
    }

    func toggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) { Text(title).font(.system(size: 12.5)) }
            .toggleStyle(.switch).controlSize(.small)
    }

    func tool(_ name: String, _ ok: Bool, _ adds: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle")
                .foregroundStyle(ok ? Theme.mint : .white.opacity(0.4))
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.system(size: 12, weight: .semibold, design: .monospaced))
                Text(adds).font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsBackground: View {
    var body: some View {
        Color(red: 0.075, green: 0.075, blue: 0.085).ignoresSafeArea()
    }
}
