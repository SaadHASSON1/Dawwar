import AppKit
import AVFoundation
import AVKit
import SwiftUI

/// Hosts an editor in its own dark-glass window.
@MainActor
final class EditorWindow: NSObject, NSWindowDelegate {
    private static var open: [EditorWindow] = []
    let window: NSWindow
    private var onClose: (() -> Void)?

    static func show<V: View>(title: String, size: NSSize, hideMain: Bool, onClose: (() -> Void)? = nil,
                              @ViewBuilder content: (_ close: @escaping () -> Void) -> V) -> EditorWindow {
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                         styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        let ed = EditorWindow(window: w)
        ed.onClose = onClose
        w.title = title
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.appearance = NSAppearance(named: .darkAqua)
        w.backgroundColor = NSColor(red: 0.075, green: 0.075, blue: 0.085, alpha: 1)
        w.delegate = ed
        w.contentView = NSHostingView(rootView: content({ [weak ed] in ed?.window.close() }))
        w.center()
        if hideMain { MainWindow.shared.hide() }
        open.append(ed)
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        // Gentle pop-in
        w.alphaValue = 0
        NSAnimationContext.runAnimationGroup { $0.duration = 0.2; w.animator().alphaValue = 1 }
        return ed
    }

    private init(window: NSWindow) { self.window = window }

    func windowWillClose(_ notification: Notification) {
        onClose?()
        onClose = nil
        Self.open.removeAll { $0 === self }
    }
}

// MARK: - Crop

enum CropAspect: String, CaseIterable {
    case free, square, fourThree, threeTwo, sixteenNine, nineSixteen
    var title: String {
        switch self {
        case .free: "حر"; case .square: "1:1"; case .fourThree: "4:3"
        case .threeTwo: "3:2"; case .sixteenNine: "16:9"; case .nineSixteen: "9:16"
        }
    }
    var ratio: CGFloat? {
        switch self {
        case .free: nil; case .square: 1; case .fourThree: 4 / 3
        case .threeTwo: 3 / 2; case .sixteenNine: 16 / 9; case .nineSixteen: 9 / 16
        }
    }
}

@MainActor
@Observable
final class CropModel {
    let url: URL
    /// More images that get the same crop.
    let others: [URL]
    let image: CGImage
    let props: [CFString: Any]
    /// Crop rectangle in normalised image coordinates (0…1, origin top-left).
    var rect = CGRect(x: 0.08, y: 0.08, width: 0.84, height: 0.84)
    var aspect: CropAspect = .free { didSet { applyAspect() } }
    @ObservationIgnored var dragStart: CGRect?
    var saving = false
    var error: String?

    init(url: URL, others: [URL] = []) throws {
        self.url = url
        self.others = others
        (image, props) = try Converter.loadImage(url)
    }

    var imageAspect: CGFloat { CGFloat(image.width) / CGFloat(image.height) }
    var pixelSize: (Int, Int) { (Int(rect.width * CGFloat(image.width)), Int(rect.height * CGFloat(image.height))) }

    func applyAspect() {
        guard let r = aspect.ratio else { return }
        // ratio in pixels → ratio in normalised space
        let n = r / imageAspect
        var w = rect.width, h = w / n
        if h > 1 { h = 1; w = h * n }
        if w > 1 { w = 1; h = w / n }
        let cx = rect.midX, cy = rect.midY
        rect = clamp(CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h))
    }

    func clamp(_ r: CGRect) -> CGRect {
        var r = r
        r.size.width = min(max(r.width, 0.03), 1)
        r.size.height = min(max(r.height, 0.03), 1)
        r.origin.x = min(max(r.minX, 0), 1 - r.width)
        r.origin.y = min(max(r.minY, 0), 1 - r.height)
        return r
    }

    /// Corner index 0 TL, 1 TR, 2 BL, 3 BR; `d` is the normalised drag translation.
    func dragCorner(_ c: Int, by d: CGSize) {
        guard let s = dragStart else { return }
        var minX = s.minX, minY = s.minY, maxX = s.maxX, maxY = s.maxY
        if c == 0 || c == 2 { minX += d.width } else { maxX += d.width }
        if c == 0 || c == 1 { minY += d.height } else { maxY += d.height }
        minX = max(0, minX); minY = max(0, minY); maxX = min(1, maxX); maxY = min(1, maxY)
        var r = CGRect(x: min(minX, maxX - 0.03), y: min(minY, maxY - 0.03),
                       width: max(maxX - minX, 0.03), height: max(maxY - minY, 0.03))
        if let ratio = aspect.ratio {
            let n = ratio / imageAspect
            r.size.height = r.width / n
            if c == 0 || c == 1 { r.origin.y = s.maxY - r.height }
            if r.minY < 0 || r.maxY > 1 {
                r.size.height = c == 0 || c == 1 ? s.maxY : 1 - s.minY
                r.size.width = r.height * n
                if c == 0 || c == 2 { r.origin.x = s.maxX - r.width }
                if c == 0 || c == 1 { r.origin.y = s.maxY - r.height }
            }
        }
        rect = clamp(r)
    }

    func move(by d: CGSize) {
        guard let s = dragStart else { return }
        rect = clamp(s.offsetBy(dx: d.width, dy: d.height))
    }

    /// Crops the shown image, then applies the same (proportional) box to every other selected image.
    func save() -> [URL]? {
        var outs: [URL] = []
        for (i, u) in ([url] + others).enumerated() {
            do {
                let (img, p) = i == 0 ? (image, props) : try Converter.loadImage(u)
                let px = CGRect(x: rect.minX * CGFloat(img.width), y: rect.minY * CGFloat(img.height),
                                width: rect.width * CGFloat(img.width), height: rect.height * CGFloat(img.height)).integral
                guard let cropped = img.cropping(to: px) else { continue }
                let (uti, ext) = FileTools.sourceUTI(u)
                let out = Converter.outputURL(for: u, ext: ext, suffix: " (مقصوصة)")
                try Converter.write(cropped, props: p, uti: uti, to: out, quality: Prefs.quality.convertQuality)
                outs.append(out)
            } catch {
                self.error = error.localizedDescription
            }
        }
        return outs.isEmpty ? nil : outs
    }
}

struct CropView: View {
    @Bindable var m: CropModel
    let done: ([URL]?) -> Void

    var body: some View {
        VStack(spacing: 14) {
            GeometryReader { geo in
                let fit = fitSize(in: geo.size)
                let origin = CGPoint(x: (geo.size.width - fit.width) / 2, y: (geo.size.height - fit.height) / 2)
                let r = CGRect(x: origin.x + m.rect.minX * fit.width, y: origin.y + m.rect.minY * fit.height,
                               width: m.rect.width * fit.width, height: m.rect.height * fit.height)
                ZStack(alignment: .topLeading) {
                    Image(decorative: m.image, scale: 1).resizable()
                        .frame(width: fit.width, height: fit.height)
                        .offset(x: origin.x, y: origin.y)

                    // Dim everything outside the crop
                    // Dim everything outside the crop: four bands around it.
                    Path { p in
                        let img = CGRect(origin: origin, size: fit)
                        p.addRect(CGRect(x: img.minX, y: img.minY, width: img.width, height: r.minY - img.minY))
                        p.addRect(CGRect(x: img.minX, y: r.maxY, width: img.width, height: img.maxY - r.maxY))
                        p.addRect(CGRect(x: img.minX, y: r.minY, width: r.minX - img.minX, height: r.height))
                        p.addRect(CGRect(x: r.maxX, y: r.minY, width: img.maxX - r.maxX, height: r.height))
                    }
                    .fill(Color.black.opacity(0.6))
                    .allowsHitTesting(false)

                    // Thirds grid + frame
                    Path { p in
                        for i in 1...2 {
                            let x = r.minX + r.width * CGFloat(i) / 3, y = r.minY + r.height * CGFloat(i) / 3
                            p.move(to: CGPoint(x: x, y: r.minY)); p.addLine(to: CGPoint(x: x, y: r.maxY))
                            p.move(to: CGPoint(x: r.minX, y: y)); p.addLine(to: CGPoint(x: r.maxX, y: y))
                        }
                    }
                    .stroke(.white.opacity(0.35), lineWidth: 0.7)
                    Rectangle()
                        .strokeBorder(Theme.teal, lineWidth: 2)
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                        .contentShape(Rectangle())
                        .gesture(DragGesture()
                            .onChanged { v in
                                if m.dragStart == nil { m.dragStart = m.rect }
                                m.move(by: CGSize(width: v.translation.width / fit.width, height: v.translation.height / fit.height))
                            }
                            .onEnded { _ in m.dragStart = nil })

                    ForEach(0..<4, id: \.self) { c in
                        let pt = CGPoint(x: c % 2 == 0 ? r.minX : r.maxX, y: c < 2 ? r.minY : r.maxY)
                        Circle().fill(.white)
                            .overlay(Circle().strokeBorder(Theme.cyan, lineWidth: 2))
                            .frame(width: 16, height: 16)
                            .shadow(color: .black.opacity(0.4), radius: 3)
                            .position(pt)
                            .gesture(DragGesture()
                                .onChanged { v in
                                    if m.dragStart == nil { m.dragStart = m.rect }
                                    m.dragCorner(c, by: CGSize(width: v.translation.width / fit.width, height: v.translation.height / fit.height))
                                }
                                .onEnded { _ in m.dragStart = nil })
                    }
                }
            }
            .padding(.top, 26)

            HStack(spacing: 10) {
                Picker("", selection: $m.aspect) {
                    ForEach(CropAspect.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 300)
                if !m.others.isEmpty {
                    Label("نفس القص على \(m.others.count + 1) صور", systemImage: "square.stack.3d.up")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.teal)
                }
                Text("\(m.pixelSize.0) × \(m.pixelSize.1)")
                    .font(.system(size: 11, weight: .medium, design: .rounded)).monospacedDigit()
                    .foregroundStyle(.white.opacity(0.6))
                Spacer()
                if let e = m.error { Text(e).font(.system(size: 11)).foregroundStyle(Theme.rose) }
                Button("إلغاء") { done(nil) }.keyboardShortcut(.cancelAction)
                Button(m.others.isEmpty ? "قص واحفظ" : "قص الكل (\(m.others.count + 1))") { if let u = m.save() { done(u) } }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent).tint(Theme.violet)
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        .padding(18)
        .background(SettingsBackground())
        .environment(\.colorScheme, .dark)
    }

    func fitSize(in box: CGSize) -> CGSize {
        let a = m.imageAspect
        return box.width / box.height > a ? CGSize(width: box.height * a, height: box.height)
                                          : CGSize(width: box.width, height: box.width / a)
    }
}

// MARK: - Trim (video & audio) — uses AVKit's built-in QuickTime-style trimmer

struct TrimView: NSViewRepresentable {
    let url: URL
    let done: (CMTimeRange?) -> Void

    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .inline
        v.showsFullScreenToggleButton = false
        let item = AVPlayerItem(url: url)
        v.player = AVPlayer(playerItem: item)
        // beginTrimming needs the item ready
        Task { @MainActor in
            for _ in 0..<50 where item.status != .readyToPlay { try? await Task.sleep(for: .milliseconds(100)) }
            guard v.canBeginTrimming else { done(nil); return }
            v.beginTrimming { result in
                guard result == .okButton else { done(nil); return }
                let start = item.reversePlaybackEndTime.isValid ? item.reversePlaybackEndTime : .zero
                let end = item.forwardPlaybackEndTime.isValid ? item.forwardPlaybackEndTime : item.duration
                done(CMTimeRange(start: start, end: end))
            }
        }
        return v
    }

    func updateNSView(_ v: AVPlayerView, context: Context) {}
}

enum Trimmer {
    static func export(_ src: URL, range: CMTimeRange) async throws -> URL {
        let asset = AVURLAsset(url: src)
        let hasVideo = !(try await asset.loadTracks(withMediaType: .video)).isEmpty
        let ext = hasVideo ? (src.pathExtension.lowercased() == "mov" ? "mov" : "mp4") : "m4a"
        let type: AVFileType = hasVideo ? (ext == "mov" ? .mov : .mp4) : .m4a
        let presets = hasVideo ? [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality]
                               : [AVAssetExportPresetAppleM4A]
        var lastError: Error = ConvertError("فشل القص")
        for preset in presets {
            guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { continue }
            session.timeRange = range
            let out = Converter.outputURL(for: src, ext: ext, suffix: " (مقصوص)")
            do {
                try await Converter.exportTracked(session, to: out, as: type)
                return out
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        throw lastError
    }
}
