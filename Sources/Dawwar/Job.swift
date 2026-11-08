import AVFoundation
import Foundation

/// Progress + cancellation plumbing shared by every converter.
/// AppModel installs `report` as a task-local around each job; converters call `Job.progress(...)`.
enum Job {
    @TaskLocal static var report: (@Sendable (Double) -> Void)?

    static func progress(_ p: Double) { report?(min(max(p, 0), 1)) }

    static func checkCancelled() throws { if Task.isCancelled { throw CancellationError() } }
}

final class CancelFlag: @unchecked Sendable {
    var cancelled = false
}

/// Thread-safe text buffer for a running process's output.
final class OutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
}

extension Converter {
    /// Runs a command-line tool. Cancelling the task terminates it; ffmpeg runs report progress.
    @discardableResult
    static func run(_ tool: String, _ args: [String]) async throws -> String {
        let isFFmpeg = tool.hasSuffix("/ffmpeg")
        var args = args
        if isFFmpeg {
            // Needs "info" to print the Duration line, plus machine-readable progress on stdout.
            if let i = args.firstIndex(of: "-loglevel"), i + 1 < args.count { args[i + 1] = "info" }
            args.insert(contentsOf: ["-nostats", "-progress", "pipe:1"], at: 0)
        }
        try Job.checkCancelled()
        let p = Process()
        let cancelled = CancelFlag()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardError = pipe
        p.standardOutput = pipe
        let buffer = OutputBuffer()
        let report = Job.report
        let total = OutputBuffer()   // holds parsed duration (seconds) as text, set once

        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            buffer.append(d)
            guard isFFmpeg, let report else { return }
            let chunk = String(decoding: d, as: UTF8.self)
            if total.text.isEmpty, let r = chunk.range(of: #"Duration: (\d+):(\d+):(\d+\.\d+)"#, options: .regularExpression) {
                let parts = chunk[r].dropFirst(10).split(separator: ":").compactMap { Double($0) }
                if parts.count == 3 { total.append(Data(String(parts[0] * 3600 + parts[1] * 60 + parts[2]).utf8)) }
            }
            if let dur = Double(total.text), dur > 0 {
                for line in chunk.split(separator: "\n") where line.hasPrefix("out_time_us=") {
                    if let us = Double(line.dropFirst(12)) { report(min(max(us / 1_000_000 / dur, 0), 1)) }
                }
            }
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
                p.terminationHandler = { proc in
                    pipe.fileHandleForReading.readabilityHandler = nil
                    buffer.append(pipe.fileHandleForReading.readDataToEndOfFile())
                    let out = buffer.text
                    if cancelled.cancelled || proc.terminationReason == .uncaughtSignal {
                        cont.resume(throwing: CancellationError()); return
                    }
                    if proc.terminationStatus == 0 { cont.resume(returning: out) }
                    else {
                        let lines = out.split(separator: "\n").filter { !$0.contains("=") }
                        cont.resume(throwing: ConvertError("فشل التحويل: \(lines.suffix(2).joined(separator: " "))"))
                    }
                }
                do { try p.run() } catch { cont.resume(throwing: error) }
            }
        } onCancel: {
            cancelled.cancelled = true
            if p.isRunning { p.terminate() }
        }
    }

    /// AVAssetExportSession export with live progress and cancellation; removes partial output on failure.
    static func exportTracked(_ session: AVAssetExportSession, to out: URL, as type: AVFileType) async throws {
        let report = Job.report
        let monitor = Task {
            for await state in session.states(updateInterval: 0.1) {
                if case .exporting(let progress) = state { report?(progress.fractionCompleted) }
            }
        }
        defer { monitor.cancel() }
        do {
            try await withTaskCancellationHandler {
                try await session.export(to: out, as: type)
            } onCancel: {
                session.cancelExport()
            }
            try Job.checkCancelled()
        } catch {
            try? FileManager.default.removeItem(at: out)
            throw Task.isCancelled ? CancellationError() : error
        }
    }
}
