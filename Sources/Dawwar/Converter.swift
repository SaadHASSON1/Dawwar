import AppKit
import AVFoundation
import ImageIO
import PDFKit
import Quartz
import UniformTypeIdentifiers

struct ConvertError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

enum Converter {

    // MARK: - Entry point

    static func convert(_ src: URL, with target: Target) async throws -> [URL] {
        let kind = FileKind.detect(src)
        // MKV / WEBM / AVI … can't be read by AVFoundation → route the usual targets through ffmpeg.
        if kind == .video, FileKind.ffmpegVideoExts.contains(src.pathExtension.lowercased()) {
            switch target.action {
            case let .video(ext): return [try await runFFmpeg(src, ext: ext, args: FF.h264)]
            case .videoCompress:
                return [try await runFFmpeg(src, ext: "mp4", args: FF.compress, suffix: " (مضغوط)")]
            case .videoToAudio: return [try await runFFmpeg(src, ext: "m4a", args: FF.m4a)]
            case .videoToGIF: return [try await runFFmpeg(src, ext: "gif", args: FF.gif)]
            default: break
            }
        }
        switch target.action {
        case let .image(uti, ext):
            if kind == .pdf { return try pdfToImages(src, uti: uti, ext: ext) }
            return [try convertImage(src, uti: uti, ext: ext)]
        case .imageCompress:
            return [try compressImage(src)]
        case .imageToPDF:
            return [try imageToPDF(src)]
        case .webp:
            return [try await toWebP(src)]
        case let .pdfToImage(uti, ext):
            return try pdfToImages(src, uti: uti, ext: ext)
        case .pdfCompress:
            return [try compressPDF(src)]
        case let .pdfToText(ext):
            return [try await pdfToText(src, ext: ext)]
        case let .document(ext):
            return [try await convertDocument(src, ext: ext)]
        case .documentToPDF:
            return [try await documentToPDF(src)]
        case let .audio(ext):
            return [try await convertAudio(src, ext: ext)]
        case let .video(ext):
            return [try await convertVideo(src, ext: ext)]
        case .videoCompress:
            return [try await compressVideo(src)]
        case .videoToAudio:
            return [try await videoToAudio(src)]
        case .videoToGIF:
            return [try await videoToGIF(src)]
        case let .ffmpeg(ext, args):
            return [try await runFFmpeg(src, ext: ext, args: args)]
        case .unpack:
            return [try await Archives.unpack(src)]
        case let .repack(kind):
            return [try await Archives.repack(src, as: kind)]
        case let .subtitle(ext):
            return [try Subtitles.convert(src, to: ext)]
        default:
            return try await FileTools.run([src], target)
        }
    }

    // MARK: - Helpers

    static func outputURL(for src: URL, ext: String, suffix: String = "") -> URL {
        let dir = Prefs.outputFolder(for: src)
        let base = src.deletingPathExtension().lastPathComponent + suffix
        var url = dir.appendingPathComponent(base).appendingPathExtension(ext)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
            n += 1
        }
        return url
    }

    // MARK: - Images

    static func loadImage(_ src: URL, maxPixel: Int? = nil) throws -> (CGImage, [CFString: Any]) {
        guard let source = CGImageSourceCreateWithURL(src as CFURL, nil) else {
            throw ConvertError("ما قدرت افتح الصورة")
        }
        var props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        // Always bake orientation into pixels so every format looks right.
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 4096
        let h = props[kCGImagePropertyPixelHeight] as? Int ?? 4096
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel ?? max(w, h),
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
            throw ConvertError("ما قدرت اقرأ الصورة")
        }
        props[kCGImagePropertyOrientation] = nil
        props[kCGImagePropertyTIFFDictionary] = nil
        props[kCGImagePropertyPixelWidth] = nil
        props[kCGImagePropertyPixelHeight] = nil
        return (img, props)
    }

    static func flattened(_ img: CGImage) -> CGImage {
        let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: img.width, height: img.height))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return ctx.makeImage() ?? img
    }

    static func write(_ img: CGImage, props: [CFString: Any], uti: String, to out: URL, quality: Double) throws {
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, uti as CFString, 1, nil) else {
            throw ConvertError("الصيغة هي مو مدعومة على جهازك")
        }
        var p = props
        p[kCGImageDestinationLossyCompressionQuality] = quality
        let noAlpha = ["public.jpeg", "com.microsoft.bmp"].contains(uti)
        CGImageDestinationAddImage(dest, noAlpha ? flattened(img) : img, p as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ConvertError("فشل حفظ الصورة") }
    }

    static func convertImage(_ src: URL, uti: String, ext: String) throws -> URL {
        let (img, props) = try loadImage(src)
        let out = outputURL(for: src, ext: ext)
        try write(img, props: props, uti: uti, to: out, quality: Prefs.quality.convertQuality)
        return out
    }

    static func compressImage(_ src: URL) throws -> URL {
        let (img, props) = try loadImage(src, maxPixel: Prefs.quality.compressMaxPixel)
        var ext = src.pathExtension.lowercased()
        var uti: String
        switch ext {
        case "heic", "heif": uti = "public.heic"; ext = "heic"
        case "png":
            // PNG is lossless; real savings come from JPEG unless it has transparency.
            let hasAlpha = ![CGImageAlphaInfo.none, .noneSkipLast, .noneSkipFirst].contains(img.alphaInfo)
            if hasAlpha { uti = "public.heic"; ext = "heic" } else { uti = "public.jpeg"; ext = "jpg" }
        case "avif": uti = "public.avif"
        default: uti = "public.jpeg"; ext = "jpg"
        }
        let out = outputURL(for: src, ext: ext, suffix: " (مضغوط)")
        try write(img, props: props, uti: uti, to: out, quality: Prefs.quality.compressQuality)
        return out
    }

    static func imageToPDF(_ src: URL) throws -> URL {
        let (img, _) = try loadImage(src)
        let out = outputURL(for: src, ext: "pdf")
        var box = CGRect(x: 0, y: 0, width: img.width, height: img.height)
        guard let ctx = CGContext(out as CFURL, mediaBox: &box, nil) else { throw ConvertError("فشل إنشاء PDF") }
        ctx.beginPDFPage(nil)
        ctx.draw(img, in: box)
        ctx.endPDFPage()
        ctx.closePDF()
        return out
    }

    static func toWebP(_ src: URL) async throws -> URL {
        let out = outputURL(for: src, ext: "webp")
        if let cwebp = Tools.cwebp {
            // cwebp reads PNG/JPEG/TIFF; feed it a PNG to support HEIC & friends.
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
            let (img, _) = try loadImage(src)
            try write(img, props: [:], uti: "public.png", to: tmp, quality: 1)
            defer { try? FileManager.default.removeItem(at: tmp) }
            try await run(cwebp, ["-q", "\(Int(Prefs.quality.convertQuality * 100))", "-quiet", tmp.path, "-o", out.path])
            return out
        }
        if let ffmpeg = Tools.ffmpeg {
            try await run(ffmpeg, ["-y", "-loglevel", "error", "-i", src.path, "-q:v", "85", out.path])
            return out
        }
        throw ConvertError("WEBP بدها أداة صغيرة مجانية. افتح Terminal واكتب: brew install webp")
    }

    // MARK: - PDF

    static func pdfToImages(_ src: URL, uti: String, ext: String) throws -> [URL] {
        guard let doc = PDFDocument(url: src), doc.pageCount > 0 else { throw ConvertError("ما قدرت افتح الـ PDF") }
        var results: [URL] = []
        let scale: CGFloat = 2
        for i in 0..<doc.pageCount {
            try Job.checkCancelled()
            Job.progress(Double(i) / Double(doc.pageCount))
            guard let page = doc.page(at: i) else { continue }
            let bounds = page.bounds(for: .mediaBox)
            let w = Int(bounds.width * scale), h = Int(bounds.height * scale)
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
            ctx.setFillColor(.white)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.scaleBy(x: scale, y: scale)
            page.draw(with: .mediaBox, to: ctx)
            guard let img = ctx.makeImage() else { continue }
            let suffix = doc.pageCount > 1 ? " - \(i + 1)" : ""
            let out = outputURL(for: src, ext: ext, suffix: suffix)
            try write(img, props: [:], uti: uti, to: out, quality: 0.9)
            results.append(out)
        }
        return results
    }

    /// Text-preserving first: PDFKit re-encodes the embedded images as JPEG and downsamples them
    /// for screen, leaving text and vectors selectable. Only scanned PDFs (pages that are just
    /// pictures, no text layer) get rasterised — there's no text there to lose.
    static func compressPDF(_ src: URL) throws -> URL {
        guard let doc = PDFDocument(url: src), doc.pageCount > 0 else { throw ConvertError("ما قدرت افتح الـ PDF") }
        let before = fileSize(src)
        let out = outputURL(for: src, ext: "pdf", suffix: " (مضغوط)")
        let hasText = !(doc.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        Job.progress(0.1)
        let (q, px) = Prefs.quality.pdfImageSettings
        if quartzCompress(doc, to: out, quality: q, maxPixel: px), fileSize(out) < Int(Double(before) * 0.97) {
            return out
        }
        try? FileManager.default.removeItem(at: out)
        if hasText {
            throw ConvertError("الـ PDF أصلاً مضغوط. لتصغير أكتر جرّب «ضغط لحجم» من دولاب الأدوات ⌘")
        }
        try rasterizePDF(doc, to: out, dpi: Prefs.quality.pdfDPI, quality: Prefs.quality.compressQuality)
        if fileSize(out) >= before {
            try? FileManager.default.removeItem(at: out)
            throw ConvertError("الملف أصلاً مضغوط، ما في توفير بالحجم")
        }
        return out
    }

    static func fileSize(_ u: URL) -> Int { (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }

    /// Preview's own technique: a Quartz filter that re-encodes the PDF's images as JPEG and caps
    /// their size, while text, links and vector art stay exactly as they were.
    static func quartzCompress(_ doc: PDFDocument, to out: URL, quality: Double, maxPixel: Int) -> Bool {
        let props: [String: Any] = [
            "Domains": ["Applications": true, "Printing": true],
            "FilterType": 1, "Name": "Dawwar",
            "FilterData": ["ColorSettings": ["ImageSettings": [
                "Compression Quality": quality, "ImageCompression": "ImageJPEGCompress",
                "ImageScaleSettings": ["ImageScaleFactor": 0.0, "ImageSizeMax": maxPixel,
                                       "ImageResolution": 150.0, "ImageScaleInterpolate": true],
            ]]],
        ]
        guard let filter = QuartzFilter(properties: props) else { return false }
        return doc.write(to: out, withOptions: [PDFDocumentWriteOption(rawValue: "QuartzFilter"): filter])
    }

    /// Re-renders every page as a JPEG. Smallest result, but text is no longer selectable.
    static func rasterizePDF(_ doc: PDFDocument, to out: URL, dpi: CGFloat, quality: Double) throws {
        var firstBox = doc.page(at: 0)!.bounds(for: .mediaBox)
        guard let pdf = CGContext(out as CFURL, mediaBox: &firstBox, nil) else { throw ConvertError("فشل إنشاء PDF") }
        let scale: CGFloat = dpi / 72.0
        for i in 0..<doc.pageCount {
            try Job.checkCancelled()
            Job.progress(Double(i) / Double(doc.pageCount))
            guard let page = doc.page(at: i) else { continue }
            var box = page.bounds(for: .mediaBox)
            let w = Int(box.width * scale), h = Int(box.height * scale)
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.setFillColor(.white)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -box.minX, y: -box.minY)
            page.draw(with: .mediaBox, to: ctx)
            guard let raster = ctx.makeImage() else { continue }
            let data = NSMutableData()
            let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, raster, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            CGImageDestinationFinalize(dest)
            guard let provider = CGDataProvider(data: data),
                  let jpeg = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true,
                                     intent: .defaultIntent) else { continue }
            let pageInfo = [kCGPDFContextMediaBox as String: Data(bytes: &box, count: MemoryLayout<CGRect>.size)]
            pdf.beginPDFPage(pageInfo as CFDictionary)
            pdf.draw(jpeg, in: box)
            pdf.endPDFPage()
        }
        pdf.closePDF()
        // CGContext stores page images losslessly; squeeze them as JPEG.
        if let raw = PDFDocument(url: out) {
            let tmp = out.deletingLastPathComponent().appendingPathComponent(".dawwar-\(UUID().uuidString).pdf")
            if quartzCompress(raw, to: tmp, quality: quality, maxPixel: 99_999), fileSize(tmp) > 0 {
                _ = try? FileManager.default.replaceItemAt(out, withItemAt: tmp)
            }
            try? FileManager.default.removeItem(at: tmp)
        }
    }

    @MainActor
    static func pdfToText(_ src: URL, ext: String) throws -> URL {
        guard let doc = PDFDocument(url: src) else { throw ConvertError("ما قدرت افتح الـ PDF") }
        let all = NSMutableAttributedString()
        for i in 0..<doc.pageCount {
            if let s = doc.page(at: i)?.attributedString {
                all.append(s)
                if i < doc.pageCount - 1 { all.append(NSAttributedString(string: "\n\u{0C}")) }
            }
        }
        if all.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ConvertError("الـ PDF هاد صور بدون نص (ممسوح سكانر)")
        }
        let out = outputURL(for: src, ext: ext)
        try writeAttributed(all, ext: ext, to: out)
        return out
    }

    // MARK: - Documents

    static func documentType(for ext: String) -> NSAttributedString.DocumentType {
        switch ext {
        case "docx": .officeOpenXML
        case "doc": .docFormat
        case "rtf": .rtf
        case "html": .html
        case "odt": .openDocument
        default: .plain
        }
    }

    @MainActor
    static func writeAttributed(_ s: NSAttributedString, ext: String, to out: URL) throws {
        let type = documentType(for: ext)
        var attrs: [NSAttributedString.DocumentAttributeKey: Any] = [.documentType: type]
        if type == .plain || type == .html { attrs[.characterEncoding] = String.Encoding.utf8.rawValue }
        let data = try s.data(from: NSRange(location: 0, length: s.length), documentAttributes: attrs)
        try data.write(to: out)
    }

    @MainActor
    static func loadDocument(_ src: URL) throws -> NSAttributedString {
        if src.pathExtension.lowercased() == "md",
           let text = try? String(contentsOf: src, encoding: .utf8),
           let md = try? NSAttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return md
        }
        return try NSAttributedString(url: src, options: [:], documentAttributes: nil)
    }

    @MainActor
    static func convertDocument(_ src: URL, ext: String) throws -> URL {
        let s = try loadDocument(src)
        let out = outputURL(for: src, ext: ext)
        try writeAttributed(s, ext: ext, to: out)
        return out
    }

    @MainActor
    static func documentToPDF(_ src: URL) throws -> URL {
        let s = try loadDocument(src)
        let out = outputURL(for: src, ext: "pdf")

        let info = NSPrintInfo()
        info.paperSize = NSSize(width: 595, height: 842) // A4
        info.topMargin = 54; info.bottomMargin = 54; info.leftMargin = 54; info.rightMargin = 54
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isVerticallyCentered = false
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = out

        let width = info.paperSize.width - info.leftMargin - info.rightMargin
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        tv.textStorage?.setAttributedString(s)
        tv.isVerticallyResizable = true
        tv.textContainer?.widthTracksTextView = true
        tv.layoutManager?.ensureLayout(for: tv.textContainer!)
        let used = tv.layoutManager?.usedRect(for: tv.textContainer!) ?? .zero
        tv.frame.size.height = max(used.height + 20, 100)

        let op = NSPrintOperation(view: tv, printInfo: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        guard op.run(), FileManager.default.fileExists(atPath: out.path) else {
            throw ConvertError("فشل إنشاء PDF")
        }
        return out
    }

    // MARK: - Audio

    static func convertAudio(_ src: URL, ext: String) async throws -> URL {
        let out = outputURL(for: src, ext: ext)
        let args: [String]
        switch ext {
        case "m4a": args = ["-f", "m4af", "-d", "aac", "-s", "3", "-q", "127"]
        case "wav": args = ["-f", "WAVE", "-d", "LEI16"]
        case "aiff": args = ["-f", "AIFF", "-d", "BEI16"]
        case "flac": args = ["-f", "flac", "-d", "flac"]
        default: args = ["-f", "caff", "-d", "aac", "-s", "3", "-q", "127"]
        }
        do {
            try await run("/usr/bin/afconvert", args + [src.path, out.path])
        } catch {
            // afconvert can't read everything (e.g. some MP3/OGG); ffmpeg as fallback.
            try? FileManager.default.removeItem(at: out)
            guard let ffmpeg = Tools.ffmpeg else { throw error }
            let codec: [String] = switch ext {
            case "m4a", "caf": ["-c:a", "aac", "-b:a", "256k"]
            case "aiff": ["-c:a", "pcm_s16be"]
            case "wav": ["-c:a", "pcm_s16le"]
            default: []
            }
            try await run(ffmpeg, ["-y", "-loglevel", "error", "-i", src.path, "-vn"] + codec + [out.path])
        }
        return out
    }

    // MARK: - Video

    static func export(_ src: URL, preset: String, type: AVFileType, ext: String, suffix: String = "") async throws -> URL {
        let asset = AVURLAsset(url: src)
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw ConvertError("ما قدرت حضّر التحويل")
        }
        let out = outputURL(for: src, ext: ext, suffix: suffix)
        session.shouldOptimizeForNetworkUse = true
        try await exportTracked(session, to: out, as: type)
        return out
    }

    static func convertVideo(_ src: URL, ext: String) async throws -> URL {
        let type: AVFileType = ext == "mov" ? .mov : ext == "m4v" ? .m4v : .mp4
        do {
            // Fast path: just re-wrap the streams, no quality loss.
            return try await export(src, preset: AVAssetExportPresetPassthrough, type: type, ext: ext)
        } catch {
            return try await export(src, preset: AVAssetExportPresetHighestQuality, type: type, ext: ext)
        }
    }

    /// Re-encodes to HEVC at a bitrate picked for the resolution (max 1080p),
    /// so the result is genuinely smaller — export presets often aren't.
    static func compressVideo(_ src: URL) async throws -> URL {
        do {
            return try await compressVideoReencode(src)
        } catch let e as ConvertError {
            throw e
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Job.checkCancelled()
            // Some HDR / 10-bit files can't go through the reader; Apple's avconvert handles them.
            let out = outputURL(for: src, ext: "mp4", suffix: " (مضغوط)")
            do {
                try await run("/usr/bin/avconvert", ["-p", "PresetHEVC1920x1080", "-s", src.path, "-o", out.path])
            } catch {
                try? FileManager.default.removeItem(at: out)
                throw ConvertError("ما قدرت اضغط هالفيديو (الترميز تبعه مو مدعوم)")
            }
            let before = (try? src.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let after = (try? out.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if after == 0 || after >= before {
                try? FileManager.default.removeItem(at: out)
                throw ConvertError("ما قدرت اضغط هالفيديو")
            }
            return out
        }
    }

    /// `bitrate` / `maxEdge` / `audioBitrate` override the quality preset (used by "compress to size").
    static func compressVideoReencode(_ src: URL, bitrate fixedBitrate: Double? = nil, maxEdge: CGFloat? = nil,
                                      audioBitrate: Int? = nil, suffix: String = " (مضغوط)",
                                      requireSmaller: Bool = true) async throws -> URL {
        let asset = AVURLAsset(url: src)
        guard let vTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw ConvertError("ما لقيت فيديو بالملف")
        }
        let aTrack = try await asset.loadTracks(withMediaType: .audio).first
        let natural = try await vTrack.load(.naturalSize)
        let transform = try await vTrack.load(.preferredTransform)
        let fps = Double(try await vTrack.load(.nominalFrameRate))
        let srcRate = Double(try await vTrack.load(.estimatedDataRate))

        let scale = min(1, (maxEdge ?? Prefs.quality.videoMaxEdge) / max(natural.width, natural.height))
        let w = Int(natural.width * scale / 2) * 2, h = Int(natural.height * scale / 2) * 2
        var bitrate = Double(w * h) * max(min(fps, 60), 24) * Prefs.quality.videoBitsPerPixel
        if srcRate > 0 { bitrate = min(bitrate, srcRate * 0.6) }
        bitrate = max(bitrate, 400_000)
        if let fixedBitrate { bitrate = fixedBitrate }

        let reader = try AVAssetReader(asset: asset)
        let vOut = AVAssetReaderTrackOutput(track: vTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        vOut.alwaysCopiesSampleData = false
        reader.add(vOut)

        let out = outputURL(for: src, ext: "mp4", suffix: suffix)
        let writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Int(bitrate)],
        ])
        vIn.transform = transform
        vIn.expectsMediaDataInRealTime = false
        writer.add(vIn)

        var audio: (AVAssetReaderTrackOutput, AVAssetWriterInput)?
        if let aTrack {
            let fmt = try await aTrack.load(.formatDescriptions).first
            let asbd = fmt.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
            let channels = min(Int(asbd?.mChannelsPerFrame ?? 2), 2)
            let rate = min(asbd?.mSampleRate ?? 44100, 48000)
            let aOut = AVAssetReaderTrackOutput(track: aTrack, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVNumberOfChannelsKey: channels, AVSampleRateKey: rate])
            reader.add(aOut)
            let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: channels,
                AVSampleRateKey: rate, AVEncoderBitRateKey: audioBitrate ?? (channels == 1 ? 96_000 : 128_000)])
            aIn.expectsMediaDataInRealTime = false
            writer.add(aIn)
            audio = (aOut, aIn)
        }

        guard reader.startReading() else { throw reader.error ?? ConvertError("ما قدرت اقرأ الفيديو") }
        guard writer.startWriting() else { throw writer.error ?? ConvertError("ما قدرت اكتب الفيديو") }
        writer.startSession(atSourceTime: .zero)

        let flag = CancelFlag()
        let total = try await asset.load(.duration).seconds
        let report = Job.report
        await withTaskCancellationHandler {
            async let v: Void = pump(vOut, into: vIn, label: "v", flag: flag) { t in report?(t / max(total, 0.01)) }
            if let audio { await pump(audio.0, into: audio.1, label: "a", flag: flag, onTime: nil) }
            await v
        } onCancel: { flag.cancelled = true }
        if flag.cancelled {
            reader.cancelReading()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: out)
            throw CancellationError()
        }

        if reader.status == .failed {
            writer.cancelWriting()
            throw reader.error ?? ConvertError("ما قدرت فك ترميز الفيديو")
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? ConvertError("فشل حفظ الفيديو")
        }
        let before = (try? src.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let after = (try? out.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if requireSmaller, after >= before {
            try? FileManager.default.removeItem(at: out)
            throw ConvertError("الفيديو أصلاً مضغوط، ما في توفير بالحجم")
        }
        return out
    }

    private static func pump(_ output: AVAssetReaderOutput, into input: AVAssetWriterInput, label: String,
                             flag: CancelFlag, onTime: ((Double) -> Void)?) async {
        let queue = DispatchQueue(label: "dawwar.pump.\(label)")
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            var finished = false
            input.requestMediaDataWhenReady(on: queue) {
                guard !finished else { return }
                while input.isReadyForMoreMediaData {
                    if !flag.cancelled, let buffer = output.copyNextSampleBuffer(), input.append(buffer) {
                        onTime?(CMSampleBufferGetPresentationTimeStamp(buffer).seconds)
                        continue
                    }
                    finished = true
                    input.markAsFinished()
                    cont.resume()
                    return
                }
            }
        }
    }

    static func videoToAudio(_ src: URL) async throws -> URL {
        let tracks = try await AVURLAsset(url: src).loadTracks(withMediaType: .audio)
        if tracks.isEmpty { throw ConvertError("هالفيديو ما فيه صوت") }
        return try await export(src, preset: AVAssetExportPresetAppleM4A, type: .m4a, ext: "m4a")
    }

    static func videoToGIF(_ src: URL) async throws -> URL {
        let asset = AVURLAsset(url: src)
        let duration = try await asset.load(.duration).seconds
        let length = min(duration, 15)
        let fps = 12.0
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 520, height: 520)
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero

        let count = max(1, Int(length * fps))
        let out = outputURL(for: src, ext: "gif")
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, "com.compuserve.gif" as CFString, count, nil) else {
            throw ConvertError("فشل إنشاء GIF")
        }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1.0 / fps]] as CFDictionary
        let times = (0..<count).map { CMTime(seconds: Double($0) / fps, preferredTimescale: 600) }
        var done = 0
        for await result in gen.images(for: times) {
            if Task.isCancelled { break }
            if let img = try? result.image { CGImageDestinationAddImage(dest, img, frameProps) }
            done += 1
            Job.progress(Double(done) / Double(count))
        }
        if Task.isCancelled { try? FileManager.default.removeItem(at: out); throw CancellationError() }
        guard CGImageDestinationFinalize(dest) else { throw ConvertError("فشل إنشاء GIF") }
        return out
    }

    // MARK: - ffmpeg (optional extras)

    static func runFFmpeg(_ src: URL, ext: String, args: [String], suffix: String = "") async throws -> URL {
        guard let ffmpeg = Tools.ffmpeg else { throw ConvertError("هالصيغة بدها ffmpeg: brew install ffmpeg") }
        let out = outputURL(for: src, ext: ext, suffix: suffix)
        do {
            try await run(ffmpeg, ["-y", "-loglevel", "error", "-i", src.path] + args + [out.path])
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: out)
            throw CancellationError()
        } catch {
            try? FileManager.default.removeItem(at: out)
            if args.contains("-vn"), "\(error)".contains("Invalid argument") || "\(error)".contains("does not contain any stream") {
                throw ConvertError("هالملف ما فيه صوت")
            }
            throw error
        }
        return out
    }
}
