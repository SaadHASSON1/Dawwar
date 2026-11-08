import AppKit
import AVFoundation
import CoreImage
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

/// A tool that finished with a message instead of (or as well as) new files.
struct Notice: Error {
    let text: String
    var files: [URL] = []
}

/// ⌘ wheel: one-click edits.
enum FileTools {

    static func run(_ files: [URL], _ target: Target) async throws -> [URL] {
        if target.isBatch { return try await batch(files, target) }
        var out: [URL] = []
        for f in files { out += try await single(f, target) }
        return out
    }

    // MARK: - Single-file tools

    static func single(_ src: URL, _ target: Target) async throws -> [URL] {
        switch target.action {
        case .imgResizeHalf: return [try resizeHalf(src)]
        case .imgRemoveBackground: return [try removeBackground(src)]
        case .imgRotate: return [try transformImage(src, suffix: " (مدوّرة)", rotate: true)]
        case .imgFlip: return [try transformImage(src, suffix: " (مقلوبة)", rotate: false)]
        case .imgGrayscale: return [try grayscale(src)]
        case .imgStripMetadata: return [try stripMetadata(src)]
        case .imgReadText: return [try await readText(src)]
        case .vidSnapshot: return [try await snapshot(src)]
        case .vidMute: return [try await mute(src)]
        case let .vidSpeed(f): return [try await speed(src, factor: f)]
        case .vidRotate: return [try await rotateVideo(src)]
        case .audNormalize: return [try normalize(src)]
        case .audMono: return [try await mono(src)]
        case .pdfSplit: return try splitPDF(src)
        case .pdfRotate: return [try editPDF(src, suffix: " (مدوّر)") { doc in
            for i in 0..<doc.pageCount { doc.page(at: i)?.rotation += 90 }
            return doc
        }]
        case .pdfReverse: return [try editPDF(src, suffix: " (معكوس)") { doc in
            let out = PDFDocument()
            for i in (0..<doc.pageCount).reversed() {
                if let p = doc.page(at: i)?.copy() as? PDFPage { out.insert(p, at: out.pageCount) }
            }
            return out
        }]
        case .docWordCount: throw Notice(text: try await wordCount(src))
        case let .subShift(sec): return [try Subtitles.shift(src, by: sec)]
        case .unpack: return [try await Archives.unpack(src)]
        default: throw ConvertError("هالأداة مو مدعومة لهالملف")
        }
    }

    static func batch(_ files: [URL], _ target: Target) async throws -> [URL] {
        guard let first = files.first else { return [] }
        switch target.action {
        case .imagesToOnePDF: return [try imagesToPDF(files)]
        case .pdfMerge: return [try mergePDFs(files)]
        case .vidJoin: return [try await join(files, audioOnly: false)]
        case .audJoin: return [try await join(files, audioOnly: true)]
        case .docMerge: return [try await mergeDocuments(files)]
        default: return try await single(first, target)
        }
    }

    // MARK: - Images

    static func sourceUTI(_ src: URL) -> (String, String) {
        let ext = src.pathExtension.lowercased()
        let writable = (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
        if let t = UTType(filenameExtension: ext), writable.contains(t.identifier) {
            return (t.identifier, ext)
        }
        return ("public.png", "png")
    }

    static func resizeHalf(_ src: URL) throws -> URL {
        let (full, _) = try Converter.loadImage(src)
        let (img, props) = try Converter.loadImage(src, maxPixel: max(full.width, full.height) / 2)
        let (uti, ext) = sourceUTI(src)
        let out = Converter.outputURL(for: src, ext: ext, suffix: " (½)")
        try Converter.write(img, props: props, uti: uti, to: out, quality: 0.88)
        return out
    }

    static func removeBackground(_ src: URL) throws -> URL {
        let (img, _) = try Converter.loadImage(src)
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: img)
        try handler.perform([request])
        guard let result = request.results?.first, !result.allInstances.isEmpty else {
            throw ConvertError("ما لقيت شي واضح بالصورة لفصلو عن الخلفية")
        }
        let masked = try result.generateMaskedImage(ofInstances: result.allInstances, from: handler,
                                                    croppedToInstancesExtent: false)
        let ci = CIImage(cvPixelBuffer: masked)
        guard let cg = CIContext().createCGImage(ci, from: ci.extent) else { throw ConvertError("فشل فصل الخلفية") }
        let out = Converter.outputURL(for: src, ext: "png", suffix: " (بدون خلفية)")
        try Converter.write(cg, props: [:], uti: "public.png", to: out, quality: 1)
        return out
    }

    static func draw(_ w: Int, _ h: Int, space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!,
                     alpha: Bool = true, _ body: (CGContext) -> Void) throws -> CGImage {
        let info = space.model == .monochrome ? CGImageAlphaInfo.none.rawValue
            : (alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: info) else { throw ConvertError("فشل الرسم") }
        ctx.interpolationQuality = .high
        body(ctx)
        guard let img = ctx.makeImage() else { throw ConvertError("فشل الرسم") }
        return img
    }

    static func transformImage(_ src: URL, suffix: String, rotate: Bool) throws -> URL {
        let (img, props) = try Converter.loadImage(src)
        let w = img.width, h = img.height
        let result = try draw(rotate ? h : w, rotate ? w : h) { ctx in
            if rotate {               // 90° clockwise
                ctx.translateBy(x: 0, y: CGFloat(w))
                ctx.rotate(by: -.pi / 2)
            } else {                  // mirror
                ctx.translateBy(x: CGFloat(w), y: 0)
                ctx.scaleBy(x: -1, y: 1)
            }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        let (uti, ext) = sourceUTI(src)
        let out = Converter.outputURL(for: src, ext: ext, suffix: suffix)
        try Converter.write(result, props: props, uti: uti, to: out, quality: 0.92)
        return out
    }

    static func grayscale(_ src: URL) throws -> URL {
        let (img, props) = try Converter.loadImage(src)
        let gray = try draw(img.width, img.height, space: CGColorSpaceCreateDeviceGray()) { ctx in
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        }
        let (uti, ext) = sourceUTI(src)
        let out = Converter.outputURL(for: src, ext: ext, suffix: " (أبيض وأسود)")
        try Converter.write(gray, props: props, uti: uti, to: out, quality: 0.92)
        return out
    }

    /// Re-encodes pixels only — drops EXIF, GPS location, camera info, etc.
    static func stripMetadata(_ src: URL) throws -> URL {
        let (img, _) = try Converter.loadImage(src)
        let (uti, ext) = sourceUTI(src)
        let out = Converter.outputURL(for: src, ext: ext, suffix: " (بدون بيانات)")
        try Converter.write(img, props: [:], uti: uti, to: out, quality: 0.95)
        return out
    }

    /// OCR + QR codes. Copies the text to the clipboard and saves a .txt beside the image.
    @MainActor
    static func readText(_ src: URL) async throws -> URL {
        let (img, _) = try Converter.loadImage(src)
        let text = try await Task.detached {
            let ocr = VNRecognizeTextRequest()
            ocr.recognitionLevel = .accurate
            ocr.usesLanguageCorrection = true
            ocr.automaticallyDetectsLanguage = true
            let codes = VNDetectBarcodesRequest()
            try VNImageRequestHandler(cgImage: img).perform([ocr, codes])
            let lines = (ocr.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            let qr = (codes.results ?? []).compactMap(\.payloadStringValue)
            return (qr.map { "QR: \($0)" } + lines).joined(separator: "\n")
        }.value
        if text.isEmpty { throw ConvertError("ما لقيت نص بالصورة") }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        let out = Converter.outputURL(for: src, ext: "txt")
        try text.write(to: out, atomically: true, encoding: .utf8)
        throw Notice(text: "انتسخ النص (\(text.count) حرف) وانحفظ بملف", files: [out])
    }

    static func imagesToPDF(_ files: [URL]) throws -> URL {
        let first = files[0]
        let out = Converter.outputURL(for: first, ext: "pdf", suffix: files.count > 1 ? " (+\(files.count - 1))" : "")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(out as CFURL, mediaBox: &box, nil) else { throw ConvertError("فشل إنشاء PDF") }
        for f in files {
            guard let (img, _) = try? Converter.loadImage(f) else { continue }
            var page = CGRect(x: 0, y: 0, width: img.width, height: img.height)
            let info = [kCGPDFContextMediaBox as String: Data(bytes: &page, count: MemoryLayout<CGRect>.size)]
            ctx.beginPDFPage(info as CFDictionary)
            ctx.draw(img, in: page)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return out
    }

    // MARK: - PDF

    static func editPDF(_ src: URL, suffix: String, _ edit: (PDFDocument) -> PDFDocument) throws -> URL {
        guard let doc = PDFDocument(url: src) else { throw ConvertError("ما قدرت افتح الـ PDF") }
        let out = Converter.outputURL(for: src, ext: "pdf", suffix: suffix)
        guard edit(doc).write(to: out) else { throw ConvertError("فشل حفظ الـ PDF") }
        return out
    }

    static func splitPDF(_ src: URL) throws -> [URL] {
        guard let doc = PDFDocument(url: src) else { throw ConvertError("ما قدرت افتح الـ PDF") }
        if doc.pageCount < 2 { throw ConvertError("الـ PDF صفحة وحدة، ما في شي ينقسم") }
        var outs: [URL] = []
        for i in 0..<doc.pageCount {
            guard let p = doc.page(at: i)?.copy() as? PDFPage else { continue }
            let one = PDFDocument()
            one.insert(p, at: 0)
            let out = Converter.outputURL(for: src, ext: "pdf", suffix: " - صفحة \(i + 1)")
            if one.write(to: out) { outs.append(out) }
        }
        return outs
    }

    static func mergePDFs(_ files: [URL]) throws -> URL {
        let docs = files.compactMap(PDFDocument.init(url:))
        if docs.count < 2 { throw ConvertError("اسحب ملفين PDF أو أكتر لتدمجهن") }
        let merged = PDFDocument()
        for d in docs {
            for i in 0..<d.pageCount {
                if let p = d.page(at: i)?.copy() as? PDFPage { merged.insert(p, at: merged.pageCount) }
            }
        }
        let out = Converter.outputURL(for: files[0], ext: "pdf", suffix: " (مدموج)")
        guard merged.write(to: out) else { throw ConvertError("فشل حفظ الـ PDF") }
        return out
    }

    // MARK: - Documents

    @MainActor
    static func wordCount(_ src: URL) throws -> String {
        let text = try Converter.loadDocument(src).string
        let words = text.split { $0.isWhitespace || $0.isNewline }.count
        let lines = text.split(whereSeparator: \.isNewline).count
        return "\(words) كلمة · \(text.count) حرف · \(lines) سطر"
    }

    @MainActor
    static func mergeDocuments(_ files: [URL]) throws -> URL {
        if files.count < 2 { throw ConvertError("اسحب مستندين أو أكتر لتدمجهن") }
        let all = NSMutableAttributedString()
        for (i, f) in files.enumerated() {
            all.append(try Converter.loadDocument(f))
            if i < files.count - 1 { all.append(NSAttributedString(string: "\n\u{0C}")) }
        }
        let out = Converter.outputURL(for: files[0], ext: "docx", suffix: " (مدموج)")
        try Converter.writeAttributed(all, ext: "docx", to: out)
        return out
    }

    // MARK: - Video

    static func snapshot(_ src: URL) async throws -> URL {
        let asset = AVURLAsset(url: src)
        let d = try await asset.load(.duration)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        let (img, _) = try await gen.image(at: CMTimeMultiplyByFloat64(d, multiplier: 0.5))
        let out = Converter.outputURL(for: src, ext: "png", suffix: " (لقطة)")
        try Converter.write(img, props: [:], uti: "public.png", to: out, quality: 1)
        return out
    }

    /// Copies chosen tracks into a composition, optionally retiming / rotating, then exports.
    static func recompose(_ src: URL, suffix: String, keepAudio: Bool = true, factor: Double = 1,
                          rotate: Bool = false) async throws -> URL {
        let asset = AVURLAsset(url: src)
        let duration = try await asset.load(.duration)
        let range = CMTimeRange(start: .zero, duration: duration)
        let comp = AVMutableComposition()
        for t in try await asset.loadTracks(withMediaType: .video) {
            let ct = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
            try ct?.insertTimeRange(range, of: t, at: .zero)
            var tf = try await t.load(.preferredTransform)
            if rotate {
                let size = try await t.load(.naturalSize).applying(tf)
                tf = tf.concatenating(CGAffineTransform(rotationAngle: .pi / 2))
                    .concatenating(CGAffineTransform(translationX: abs(size.height), y: 0))
            }
            ct?.preferredTransform = tf
        }
        if keepAudio {
            for t in try await asset.loadTracks(withMediaType: .audio) {
                let ct = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                try ct?.insertTimeRange(range, of: t, at: .zero)
            }
        }
        if factor != 1 {
            comp.scaleTimeRange(range, toDuration: CMTimeMultiplyByFloat64(duration, multiplier: 1 / factor))
        }
        let retimed = factor != 1
        let preset = retimed ? AVAssetExportPresetHighestQuality : AVAssetExportPresetPassthrough
        guard let session = AVAssetExportSession(asset: comp, presetName: preset) else {
            throw ConvertError("ما قدرت حضّر الفيديو")
        }
        if retimed { session.audioTimePitchAlgorithm = .spectral }
        let ext = src.pathExtension.lowercased() == "mov" ? "mov" : "mp4"
        let out = Converter.outputURL(for: src, ext: ext, suffix: suffix)
        try await Converter.exportTracked(session, to: out, as: ext == "mov" ? .mov : .mp4)
        return out
    }

    static func mute(_ src: URL) async throws -> URL {
        try await recompose(src, suffix: " (بدون صوت)", keepAudio: false)
    }

    static func speed(_ src: URL, factor: Double) async throws -> URL {
        try await recompose(src, suffix: factor > 1 ? " (×\(Int(factor)))" : " (بطيء)", factor: factor)
    }

    static func rotateVideo(_ src: URL) async throws -> URL {
        try await recompose(src, suffix: " (مدوّر)", rotate: true)
    }

    static func join(_ files: [URL], audioOnly: Bool) async throws -> URL {
        if files.count < 2 { throw ConvertError("اسحب ملفين أو أكتر لتدمجهن") }
        let comp = AVMutableComposition()
        let vTrack = audioOnly ? nil : comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        let aTrack = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        var cursor = CMTime.zero
        for (i, f) in files.enumerated() {
            let asset = AVURLAsset(url: f)
            let d = try await asset.load(.duration)
            let range = CMTimeRange(start: .zero, duration: d)
            if let vTrack, let v = try await asset.loadTracks(withMediaType: .video).first {
                try vTrack.insertTimeRange(range, of: v, at: cursor)
                if i == 0 { vTrack.preferredTransform = try await v.load(.preferredTransform) }
            }
            if let a = try await asset.loadTracks(withMediaType: .audio).first {
                try aTrack?.insertTimeRange(range, of: a, at: cursor)
            }
            cursor = cursor + d
        }
        // An audio track with nothing in it makes the export fail (e.g. silent clips).
        if let aTrack, aTrack.segments.isEmpty {
            if audioOnly { throw ConvertError("ما في صوت بالملفات") }
            comp.removeTrack(aTrack)
        }
        let preset = audioOnly ? AVAssetExportPresetAppleM4A : AVAssetExportPresetHighestQuality
        guard let session = AVAssetExportSession(asset: comp, presetName: preset) else {
            throw ConvertError("ما قدرت حضّر الدمج")
        }
        let ext = audioOnly ? "m4a" : "mp4"
        let out = Converter.outputURL(for: files[0], ext: ext, suffix: " (مدموج)")
        try await Converter.exportTracked(session, to: out, as: audioOnly ? .m4a : .mp4)
        return out
    }

    // MARK: - Audio

    /// Peak-normalises to -0.2 dBFS, streaming in chunks so long files stay light on memory.
    static func normalize(_ src: URL) throws -> URL {
        let input = try AVAudioFile(forReading: src)
        let format = input.processingFormat
        let chunk: AVAudioFrameCount = 1 << 18
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { throw ConvertError("فشل القراءة") }

        var peak: Float = 0
        while input.framePosition < input.length {
            try input.read(into: buf, frameCount: chunk)
            for c in 0..<Int(format.channelCount) {
                guard let d = buf.floatChannelData?[c] else { continue }
                for i in 0..<Int(buf.frameLength) { peak = max(peak, abs(d[i])) }
            }
        }
        guard peak > 0.0001 else { throw ConvertError("الملف صامت") }
        let gain = 0.977 / peak

        let ext = ["wav", "aiff", "aif", "caf"].contains(src.pathExtension.lowercased()) ? src.pathExtension.lowercased() : "m4a"
        var settings = input.fileFormat.settings
        if ext == "m4a" {
            settings = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate,
                        AVNumberOfChannelsKey: format.channelCount, AVEncoderBitRateKey: 192_000]
        }
        let out = Converter.outputURL(for: src, ext: ext, suffix: " (مسوّى)")
        let output = try AVAudioFile(forWriting: out, settings: settings,
                                     commonFormat: .pcmFormatFloat32, interleaved: false)
        input.framePosition = 0
        while input.framePosition < input.length {
            try input.read(into: buf, frameCount: chunk)
            for c in 0..<Int(format.channelCount) {
                guard let d = buf.floatChannelData?[c] else { continue }
                for i in 0..<Int(buf.frameLength) { d[i] = min(max(d[i] * gain, -1), 1) }
            }
            try output.write(from: buf)
        }
        if gain < 1.02 && gain > 0.98 {
            throw Notice(text: "الصوت أصلاً بأعلى مستوى، بس انحفظت نسخة", files: [out])
        }
        return out
    }

    static func mono(_ src: URL) async throws -> URL {
        let ext = ["wav", "aiff", "aif", "flac", "caf"].contains(src.pathExtension.lowercased()) ? src.pathExtension.lowercased() : "m4a"
        let format: [String] = switch ext {
        case "wav": ["-f", "WAVE", "-d", "LEI16"]
        case "aiff", "aif": ["-f", "AIFF", "-d", "BEI16"]
        case "flac": ["-f", "flac", "-d", "flac"]
        case "caf": ["-f", "caff", "-d", "LEI16"]
        default: ["-f", "m4af", "-d", "aac", "-s", "3", "-q", "127"]
        }
        if let f = try? AVAudioFile(forReading: src), f.fileFormat.channelCount == 1 {
            throw ConvertError("الصوت أصلاً مونو")
        }
        let out = Converter.outputURL(for: src, ext: ext, suffix: " (مونو)")
        try await Converter.run("/usr/bin/afconvert", format + ["-c", "1", "--mix", src.path, out.path])
        return out
    }
}
