import Foundation

// MARK: - Archives (macOS's bsdtar reads zip, rar, 7z, tar, gz, bz2, xz)

enum Archives {
    static let exts: Set<String> = ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "tbz", "tbz2", "xz", "txz"]

    /// "photos.tar.gz" → "photos"
    static func baseName(_ u: URL) -> String {
        var n = u.lastPathComponent
        for e in [".tar.gz", ".tar.bz2", ".tar.xz", ".tgz", ".tbz2", ".tbz", ".txz"] where n.lowercased().hasSuffix(e) {
            return String(n.dropLast(e.count))
        }
        n = u.deletingPathExtension().lastPathComponent
        return n
    }

    static func uniqueFolder(_ dir: URL, _ name: String) -> URL {
        var f = dir.appendingPathComponent(name, isDirectory: true), n = 2
        while FileManager.default.fileExists(atPath: f.path) { f = dir.appendingPathComponent("\(name) \(n)", isDirectory: true); n += 1 }
        return f
    }

    static func extract(_ src: URL, into dest: URL) async throws {
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let lower = src.lastPathComponent.lowercased()
        do {
            if lower.hasSuffix(".gz") && !lower.hasSuffix(".tar.gz") {
                // a single gzipped file, not a tarball
                let out = dest.appendingPathComponent(src.deletingPathExtension().lastPathComponent)
                FileManager.default.createFile(atPath: out.path, contents: nil)
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
                p.arguments = ["-c", src.path]
                p.standardOutput = try FileHandle(forWritingTo: out)
                try p.run(); p.waitUntilExit()
                if p.terminationStatus != 0 { throw ConvertError("ما قدرت فك الملف") }
            } else {
                try await Converter.run("/usr/bin/tar", ["-xf", src.path, "-C", dest.path])
            }
        } catch {
            try? FileManager.default.removeItem(at: dest)
            if error is CancellationError { throw error }
            throw ConvertError(lower.hasSuffix(".rar") ? "ما قدرت فك هالـ RAR (نسخ RAR الجديدة أحياناً ما بتنفك على الماك)"
                                                      : "ما قدرت فك الملف — يمكن خربان أو عليه كلمة سر")
        }
    }

    /// Unpacks into a folder next to the archive.
    static func unpack(_ src: URL) async throws -> URL {
        let dest = uniqueFolder(Prefs.outputFolder(for: src), baseName(src))
        try await extract(src, into: dest)
        // If the archive held a single top-level folder, don't nest it twice.
        let items = (try? FileManager.default.contentsOfDirectory(at: dest, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        let visible = items.filter { !$0.lastPathComponent.hasPrefix(".") && $0.lastPathComponent != "__MACOSX" }
        if visible.count == 1, visible[0].hasDirectoryPath {
            let inner = uniqueFolder(dest.deletingLastPathComponent(), visible[0].lastPathComponent + " ")
            try? FileManager.default.moveItem(at: visible[0], to: inner)
            try? FileManager.default.removeItem(at: dest)
            let final = uniqueFolder(inner.deletingLastPathComponent(), visible[0].lastPathComponent)
            try? FileManager.default.moveItem(at: inner, to: final)
            return final
        }
        return dest
    }

    /// Converts one archive format to another (via a temporary unpack).
    static func repack(_ src: URL, as kind: String) async throws -> URL {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dawwar-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try await extract(src, into: tmp)
        let dir = Prefs.outputFolder(for: src)
        var out = dir.appendingPathComponent(baseName(src) + "." + kind)
        var n = 2
        while FileManager.default.fileExists(atPath: out.path) { out = dir.appendingPathComponent("\(baseName(src)) \(n).\(kind)"); n += 1 }
        if kind == "zip" {
            try await Converter.run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", tmp.path, out.path])
        } else {
            try await Converter.run("/usr/bin/tar", ["-czf", out.path, "-C", tmp.path, "."])
        }
        return out
    }
}

// MARK: - Subtitles (SRT ⇄ VTT, plain text, timing shift)

enum Subtitles {
    /// Arabic subtitles in the wild are very often Windows-1256, not UTF-8.
    static let windowsArabic = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.windowsArabic.rawValue)))

    struct Cue { var start: Double; var end: Double; var text: String }

    static func parse(_ url: URL) throws -> [Cue] {
        guard var raw = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: windowsArabic))
                ?? (try? String(contentsOf: url, encoding: .isoLatin1)) else {
            throw ConvertError("ما قدرت اقرأ ملف الترجمة")
        }
        raw = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var cues: [Cue] = []
        for block in raw.components(separatedBy: "\n\n") {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let i = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[i].components(separatedBy: "-->")
            guard parts.count == 2, let s = time(parts[0]),
                  let e = time(parts[1].trimmingCharacters(in: .whitespaces).components(separatedBy: " ")[0]) else { continue }
            let text = lines[(i + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { cues.append(Cue(start: s, end: e, text: text)) }
        }
        if cues.isEmpty { throw ConvertError("ما لقيت ولا سطر ترجمة بالملف") }
        return cues
    }

    /// "01:02:03,456" · "02:03.456" · "01:02:03.456"
    static func time(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let p = t.split(separator: ":").map(String.init)
        guard (2...3).contains(p.count) else { return nil }
        let nums = p.compactMap(Double.init)
        guard nums.count == p.count else { return nil }
        return nums.count == 3 ? nums[0] * 3600 + nums[1] * 60 + nums[2] : nums[0] * 60 + nums[1]
    }

    static func stamp(_ t: Double, comma: Bool) -> String {
        let ms = Int((max(t, 0) * 1000).rounded())
        return String(format: "%02d:%02d:%02d%@%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, comma ? "," : ".", ms % 1000)
    }

    static func render(_ cues: [Cue], ext: String) -> String {
        switch ext {
        case "vtt":
            return "WEBVTT\n\n" + cues.map { "\(stamp($0.start, comma: false)) --> \(stamp($0.end, comma: false))\n\($0.text)" }
                .joined(separator: "\n\n") + "\n"
        case "txt":
            return cues.map { $0.text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression) }
                .joined(separator: "\n") + "\n"
        default:
            return cues.enumerated().map { "\($0.offset + 1)\n\(stamp($0.element.start, comma: true)) --> \(stamp($0.element.end, comma: true))\n\($0.element.text)" }
                .joined(separator: "\n\n") + "\n"
        }
    }

    static func convert(_ src: URL, to ext: String) throws -> URL {
        let out = Converter.outputURL(for: src, ext: ext)
        try render(try parse(src), ext: ext).write(to: out, atomically: true, encoding: .utf8)
        return out
    }

    /// Positive = subtitles appear later; negative = earlier.
    static func shift(_ src: URL, by seconds: Double) throws -> URL {
        let cues = try parse(src).map { Cue(start: max(0, $0.start + seconds), end: max(0, $0.end + seconds), text: $0.text) }
        let ext = src.pathExtension.lowercased() == "vtt" ? "vtt" : "srt"
        let sign = seconds > 0 ? "+" : "−"
        let amount = abs(seconds) == 0.5 ? "½" : "\(Int(abs(seconds)))"
        let out = Converter.outputURL(for: src, ext: ext, suffix: " (\(sign)\(amount)ث)")
        try render(cues, ext: ext).write(to: out, atomically: true, encoding: .utf8)
        return out
    }
}
