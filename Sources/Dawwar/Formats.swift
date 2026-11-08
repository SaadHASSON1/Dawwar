import Foundation
import UniformTypeIdentifiers

enum FileKind: String {
    case image, pdf, document, audio, video, archive, subtitle, unknown

    static func detect(_ url: URL) -> FileKind {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)
            ?? UTType(filenameExtension: url.pathExtension)
        let ext = url.pathExtension.lowercased()
        if Archives.exts.contains(ext) { return .archive }
        if ["srt", "vtt"].contains(ext) { return .subtitle }
        if FileKind.ffmpegVideoExts.contains(ext) { return .video }
        if ["ogg", "oga", "opus", "wma", "mka", "ape"].contains(ext) { return .audio }
        guard let type else { return .unknown }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        let docExts: Set<String> = ["docx", "doc", "rtf", "rtfd", "txt", "text", "md",
                                    "html", "htm", "odt", "webarchive"]
        if docExts.contains(url.pathExtension.lowercased()) { return .document }
        if type.conforms(to: .text) || type.conforms(to: .rtf) || type.conforms(to: .html) {
            return .document
        }
        return .unknown
    }

    /// Containers AVFoundation can't open; these go through ffmpeg.
    static let ffmpegVideoExts: Set<String> = ["mkv", "webm", "avi", "wmv", "flv", "mpg", "mpeg", "ts", "m2ts", "3gp", "ogv", "vob"]

    var arabicName: String {
        switch self {
        case .image: "صورة"
        case .pdf: "PDF"
        case .document: "مستند"
        case .audio: "صوت"
        case .video: "فيديو"
        case .archive: "أرشيف"
        case .subtitle: "ترجمة"
        case .unknown: "ملف"
        }
    }
}

/// One slice of the wheel.
struct Target: Identifiable, Hashable {
    enum Action: Hashable {
        case image(uti: String, ext: String)
        case imageCompress
        case imageToPDF
        case webp
        case pdfToImage(uti: String, ext: String)
        case pdfCompress
        case pdfToText(ext: String)          // txt, docx, rtf, html
        case document(ext: String)           // docx, doc, rtf, txt, html, odt
        case documentToPDF
        case audio(ext: String)              // afconvert
        case video(ext: String)              // mp4, mov, m4v
        case videoCompress
        case videoToAudio
        case videoToGIF
        case ffmpeg(ext: String, args: [String])

        // ⌘ Tools
        case imgResizeHalf, imgRemoveBackground, imgRotate, imgFlip, imgStripMetadata, imgGrayscale, imgReadText
        case imagesToOnePDF
        case vidSnapshot, vidMute, vidSpeed(Double), vidRotate, vidJoin
        case audNormalize, audMono, audJoin
        case pdfMerge, pdfSplit, pdfRotate, pdfReverse
        case docWordCount, docMerge

        // Editors (open a window)
        case imgCrop, mediaTrim, targetSize, pdfOrganize

        // Archives & subtitles
        case unpack, repack(String), subtitle(String), subShift(Double)

        // ⌃ Actions
        case airdrop, float, copyTo, moveTo, copyPath, terminal, zip, quickLook
    }

    let label: String
    var icon: String? = nil
    let action: Action
    var id: String { label + (icon ?? "") }

    /// Takes every dropped file at once and produces a single result.
    var isBatch: Bool {
        switch action {
        case .imagesToOnePDF, .vidJoin, .audJoin, .pdfMerge, .docMerge, .zip: true
        default: false
        }
    }

    var isEditor: Bool {
        switch action { case .imgCrop, .mediaTrim, .targetSize, .pdfOrganize: true; default: false }
    }

    var isFileAction: Bool {
        switch action {
        case .airdrop, .float, .copyTo, .moveTo, .copyPath, .terminal, .zip, .quickLook: true
        default: false
        }
    }
}

enum WheelMode: String, CaseIterable, Hashable {
    // Display order follows the keyboard, left to right: ⇧ then ⌃ then ⌘.
    case formats, actions, tools

    var title: String {
        switch self { case .formats: "صيغ"; case .tools: "أدوات"; case .actions: "إجراءات" }
    }
    var key: String {
        switch self { case .formats: "⇧"; case .tools: "⌘"; case .actions: "⌃" }
    }
}

enum Catalog {
    static func items(for kind: FileKind, mode: WheelMode) -> [Target] {
        switch mode {
        case .formats: targets(for: kind)
        case .tools: tools(for: kind)
        case .actions: actions
        }
    }

    static func tools(for kind: FileKind) -> [Target] {
        switch kind {
        case .image, .unknown:
            return [
                Target(label: "قص", icon: "crop", action: .imgCrop),
                Target(label: "ضغط لحجم", icon: "scalemass", action: .targetSize),
                Target(label: "تصغير", icon: "arrow.down.right.and.arrow.up.left", action: .imgResizeHalf),
                Target(label: "إزالة الخلفية", icon: "person.crop.rectangle.badge.plus", action: .imgRemoveBackground),
                Target(label: "تدوير", icon: "rotate.right", action: .imgRotate),
                Target(label: "قلب", icon: "arrow.left.and.right.righttriangle.left.righttriangle.right", action: .imgFlip),
                Target(label: "أبيض وأسود", icon: "circle.lefthalf.filled", action: .imgGrayscale),
                Target(label: "قراءة النص", icon: "text.viewfinder", action: .imgReadText),
                Target(label: "حذف البيانات", icon: "eye.slash", action: .imgStripMetadata),
                Target(label: "PDF واحد", icon: "doc.on.doc", action: .imagesToOnePDF),
            ]
        case .video:
            return [
                Target(label: "قص", icon: "timeline.selection", action: .mediaTrim),
                Target(label: "ضغط لحجم", icon: "scalemass", action: .targetSize),
                Target(label: "لقطة", icon: "camera", action: .vidSnapshot),
                Target(label: "بدون صوت", icon: "speaker.slash", action: .vidMute),
                Target(label: "سرعة ×2", icon: "hare", action: .vidSpeed(2)),
                Target(label: "بطيء ×½", icon: "tortoise", action: .vidSpeed(0.5)),
                Target(label: "تدوير", icon: "rotate.right", action: .vidRotate),
                Target(label: "دمج", icon: "film.stack", action: .vidJoin),
            ]
        case .audio:
            return [
                Target(label: "قص", icon: "timeline.selection", action: .mediaTrim),
                Target(label: "ضغط لحجم", icon: "scalemass", action: .targetSize),
                Target(label: "تسوية", icon: "waveform.badge.plus", action: .audNormalize),
                Target(label: "مونو", icon: "speaker.wave.1", action: .audMono),
                Target(label: "دمج", icon: "music.note.list", action: .audJoin),
            ]
        case .pdf:
            return [
                Target(label: "ترتيب الصفحات", icon: "square.grid.3x3", action: .pdfOrganize),
                Target(label: "ضغط لحجم", icon: "scalemass", action: .targetSize),
                Target(label: "دمج", icon: "doc.on.doc", action: .pdfMerge),
                Target(label: "تقسيم", icon: "square.split.2x1", action: .pdfSplit),
                Target(label: "تدوير", icon: "rotate.right", action: .pdfRotate),
                Target(label: "عكس الترتيب", icon: "arrow.up.arrow.down", action: .pdfReverse),
            ]
        case .archive:
            return [Target(label: "فك الضغط", icon: "archivebox", action: .unpack)]
        case .subtitle:
            return [
                Target(label: "تقديم ثانية", icon: "backward.end", action: .subShift(-1)),
                Target(label: "تقديم ½", icon: "backward", action: .subShift(-0.5)),
                Target(label: "تأخير ½", icon: "forward", action: .subShift(0.5)),
                Target(label: "تأخير ثانية", icon: "forward.end", action: .subShift(1)),
            ]
        case .document:
            return [
                Target(label: "عدّ الكلمات", icon: "textformat.123", action: .docWordCount),
                Target(label: "دمج", icon: "doc.on.doc", action: .docMerge),
            ]
        }
    }

    static let actions: [Target] = [
        Target(label: "AirDrop", icon: "dot.radiowaves.left.and.right", action: .airdrop),
        Target(label: "تعويم", icon: "pip", action: .float),
        Target(label: "نسخ إلى", icon: "doc.on.doc", action: .copyTo),
        Target(label: "نقل إلى", icon: "folder", action: .moveTo),
        Target(label: "نسخ المسار", icon: "link", action: .copyPath),
        Target(label: "Terminal", icon: "terminal", action: .terminal),
        Target(label: "ZIP", icon: "archivebox", action: .zip),
        Target(label: "معاينة", icon: "eye", action: .quickLook),
    ]

    static func targets(for kind: FileKind) -> [Target] {
        switch kind {
        case .image, .unknown:
            return [
                Target(label: "JPG", action: .image(uti: "public.jpeg", ext: "jpg")),
                Target(label: "WEBP", action: .webp),
                Target(label: "HEIC", action: .image(uti: "public.heic", ext: "heic")),
                Target(label: "TIFF", action: .image(uti: "public.tiff", ext: "tiff")),
                Target(label: "AVIF", action: .image(uti: "public.avif", ext: "avif")),
                Target(label: "BMP", action: .image(uti: "com.microsoft.bmp", ext: "bmp")),
                Target(label: "PDF", action: .imageToPDF),
                Target(label: "PNG", action: .image(uti: "public.png", ext: "png")),
                Target(label: "GIF", action: .image(uti: "com.compuserve.gif", ext: "gif")),
                Target(label: "ضغط", action: .imageCompress),
            ]
        case .pdf:
            return [
                Target(label: "PNG", action: .pdfToImage(uti: "public.png", ext: "png")),
                Target(label: "JPG", action: .pdfToImage(uti: "public.jpeg", ext: "jpg")),
                Target(label: "DOCX", action: .pdfToText(ext: "docx")),
                Target(label: "TXT", action: .pdfToText(ext: "txt")),
                Target(label: "RTF", action: .pdfToText(ext: "rtf")),
                Target(label: "HTML", action: .pdfToText(ext: "html")),
                Target(label: "HEIC", action: .pdfToImage(uti: "public.heic", ext: "heic")),
                Target(label: "ضغط", action: .pdfCompress),
            ]
        case .document:
            return [
                Target(label: "PDF", action: .documentToPDF),
                Target(label: "DOCX", action: .document(ext: "docx")),
                Target(label: "DOC", action: .document(ext: "doc")),
                Target(label: "RTF", action: .document(ext: "rtf")),
                Target(label: "TXT", action: .document(ext: "txt")),
                Target(label: "HTML", action: .document(ext: "html")),
                Target(label: "ODT", action: .document(ext: "odt")),
            ]
        case .archive:
            return [
                Target(label: "فك الضغط", icon: "archivebox", action: .unpack),
                Target(label: "ZIP", action: .repack("zip")),
                Target(label: "TAR.GZ", action: .repack("tar.gz")),
            ]
        case .subtitle:
            return [
                Target(label: "SRT", action: .subtitle("srt")),
                Target(label: "VTT", action: .subtitle("vtt")),
                Target(label: "TXT", action: .subtitle("txt")),
            ]
        case .audio:
            var list = [
                Target(label: "M4A", action: .audio(ext: "m4a")),
                Target(label: "WAV", action: .audio(ext: "wav")),
                Target(label: "AIFF", action: .audio(ext: "aiff")),
                Target(label: "FLAC", action: .audio(ext: "flac")),
                Target(label: "CAF", action: .audio(ext: "caf")),
            ]
            if Tools.ffmpeg != nil {
                list.insert(Target(label: "MP3", action: .ffmpeg(ext: "mp3", args: FF.mp3)), at: 0)
                list.append(Target(label: "OGG", action: .ffmpeg(ext: "ogg", args: FF.opus)))
                list.append(Target(label: "OPUS", action: .ffmpeg(ext: "opus", args: FF.opus)))
            }
            return list
        case .video:
            var list = [
                Target(label: "MP4", action: .video(ext: "mp4")),
                Target(label: "MOV", action: .video(ext: "mov")),
                Target(label: "M4V", action: .video(ext: "m4v")),
                Target(label: "GIF", action: .videoToGIF),
                Target(label: "M4A", action: .videoToAudio),
                Target(label: "ضغط", action: .videoCompress),
            ]
            if Tools.ffmpeg != nil {
                // MP4 MOV M4V | MKV WEBM AVI WMV | GIF | MP3 M4A | compress
                list.insert(contentsOf: [
                    Target(label: "MKV", action: .ffmpeg(ext: "mkv", args: FF.mkv)),
                    Target(label: "WEBM", action: .ffmpeg(ext: "webm", args: FF.webm)),
                    Target(label: "AVI", action: .ffmpeg(ext: "avi", args: FF.avi)),
                    Target(label: "WMV", action: .ffmpeg(ext: "wmv", args: FF.wmv)),
                ], at: 3)
                list.insert(Target(label: "MP3", action: .ffmpeg(ext: "mp3", args: FF.mp3)), at: 8)
            }
            return list
        }
    }
}

enum Tools {
    static func find(_ name: String) -> String? {
        for dir in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] {
            let p = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }
    // Looked up each time (cheap) so tools installed while the app runs work straight away.
    static var ffmpeg: String? { find("ffmpeg") }
    static var cwebp: String? { find("cwebp") }
    static var brew: String? { find("brew") }
}

/// ffmpeg argument sets (encoders present in Homebrew's ffmpeg; VideoToolbox = Apple's hardware encoders).
enum FF {
    static let mp3 = ["-vn", "-c:a", "libmp3lame", "-q:a", "2"]
    static let opus = ["-vn", "-c:a", "libopus", "-b:a", "160k"]
    static let mkv = ["-map", "0", "-c", "copy"]
    static let webm = ["-c:v", "libvpx-vp9", "-b:v", "0", "-crf", "33", "-row-mt", "1", "-deadline", "good", "-cpu-used", "4", "-c:a", "libopus", "-b:a", "128k"]
    static let avi = ["-c:v", "mpeg4", "-q:v", "3", "-c:a", "libmp3lame", "-q:a", "3"]
    static let wmv = ["-c:v", "wmv2", "-b:v", "5M", "-c:a", "wmav2", "-b:a", "192k"]
    static let h264 = ["-c:v", "h264_videotoolbox", "-b:v", "8M", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "192k"]
    static let compress = ["-vf", "scale='min(1920,iw)':-2", "-c:v", "hevc_videotoolbox", "-b:v", "3M", "-tag:v", "hvc1",
                           "-c:a", "aac", "-b:a", "128k"]
    static let m4a = ["-vn", "-c:a", "aac", "-b:a", "192k"]
    static let gif = ["-t", "15", "-vf", "fps=12,scale=480:-1:flags=lanczos,split[a][b];[a]palettegen[p];[b][p]paletteuse"]
}
