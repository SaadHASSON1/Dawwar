import AppKit
import AVFoundation
import ImageIO
import PDFKit
import Quartz
import SwiftUI

/// "Compress to size": make a file fit under a limit (email, WhatsApp, university portals…).
enum SizeTarget {

    static func label(_ bytes: Int) -> String {
        let mb = Double(bytes) / 1_000_000
        return mb >= 1 ? (mb == mb.rounded() ? "\(Int(mb))MB" : String(format: "%.1fMB", mb)) : "\(Int(mb * 1000))KB"
    }

    static func compress(_ src: URL, to bytes: Int) async throws -> URL {
        if Converter.fileSize(src) <= bytes { throw ConvertError("الملف أصلاً أصغر من \(label(bytes))") }
        let suffix = " (≤\(label(bytes)))"
        switch FileKind.detect(src) {
        case .image: return try image(src, bytes, suffix)
        case .video: return try await video(src, bytes, suffix)
        case .audio: return try await audio(src, bytes, suffix)
        case .pdf: return try pdf(src, bytes, suffix)
        default: throw ConvertError("هالنوع من الملفات ما بينضغط لحجم")
        }
    }

    // MARK: Image — binary-search the quality, then step the size down until it fits

    static func image(_ src: URL, _ bytes: Int, _ suffix: String) throws -> URL {
        let (full, props) = try Converter.loadImage(src)
        let heic = ["heic", "heif"].contains(src.pathExtension.lowercased())
        let uti = heic ? "public.heic" : "public.jpeg"
        let longEdge = max(full.width, full.height)
        let scales: [Double] = [1, 0.85, 0.7, 0.55, 0.42, 0.32, 0.24, 0.16, 0.1]
        for (n, scale) in scales.enumerated() {
            try Job.checkCancelled()
            Job.progress(Double(n) / Double(scales.count))
            let img = scale == 1 ? full : try Converter.loadImage(src, maxPixel: max(64, Int(Double(longEdge) * scale))).0
            var lo = 0.05, hi = 0.95, best: Data?
            for _ in 0..<7 {
                let q = (lo + hi) / 2
                let d = try encode(img, uti: uti, quality: q)
                if d.count <= bytes { best = d; lo = q } else { hi = q }
            }
            if best == nil, let d = try? encode(img, uti: uti, quality: 0.05), d.count <= bytes { best = d }
            if let best {
                let out = Converter.outputURL(for: src, ext: heic ? "heic" : "jpg", suffix: suffix)
                try best.write(to: out)
                _ = props
                return out
            }
        }
        throw ConvertError("ما قدرت صغّرها لـ \(label(bytes)) بدون ما تخرب كتير")
    }

    static func encode(_ img: CGImage, uti: String, quality: Double) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, uti as CFString, 1, nil) else { throw ConvertError("فشل الترميز") }
        let flat = uti == "public.jpeg" ? Converter.flattened(img) : img
        CGImageDestinationAddImage(dest, flat, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ConvertError("فشل الترميز") }
        return data as Data
    }

    // MARK: Video — pick a bitrate from the size budget, retry once a bit lower if it overshoots

    static func video(_ src: URL, _ bytes: Int, _ suffix: String) async throws -> URL {
        let asset = AVURLAsset(url: src)
        let ffmpegOnly = FileKind.ffmpegVideoExts.contains(src.pathExtension.lowercased())
        let duration = ffmpegOnly ? try await ffprobeDuration(src) : try await asset.load(.duration).seconds
        guard duration > 0.1 else { throw ConvertError("ما قدرت اعرف طول الفيديو") }
        let hasAudio = ffmpegOnly ? true : !(try await asset.loadTracks(withMediaType: .audio)).isEmpty
        let audioBits = hasAudio ? (bytes < 8_000_000 ? 64_000 : 96_000) : 0
        var videoBits = Double(bytes) * 8 * 0.93 / duration - Double(audioBits)
        if videoBits < 120_000 { throw ConvertError("\(label(bytes)) صغير كتير لفيديو طولو \(Int(duration)) ثانية") }

        for attempt in 0..<3 {
            let edge: CGFloat = videoBits >= 4_000_000 ? 1920 : videoBits >= 1_800_000 ? 1280 : videoBits >= 800_000 ? 960 : 640
            let out: URL
            if ffmpegOnly {
                out = try await Converter.runFFmpeg(src, ext: "mp4", args: [
                    "-vf", "scale='min(\(Int(edge)),iw)':-2", "-c:v", "hevc_videotoolbox", "-b:v", "\(Int(videoBits))",
                    "-maxrate", "\(Int(videoBits * 1.1))", "-tag:v", "hvc1", "-c:a", "aac", "-b:a", "\(max(audioBits, 32_000))",
                ], suffix: suffix)
            } else {
                out = try await Converter.compressVideoReencode(src, bitrate: videoBits, maxEdge: edge,
                                                                audioBitrate: audioBits > 0 ? audioBits : nil,
                                                                suffix: suffix, requireSmaller: false)
            }
            let got = Converter.fileSize(out)
            if got <= bytes { return out }
            try? FileManager.default.removeItem(at: out)
            guard attempt < 2 else { break }
            videoBits *= Double(bytes) / Double(got) * 0.92     // overshot → scale the budget down
        }
        throw ConvertError("ما قدرت اوصلو لـ \(label(bytes)). جرّب حجم أكبر شوي")
    }

    static func ffprobeDuration(_ src: URL) async throws -> Double {
        guard let ffprobe = Tools.find("ffprobe") else { throw ConvertError("بدها ffmpeg") }
        let out = try await Converter.run(ffprobe, ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", src.path])
        return Double(out.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    // MARK: Audio — constant AAC bitrate from the budget

    static func audio(_ src: URL, _ bytes: Int, _ suffix: String) async throws -> URL {
        let duration: Double
        if let f = try? AVAudioFile(forReading: src) {
            duration = Double(f.length) / f.fileFormat.sampleRate
        } else {
            duration = try await ffprobeDuration(src)
        }
        guard duration > 0.1 else { throw ConvertError("ما قدرت اعرف طول الصوت") }
        let target = Double(bytes) * 8 * 0.95 / duration
        let rates = [320, 256, 192, 160, 128, 112, 96, 80, 64, 48, 40, 32, 24, 16].map { $0 * 1000 }
        let candidates = rates.filter { Double($0) <= target }
        if candidates.isEmpty { throw ConvertError("\(label(bytes)) صغير كتير لصوت طولو \(Int(duration)) ثانية") }
        let out = Converter.outputURL(for: src, ext: "m4a", suffix: suffix)
        for r in candidates {
            try Job.checkCancelled()
            do {
                if let ffmpeg = Tools.ffmpeg {
                    try await Converter.run(ffmpeg, ["-y", "-loglevel", "error", "-i", src.path, "-vn", "-c:a", "aac", "-b:a", "\(r)", out.path])
                } else {
                    try await Converter.run("/usr/bin/afconvert", ["-f", "m4af", "-d", "aac", "-b", "\(r)", src.path, out.path])
                }
                if Converter.fileSize(out) <= bytes { return out }
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: out); throw CancellationError()
            } catch {}
            try? FileManager.default.removeItem(at: out)
        }
        throw ConvertError("ما قدرت اوصلو لـ \(label(bytes))")
    }

    // MARK: PDF — keep text if that's enough, otherwise rasterise smaller and smaller

    static func pdf(_ src: URL, _ bytes: Int, _ suffix: String) throws -> URL {
        guard let doc = PDFDocument(url: src), doc.pageCount > 0 else { throw ConvertError("ما قدرت افتح الـ PDF") }
        let out = Converter.outputURL(for: src, ext: "pdf", suffix: suffix)
        // Text-keeping steps first: squeeze the images harder and harder.
        let steps: [(Double, Int)] = [(0.7, 2400), (0.6, 1800), (0.5, 1400), (0.42, 1100), (0.34, 850), (0.26, 650), (0.2, 480), (0.15, 360)]
        for (n, (q, px)) in steps.enumerated() {
            try Job.checkCancelled()
            Job.progress(Double(n) / Double(steps.count + 6))
            if Converter.quartzCompress(doc, to: out, quality: q, maxPixel: px), Converter.fileSize(out) <= bytes { return out }
            try? FileManager.default.removeItem(at: out)
        }
        for (dpi, q) in [(150.0, 0.6), (120, 0.5), (100, 0.42), (85, 0.35), (72, 0.28), (60, 0.22)] {
            try Job.checkCancelled()
            try Converter.rasterizePDF(doc, to: out, dpi: dpi, quality: q)
            if Converter.fileSize(out) <= bytes {
                throw Notice(text: "صار \(label(Converter.fileSize(out))) — بس لوصلو لهالحجم صارت الصفحات صور (النص ما بينحدد)", files: [out])
            }
            try? FileManager.default.removeItem(at: out)
        }
        throw ConvertError("ما قدرت اوصلو لـ \(label(bytes))")
    }
}

// MARK: - Picker window

@MainActor
@Observable
final class SizePickerModel {
    let files: [URL]
    var customMB = ""
    init(files: [URL]) { self.files = files }
    var currentBytes: Int { files.map(Converter.fileSize).max() ?? 0 }
}

struct SizePickerView: View {
    @Bindable var m: SizePickerModel
    let done: (Int?) -> Void

    let presets: [(String, Int)] = [("500KB", 500_000), ("1MB", 1_000_000), ("2MB", 2_000_000), ("5MB", 5_000_000),
                                    ("10MB", 10_000_000), ("16MB", 16_000_000), ("25MB", 25_000_000), ("50MB", 50_000_000)]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("ضغط لحجم محدد").font(.system(size: 16, weight: .bold, design: .rounded))
                Text("\(m.files.count == 1 ? m.files[0].lastPathComponent : "\(m.files.count) ملفات") · هلأ \(SizeTarget.label(m.currentBytes))")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1).truncationMode(.middle)
            }
            Text("بدك ياه أصغر من:").font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.75))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(presets, id: \.0) { title, bytes in
                    let usable = bytes < m.currentBytes
                    Button { done(bytes) } label: {
                        Text(title).font(.system(size: 13, weight: .semibold, design: .rounded))
                            .frame(maxWidth: .infinity).padding(.vertical, 9)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(usable ? Theme.teal.opacity(0.22) : .white.opacity(0.05)))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(usable ? Theme.teal.opacity(0.6) : .clear, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(!usable)
                    .opacity(usable ? 1 : 0.35)
                }
            }
            HStack(spacing: 8) {
                TextField("حجم تاني", text: $m.customMB)
                    .textFieldStyle(.roundedBorder).frame(width: 90)
                    .onSubmit(submitCustom)
                Text("MB").foregroundStyle(.white.opacity(0.6))
                Spacer()
                Button("إلغاء") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("اضغط") { submitCustom() }
                    .buttonStyle(.borderedProminent).tint(Theme.teal)
                    .disabled(Double(m.customMB.replacingOccurrences(of: ",", with: ".")) == nil)
            }
            .environment(\.layoutDirection, .leftToRight)
            Text("الصور والفيديو بتنزل جودتها شوي لتوصل للحجم. الـ PDF بيحاول يحافظ على النص أول.")
                .font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.45))
        }
        .padding(20)
        .padding(.top, 14)
        .frame(width: 380)
        .foregroundStyle(.white)
        .background(SettingsBackground())
        .environment(\.layoutDirection, .rightToLeft)
        .environment(\.colorScheme, .dark)
    }

    func submitCustom() {
        guard let mb = Double(m.customMB.replacingOccurrences(of: ",", with: ".")), mb > 0 else { return }
        done(Int(mb * 1_000_000))
    }
}
