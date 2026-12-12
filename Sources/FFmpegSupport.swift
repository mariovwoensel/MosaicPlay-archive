import AppKit
import AVFoundation
import CryptoKit
import Foundation
import UniformTypeIdentifiers

// MARK: - Optional External FFmpeg Support

enum FFmpegError: LocalizedError {
    case notInstalled
    case cancelled
    case conversionFailed(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled:
            return "FFmpeg is not installed."
        case .cancelled:
            return "Video conversion was cancelled."
        case .conversionFailed(let detail):
            return detail.isEmpty ? "FFmpeg could not convert this video." : detail
        }
    }
}

/// Thread-safe holder for terminating an active FFmpeg subprocess on Task cancellation.
final class FFmpegProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    func set(_ proc: Process) {
        lock.lock()
        let shouldKill = cancelled
        process = proc
        lock.unlock()
        if shouldKill && proc.isRunning {
            proc.terminate()
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let proc = process
        lock.unlock()
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }
}

enum FFmpegTranscoder {
    static let customPathDefaultsKey = "MosaicPlayCustomFFmpegPath"

    static var appSupportBinFFmpegPath: String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent(AppConstants.appName, isDirectory: true)
            .appendingPathComponent("bin/ffmpeg")
            .path
    }

    static var cacheDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Caches")
        return base
            .appendingPathComponent(AppConstants.appName, isDirectory: true)
            .appendingPathComponent("Transcoded", isDirectory: true)
    }

    /// Searches trusted, fixed filesystem locations (plus user-configured path) for an executable `ffmpeg` binary.
    static func locateFFmpeg(customPathOverride: String? = nil) -> String? {
        var candidates: [String] = []
        if let override = customPathOverride, !override.isEmpty {
            candidates.append(override)
        } else if let saved = UserDefaults.standard.string(forKey: customPathDefaultsKey), !saved.isEmpty {
            candidates.append(saved)
        }
        candidates.append(contentsOf: [
            appSupportBinFFmpegPath,
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/opt/local/bin/ffmpeg",
            "/usr/bin/ffmpeg"
        ])

        let fm = FileManager.default
        for path in candidates {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: path, isDirectory: &isDir),
               !isDir.boolValue,
               fm.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    /// Runs `ffmpeg -version` directly (no shell) to validate the binary and read its version banner.
    static func readVersion(at ffmpegPath: String) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpegPath)
        proc.arguments = ["-nostdin", "-version"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            guard let text = String(data: data, encoding: .utf8) else { return nil }
            return text.split(separator: "\n").first.map(String.init)
        } catch {
            return nil
        }
    }

    /// Computes a deterministic SHA-256 cache key from path, file size, and modification date.
    static func cacheKey(for sourcePath: String) -> String {
        let fm = FileManager.default
        var fingerprint = sourcePath
        if let attrs = try? fm.attributesOfItem(atPath: sourcePath) {
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            fingerprint += "|\(size)|\(Int64(mtime))"
        }
        let digest = SHA256.hash(data: Data(fingerprint.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    static func cachedPlayableURL(for sourcePath: String) -> URL? {
        let url = cacheDirectory.appendingPathComponent("\(cacheKey(for: sourcePath)).mp4")
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber,
           size.int64Value > 1024 {
            // Touch access/modification date so frequently used clips stay cached
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            return url
        }
        return nil
    }

    /// Removes cached files older than `maxAgeDays` and keeps total cache under `maxTotalBytes`.
    static func pruneCache(maxAgeDays: Double = 7, maxTotalBytes: Int64 = 2 * 1024 * 1024 * 1024) {
        let fm = FileManager.default
        let dir = cacheDirectory
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let cutoff = Date().addingTimeInterval(-maxAgeDays * 86400)
        var kept: [(url: URL, size: Int64, date: Date)] = []

        for url in urls {
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let mdate = vals?.contentModificationDate ?? Date.distantPast
            let size = Int64(vals?.fileSize ?? 0)
            if mdate < cutoff || url.lastPathComponent.hasSuffix(".part.mp4") {
                try? fm.removeItem(at: url)
            } else {
                kept.append((url, size, mdate))
            }
        }

        // Oldest first if exceeding total cache budget
        kept.sort { $0.date < $1.date }
        var total = kept.reduce(Int64(0)) { $0 + $1.size }
        for item in kept where total > maxTotalBytes {
            try? fm.removeItem(at: item.url)
            total -= item.size
        }
    }

    static func cacheStats() -> (fileCount: Int, totalBytes: Int64) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return (0, 0) }
        var total: Int64 = 0
        for u in urls {
            let sz = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Int64(sz)
        }
        return (urls.count, total)
    }

    @discardableResult
    static func clearCache() -> Int {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) else { return 0 }
        var removed = 0
        for u in urls {
            if (try? fm.removeItem(at: u)) != nil { removed += 1 }
        }
        return removed
    }

    /// Converts/remuxes an unsupported video container or codec into a cached AVFoundation-playable `.mp4`.
    /// Security: invokes FFmpeg directly without a shell and enforces `-protocol_whitelist file,pipe` (local files only).
    static func convertToPlayableMP4(sourcePath: String, ffmpegPath: String) async throws -> URL {
        if let existing = cachedPlayableURL(for: sourcePath) {
            return existing
        }

        let fm = FileManager.default
        try fm.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        let finalURL = cacheDirectory.appendingPathComponent("\(cacheKey(for: sourcePath)).mp4")
        let partURL = cacheDirectory.appendingPathComponent("\(cacheKey(for: sourcePath))-\(UUID().uuidString).part.mp4")

        defer {
            if fm.fileExists(atPath: partURL.path) {
                try? fm.removeItem(at: partURL)
            }
        }

        let baseArgs = [
            "-nostdin",
            "-y",
            "-loglevel", "error",
            "-protocol_whitelist", "file,pipe",
            "-i", sourcePath,
            "-map", "0:v:0",
            "-map", "0:a:0?"
        ]

        // 1) Fast lossless remux (works instantly for H.264/HEVC inside .mkv/.ts/.flv)
        let remuxArgs = baseArgs + [
            "-c:v", "copy",
            "-c:a", "aac",
            "-b:a", "192k",
            "-movflags", "+faststart",
            partURL.path
        ]

        if try await runAndValidate(ffmpegPath: ffmpegPath, arguments: remuxArgs, outputURL: partURL) {
            try finalizeCacheFile(partURL: partURL, finalURL: finalURL)
            pruneCache()
            return finalURL
        }

        // 2) Apple Silicon hardware-accelerated VideoToolbox H.264 transcode (.webm VP9, .avi, .wmv, etc.)
        let vtArgs = baseArgs + [
            "-c:v", "h264_videotoolbox",
            "-q:v", "68",
            "-pix_fmt", "yuv420p",
            "-c:a", "aac",
            "-b:a", "192k",
            "-movflags", "+faststart",
            partURL.path
        ]

        if try await runAndValidate(ffmpegPath: ffmpegPath, arguments: vtArgs, outputURL: partURL) {
            try finalizeCacheFile(partURL: partURL, finalURL: finalURL)
            pruneCache()
            return finalURL
        }

        // 3) Software libx264 fallback with even-dimension guard for exotic inputs
        let swArgs = baseArgs + [
            "-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2",
            "-c:v", "libx264",
            "-preset", "veryfast",
            "-crf", "20",
            "-pix_fmt", "yuv420p",
            "-c:a", "aac",
            "-b:a", "192k",
            "-movflags", "+faststart",
            partURL.path
        ]

        let (ok, errText) = try await runProcess(ffmpegPath: ffmpegPath, arguments: swArgs)
        if ok, await isAVFoundationPlayable(url: partURL) {
            try finalizeCacheFile(partURL: partURL, finalURL: finalURL)
            pruneCache()
            return finalURL
        }

        throw FFmpegError.conversionFailed(errText)
    }

    private static func finalizeCacheFile(partURL: URL, finalURL: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: finalURL.path) {
            try? fm.removeItem(at: finalURL)
        }
        try fm.moveItem(at: partURL, to: finalURL)
    }

    private static func runAndValidate(ffmpegPath: String, arguments: [String], outputURL: URL) async throws -> Bool {
        let (ok, _) = try await runProcess(ffmpegPath: ffmpegPath, arguments: arguments)
        guard ok else { return false }
        return await isAVFoundationPlayable(url: outputURL)
    }

    private static func runProcess(ffmpegPath: String, arguments: [String]) async throws -> (Bool, String) {
        try Task.checkCancellation()
        let box = FFmpegProcessBox()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: ffmpegPath)
                    proc.arguments = arguments
                    let errPipe = Pipe()
                    proc.standardOutput = FileHandle.nullDevice
                    proc.standardError = errPipe

                    box.set(proc)
                    do {
                        try proc.run()
                        proc.waitUntilExit()
                        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                        let errText = String(data: errData, encoding: .utf8)?
                            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        if Task.isCancelled {
                            continuation.resume(throwing: FFmpegError.cancelled)
                        } else {
                            continuation.resume(returning: (proc.terminationStatus == 0, errText))
                        }
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            box.cancel()
        }
    }

    private static func isAVFoundationPlayable(url: URL) async -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let asset = AVURLAsset(url: url)
        do {
            let (playable, tracks) = try await asset.load(.isPlayable, .tracks)
            guard playable else { return false }
            for track in tracks where track.mediaType == .video {
                let sz = try await track.load(.naturalSize)
                if sz.width > 0 && sz.height > 0 {
                    return true
                }
            }
            return false
        } catch {
            return false
        }
    }
}

// MARK: - Native FFmpeg Setup / Status Dialog

@MainActor
enum FFmpegDialog {
    /// Shows FFmpeg installation status, setup instructions, binary picker, and cache controls.
    /// Returns `true` if the user newly located/configured a valid FFmpeg binary.
    @discardableResult
    static func show(missingFormatHint: String? = nil, appIcon: NSImage?) -> Bool {
        let detectedPath = FFmpegTranscoder.locateFFmpeg()
        let alert = NSAlert()
        alert.alertStyle = .informational
        if let appIcon { alert.icon = appIcon }

        if let ffmpegPath = detectedPath {
            let versionLine = FFmpegTranscoder.readVersion(at: ffmpegPath) ?? "Detected executable"
            let stats = FFmpegTranscoder.cacheStats()
            let mb = String(format: "%.1f MB", Double(stats.totalBytes) / (1024.0 * 1024.0))

            alert.messageText = "Optional FFmpeg Support: Active"
            alert.informativeText = """
            MosaicPlay plays .mp4, .mov, and .m4v natively, and automatically uses your installed FFmpeg to play .mkv, .webm, .avi, .wmv, .flv, .ts, and other formats.

            Binary: \(ffmpegPath)
            Version: \(versionLine)
            Converted Cache: \(stats.fileCount) file\(stats.fileCount == 1 ? "" : "s") (\(mb))
            """
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Change FFmpeg Location…")
            if stats.fileCount > 0 {
                alert.addButton(withTitle: "Clear Cache")
            }

            let resp = alert.runModal()
            if resp == .alertSecondButtonReturn {
                return pickCustomFFmpegBinary(appIcon: appIcon)
            } else if resp == .alertThirdButtonReturn {
                FFmpegTranscoder.clearCache()
            }
            return false
        } else {
            alert.messageText = missingFormatHint != nil
                ? "Install Optional FFmpeg to Play \(missingFormatHint!)"
                : "Optional FFmpeg Support: Not Installed"
            alert.informativeText = """
            MosaicPlay plays .mp4, .mov, .m4v, and .3gp natively with Apple AVFoundation.

            To also play .mkv, .webm, .avi, .wmv, .flv, .ts, and other formats, install FFmpeg via Homebrew in Terminal:
              brew install ffmpeg

            Or if you already downloaded a standalone ffmpeg binary, click "Locate ffmpeg…" below.
            """
            alert.addButton(withTitle: "Copy \"brew install ffmpeg\"")
            alert.addButton(withTitle: "Locate ffmpeg…")
            alert.addButton(withTitle: "OK")

            let resp = alert.runModal()
            if resp == .alertFirstButtonReturn {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString("brew install ffmpeg", forType: .string)
                return false
            } else if resp == .alertSecondButtonReturn {
                return pickCustomFFmpegBinary(appIcon: appIcon)
            }
            return false
        }
    }

    private static func pickCustomFFmpegBinary(appIcon: NSImage?) -> Bool {
        let panel = NSOpenPanel()
        panel.title = "Locate ffmpeg Executable"
        panel.prompt = "Select"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        if FileManager.default.fileExists(atPath: "/opt/homebrew/bin") {
            panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        }

        guard panel.runModal() == .OK, let url = panel.url else { return false }
        let path = url.path

        guard FileManager.default.isExecutableFile(atPath: path),
              let ver = FFmpegTranscoder.readVersion(at: path),
              ver.lowercased().contains("ffmpeg") else {
            let err = NSAlert()
            err.alertStyle = .warning
            if let appIcon { err.icon = appIcon }
            err.messageText = "Not a Valid FFmpeg Executable"
            err.informativeText = "The selected file could not be verified as an executable ffmpeg binary."
            err.addButton(withTitle: "OK")
            err.runModal()
            return false
        }

        UserDefaults.standard.set(path, forKey: FFmpegTranscoder.customPathDefaultsKey)
        return true
    }
}
