import AppKit
import AVFoundation
import SwiftUI
import Observation
import QuickLookThumbnailing
import UniformTypeIdentifiers

@MainActor
@Observable
final class AppModel {
    /// Dev snapshots render offscreen, where AppKit-backed views can't draw.
    static var snapshotting = false
    enum Status: Hashable {
        case idle
        case working(String)
        case done(String)
        case failed(String)
    }

    var files: [URL] = []
    /// Everything that was dropped, folders included (actions can use those).
    var allDropped: [URL] = []
    var kind: FileKind = .image
    var mode: WheelMode = .formats {
        didSet { if mode != oldValue { targets = Catalog.items(for: kind, mode: mode); hovered = nil } }
    }
    var targets: [Target] = Catalog.items(for: .image, mode: .formats)
    var thumbnail: NSImage?
    var results: [URL] = []
    var resultThumbnail: NSImage?
    var status: Status = .idle
    var hovered: Int? {
        didSet {
            // A soft trackpad tick every time the pointer crosses into a new slice.
            if hovered != oldValue, hovered != nil {
                // While a file is being dragged the finger is pressing the trackpad down,
                // which dulls feedback — so drags get a firmer pattern than plain hovering.
                if dropTargeted { Haptics.dragTick() } else { Haptics.tick() }
            }
        }
    }
    var dropTargeted = false
    var didDrop = false
    /// True for the model behind the Finder floating wheel.
    var isFloating = false
    /// 0…1 while a job reports progress; nil when unknown.
    var progress: Double?
    /// Compact progress card for long jobs.
    var showJobCard = false
    @ObservationIgnored var job: Task<Void, Never>?

    func cancelJob() {
        job?.cancel()
    }
    /// Wheel is fanned open (drives the bloom-in / collapse animation).
    var bloomed = false
    /// Slice currently converting — stays lit while the job runs.
    var activeIndex: Int?
    /// Bumped on every successful job to fire the success animation.
    var successTick = 0

    var isWorking: Bool { if case .working = status { true } else { false } }

    var sizeText: String {
        let total = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file)
    }

    var nameText: String {
        guard let first = files.first else { return "" }
        // Left-to-right isolate so "سياق.png" doesn't flip to "png.سياق", matching the Finder.
        return files.count == 1 ? "\u{2066}\(first.lastPathComponent)\u{2069}" : "\(files.count) ملفات"
    }

    // MARK: - Loading

    func load(_ urls: [URL]) {
        let usable = urls.filter { !$0.hasDirectoryPath }
        guard let first = usable.first ?? urls.first else { return }
        let k = usable.isEmpty ? FileKind.unknown : FileKind.detect(first)
        allDropped = urls
        files = usable.isEmpty ? urls : usable.filter { FileKind.detect($0) == k }
        kind = k
        targets = Catalog.items(for: k, mode: mode)
        results = []
        resultThumbnail = nil
        status = .idle
        thumbnail = NSWorkspace.shared.icon(forFile: first.path)
        Task { thumbnail = await Self.thumb(first) ?? thumbnail }
    }

    func clear() {
        files = []; allDropped = []; results = []; thumbnail = nil; resultThumbnail = nil
        kind = .image; targets = Catalog.items(for: .image, mode: mode); status = .idle
    }

    func openPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK { load(panel.urls) }
    }

    /// Dropped onto the wheel. If it landed on a slice that fits, convert straight away.
    func handleDrop(_ urls: [URL], on index: Int?) {
        let previousLabels = targets.map(\.label)
        load(urls)
        guard let index, index < previousLabels.count else { return }
        let label = previousLabels[index]
        if let match = targets.first(where: { $0.label == label }) { convert(to: match) }
    }

    // MARK: - Converting

    func convert(to target: Target) {
        guard !files.isEmpty, !isWorking else {
            if files.isEmpty { openPanel() }
            return
        }
        if target.isEditor { openEditor(target); return }
        let verb = target.isFileAction ? "" : (mode == .tools ? "جاري \(target.label)…" : "جاري التحويل إلى \(target.label)…")
        withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) {
            activeIndex = targets.firstIndex(of: target)
            status = .working(verb)
        }
        if target.isFileAction { runAction(target); return }
        let inputs = files
        let currentMode = mode
        progress = nil
        showJobCard = false
        job = Task {
            defer {
                withAnimation(.spring(response: 0.5, dampingFraction: 0.8)) { activeIndex = nil; showJobCard = false }
                progress = nil
                job = nil
            }
            // Long jobs get a compact progress card (the Finder wheel folds into it).
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.2))
                guard let self, self.isWorking else { return }
                withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) { self.showJobCard = true }
            }
            var outputs: [URL] = []
            var errors: [String] = []
            var notice: String?
            var cancelled = false
            let units = target.isBatch ? 1 : inputs.count
            let groups: [[URL]] = target.isBatch ? [inputs] : inputs.map { [$0] }
            for (i, group) in groups.enumerated() {
                if Task.isCancelled { cancelled = true; break }
                let base = Double(i), n = Double(units)
                let report: @Sendable (Double) -> Void = { p in
                    Task { @MainActor [weak self] in self?.progress = (base + p) / n }
                }
                await MainActor.run { progress = base / n }
                do {
                    try await Job.$report.withValue(report) {
                        if case .formats = currentMode {
                            outputs += try await Converter.convert(group[0], with: target)
                        } else {
                            outputs += try await FileTools.run(group, target)
                        }
                    }
                } catch let n as Notice { notice = n.text; outputs += n.files }
                catch is CancellationError { cancelled = true; break }
                catch { errors.append(error.localizedDescription) }
            }
            if cancelled {
                withAnimation { status = .failed(outputs.isEmpty ? "انلغى" : "انلغى — خلص \(outputs.count)") }
                Self.sound("Funk")
                if !outputs.isEmpty { results = outputs; resultThumbnail = await Self.thumb(outputs[0]) }
                return
            }
            if outputs.isEmpty, errors.isEmpty, let notice {
                withAnimation(.spring(response: 0.45, dampingFraction: 0.6)) {
                    status = .done(notice); successTick += 1
                }
                Self.sound("Pop")
                return
            }
            let size = outputs.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            // More than one output (PDF pages, batch jobs…) → tidy them into one folder.
            var what = outputs.first?.lastPathComponent ?? ""
            if outputs.count > 1, let src = inputs.first {
                let name = inputs.count == 1
                    ? "\(src.deletingPathExtension().lastPathComponent) (\(target.label))"
                    : "ملفات محوّلة (\(target.label))"
                if let folder = Self.gather(outputs, into: name, in: outputs[0].deletingLastPathComponent()) {
                    outputs = folder.files
                    results = [folder.url]
                    what = "\(outputs.count) ملفات ← 📁 \(folder.url.lastPathComponent)"
                } else {
                    results = outputs
                    what = "\(outputs.count) ملفات"
                }
            } else {
                results = outputs
            }
            if let first = outputs.first {
                resultThumbnail = await Self.thumb(first) ?? NSWorkspace.shared.icon(forFile: first.path)
                let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
                if let notice { what = notice }
                withAnimation(.spring(response: 0.45, dampingFraction: 0.6)) {
                    status = errors.isEmpty ? .done("\(what) · \(sizeStr)") : .failed("تحوّل \(outputs.count)، وفشل \(errors.count): \(errors[0])")
                    successTick += 1
                }
                Self.sound("Pop")
                Haptics.bump()
                Recents.add(results)
                if Prefs.revealAfter { revealResults() }
            } else {
                withAnimation { status = .failed(errors.first ?? "صار خطأ") }
                Self.sound("Funk")
            }
        }
    }

    // MARK: - Editors

    func openEditor(_ target: Target) {
        guard let src = files.first else { return }
        let floating = isFloating
        switch target.action {
        case .imgCrop:
            do {
                let cm = try CropModel(url: src, others: Array(files.dropFirst()))
                let aspect = cm.imageAspect
                let w: CGFloat = 760, h = min(max((w - 40) / aspect + 110, 420), 760)
                _ = EditorWindow.show(title: "قص الصورة", size: NSSize(width: w, height: h), hideMain: floating) { close in
                    CropView(m: cm) { urls in
                        close()
                        if let urls { self.editorFinished(urls, floating: floating, folderLabel: "مقصوصة") }
                    }
                }
            } catch {
                withAnimation { status = .failed(error.localizedDescription) }
            }
        case .mediaTrim:
            _ = EditorWindow.show(title: "قص", size: NSSize(width: 760, height: 470), hideMain: floating) { close in
                TrimView(url: src) { range in
                    close()
                    guard let range else { return }
                    self.runTrim(src, range: range, floating: floating)
                }
            }
        case .pdfOrganize:
            do {
                let om = try PageOrganizerModel(url: src)
                _ = EditorWindow.show(title: "ترتيب الصفحات", size: NSSize(width: 720, height: 600), hideMain: floating) { close in
                    PageOrganizerView(m: om) { url in
                        close()
                        if let url { self.editorFinished([url], floating: floating) }
                    }
                }
            } catch {
                withAnimation { status = .failed(error.localizedDescription) }
            }
        case .targetSize:
            let pick = SizePickerModel(files: files)
            let inputs = files
            _ = EditorWindow.show(title: "ضغط لحجم", size: NSSize(width: 380, height: 340), hideMain: floating) { close in
                SizePickerView(m: pick) { bytes in
                    close()
                    guard let bytes else { return }
                    self.runCustom("جاري الضغط لـ \(SizeTarget.label(bytes))…", inputs: inputs, floating: floating,
                                   folderLabel: "≤\(SizeTarget.label(bytes))") { try await SizeTarget.compress($0, to: bytes) }
                }
            }
        default: break
        }
    }

    private func runTrim(_ src: URL, range: CMTimeRange, floating: Bool) {
        runCustom("جاري القص…", inputs: [src], floating: floating) { try await Trimmer.export($0, range: range) }
    }

    /// Runs a per-file job from an editor window, with progress, cancel and the usual finish.
    func runCustom(_ title: String, inputs: [URL], floating: Bool, folderLabel: String = "",
                   _ work: @escaping (URL) async throws -> URL) {
        withAnimation { status = .working(title) }
        progress = 0
        job = Task {
            defer { progress = nil; job = nil }
            var outs: [URL] = [], errors: [String] = []
            var notice: String?
            for (i, u) in inputs.enumerated() {
                let base = Double(i), n = Double(inputs.count)
                let report: @Sendable (Double) -> Void = { p in Task { @MainActor [weak self] in self?.progress = (base + p) / n } }
                do {
                    outs.append(try await Job.$report.withValue(report) { try await work(u) })
                } catch let x as Notice {
                    notice = x.text; outs += x.files
                } catch is CancellationError {
                    withAnimation { status = .failed(outs.isEmpty ? "انلغى" : "انلغى — خلص \(outs.count)") }
                    return
                } catch {
                    errors.append(error.localizedDescription)
                }
            }
            if outs.isEmpty {
                withAnimation { status = .failed(errors.first ?? "صار خطأ") }
                Self.sound("Funk")
                return
            }
            editorFinished(outs, floating: floating, folderLabel: folderLabel, notice: notice,
                           failures: errors.count)
        }
    }

    private func editorFinished(_ outs: [URL], floating: Bool, folderLabel: String = "", notice: String? = nil,
                                failures: Int = 0) {
        var outs = outs
        var shown = outs
        if outs.count > 1, let first = outs.first,
           let folder = Self.gather(outs, into: "\(first.deletingPathExtension().lastPathComponent) (\(folderLabel.isEmpty ? "دوّار" : folderLabel))",
                                    in: first.deletingLastPathComponent()) {
            outs = folder.files
            shown = [folder.url]
        }
        results = shown
        Recents.add(shown)
        Task {
            resultThumbnail = await Self.thumb(outs[0]) ?? NSWorkspace.shared.icon(forFile: outs[0].path)
            let size = outs.reduce(0) { $0 + Converter.fileSize($1) }
            let what = notice ?? (outs.count == 1 ? outs[0].lastPathComponent : "\(outs.count) ملفات ← 📁 \(shown[0].lastPathComponent)")
            withAnimation(.spring(response: 0.45, dampingFraction: 0.6)) {
                status = failures > 0 ? .failed("خلص \(outs.count)، وفشل \(failures)")
                    : .done("\(what) · \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))")
                successTick += 1
            }
            Self.sound("Pop")
            Haptics.bump()
            // From the Finder wheel there's no window to show the result in → reveal it.
            if floating || Prefs.revealAfter { NSWorkspace.shared.activateFileViewerSelecting(shown) }
        }
    }

    func runAction(_ target: Target) {
        let inputs = allDropped.isEmpty ? files : allDropped
        Task {
            defer { withAnimation(.spring(response: 0.5, dampingFraction: 0.8)) { activeIndex = nil } }
            do {
                let (msg, outs) = try await FileActions.run(inputs, target, floating: isFloating)
                if !outs.isEmpty {
                    results = outs
                    if target.action == .zip { Recents.add(outs) }
                    resultThumbnail = await Self.thumb(outs[0]) ?? NSWorkspace.shared.icon(forFile: outs[0].path)
                }
                withAnimation(.spring(response: 0.45, dampingFraction: 0.6)) { status = .done(msg); successTick += 1 }
                Self.sound("Pop")
            } catch let n as Notice {
                withAnimation { status = .idle }
                _ = n
            } catch {
                withAnimation { status = .failed(error.localizedDescription) }
                Self.sound("Funk")
            }
        }
    }

    /// Moves files into a new (uniquely named) folder. Returns the folder and the files' new URLs.
    static func gather(_ files: [URL], into name: String, in dir: URL) -> (url: URL, files: [URL])? {
        let fm = FileManager.default
        var folder = dir.appendingPathComponent(name, isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: folder.path) {
            folder = dir.appendingPathComponent("\(name) \(n)", isDirectory: true); n += 1
        }
        do { try fm.createDirectory(at: folder, withIntermediateDirectories: false) } catch { return nil }
        var moved: [URL] = []
        for f in files {
            var dest = folder.appendingPathComponent(f.lastPathComponent)
            var k = 2
            while fm.fileExists(atPath: dest.path) {
                dest = folder.appendingPathComponent("\(f.deletingPathExtension().lastPathComponent) \(k)")
                    .appendingPathExtension(f.pathExtension); k += 1
            }
            if (try? fm.moveItem(at: f, to: dest)) != nil { moved.append(dest) } else { moved.append(f) }
        }
        return (folder, moved)
    }

    static func sound(_ name: String) {
        guard Prefs.sounds else { return }
        NSSound(named: name)?.play()
    }

    func revealResults() {
        guard !results.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(results)
    }

    static func thumb(_ url: URL) async -> NSImage? {
        let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 160, height: 160),
                                               scale: 2, representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req).nsImage
    }
}
