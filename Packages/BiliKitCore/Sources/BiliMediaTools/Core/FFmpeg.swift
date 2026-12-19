import Foundation

public enum FFmpegError: LocalizedError, Sendable {
    case notFound
    case failed(exitCode: Int32, message: String)

    public var errorDescription: String? {
        switch self {
        case .notFound:
            return "未找到 ffmpeg。B 站下载需要用它把分离的音视频分片合并成可播放的 MP4，请先执行 brew install ffmpeg"
        case .failed(let code, let message):
            return "ffmpeg 处理失败（退出码 \(code)）：\(message)"
        }
    }
}

/// 调用本机 ffmpeg 做无损转封装：DASH 音视频分片合并、durl 分段拼接。
public enum FFmpeg {
    public static func locate() -> String? {
        if let env = ProcessInfo.processInfo.environment["BILIKIT_SWIPE_FFMPEG"], !env.isEmpty,
            FileManager.default.isExecutableFile(atPath: env)
        {
            return env
        }
        let candidates = [
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/usr/bin/ffmpeg",
            "/opt/local/bin/ffmpeg"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    public static var isAvailable: Bool { locate() != nil }

    /// 把 DASH 的视频分片与音频分片无损转封装为普通 MP4（faststart，可直接拖进任何播放器）。
    public static func mergeDASH(video: URL, audio: URL?, output: URL) async throws {
        guard let exe = locate() else { throw FFmpegError.notFound }
        var args = ["-y", "-loglevel", "error", "-i", video.path]
        if let audio {
            args += ["-i", audio.path, "-map", "0:v:0", "-map", "1:a:0", "-c", "copy"]
        } else {
            args += ["-map", "0:v:0", "-c", "copy"]
        }
        // 部分流是 Annex-B / 特殊时间戳，忽略元数据并补齐时间戳让输出更通用
        args += ["-movflags", "+faststart", "-ignore_unknown", output.path]
        try await run(exe, args)
    }

    /// durl 多段（flv/mp4）顺序拼接为单个 MP4。
    public static func concat(segments: [URL], output: URL, workDirectory: URL) async throws {
        guard let exe = locate() else { throw FFmpegError.notFound }
        let listURL = workDirectory.appendingPathComponent("concat.txt")
        let lines = segments.map {
            "file '\($0.path.replacingOccurrences(of: "'", with: "'\\''"))'"
        }.joined(separator: "\n")
        try lines.write(to: listURL, atomically: true, encoding: .utf8)
        let args = [
            "-y", "-loglevel", "error", "-f", "concat", "-safe", "0", "-i", listURL.path, "-c",
            "copy", "-movflags", "+faststart", output.path
        ]
        try await run(exe, args)
    }

    /// 把不兼容的音频（如 fLaC）转成 AAC，视频流原样复制。
    public static func transcodeAudioToAAC(video: URL, audio: URL, output: URL) async throws {
        guard let exe = locate() else { throw FFmpegError.notFound }
        let args = [
            "-y", "-loglevel", "error", "-i", video.path, "-i", audio.path,
            "-map", "0:v:0", "-map", "1:a:0", "-c:v", "copy", "-c:a", "aac", "-b:a", "320k",
            "-movflags", "+faststart", output.path
        ]
        try await run(exe, args)
    }

    public static func run(_ executable: String, _ args: [String]) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        let errPipe = Pipe()
        let outPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = outPipe
        let errHandle = errPipe.fileHandleForReading
        let outHandle = outPipe.fileHandleForReading
        // 先把两个管道异步读空再等进程退出：管道缓冲满时子进程会阻塞在写端，先等退出会死锁。
        async let errBytes = errHandle.readToEnd()
        async let outBytes = outHandle.readToEnd()
        try process.run()
        let (errData, _) = try await (errBytes, outBytes)
        process.waitUntilExit()
        if process.terminationStatus == 0 { return }
        let errText = (errData.flatMap { String(data: $0, encoding: .utf8) } ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = String(errText.suffix(600))
        throw FFmpegError.failed(
            exitCode: process.terminationStatus,
            message: tail.isEmpty ? "未知错误" : tail
        )
    }
}
