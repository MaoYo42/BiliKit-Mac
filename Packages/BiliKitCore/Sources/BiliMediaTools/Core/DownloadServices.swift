import Foundation

public struct MediaProgress: Sendable, Hashable {
    /// 0...1 的总体进度。
    public let fraction: Double
    /// 当前阶段的中文描述（下载视频 / 下载音频 / 转封装合并 / 下载图片…）。
    public let stage: String
    public let receivedBytes: Int64
    public let totalBytes: Int64?

    public init(fraction: Double, stage: String, receivedBytes: Int64 = 0, totalBytes: Int64? = nil)
    {
        self.fraction = fraction
        self.stage = stage
        self.receivedBytes = receivedBytes
        self.totalBytes = totalBytes
    }
}

public enum DownloadError: LocalizedError, Sendable {
    case noStream
    case noPlayURL

    public var errorDescription: String? {
        switch self {
        case .noStream: return "没有可下载的视频流（可能需要登录或有权限限制）"
        case .noPlayURL: return "没有解析到无水印播放地址"
        }
    }
}

// MARK: - 哔哩哔哩下载

public enum BiliDownloader {
    /// 选择视频流：优先用户指定画质，其次最高画质；同画质下 AVC > HEVC > AV1（兼容性优先）。
    public static func pickVideoStream(
        from streams: [BiliStream],
        preferredQuality: Int?
    ) -> BiliStream? {
        guard !streams.isEmpty else { return nil }
        var pool = streams
        if let preferredQuality, streams.contains(where: { $0.id == preferredQuality }) {
            pool = streams.filter { $0.id == preferredQuality }
        }
        func codecRank(_ s: BiliStream) -> Int {
            if s.isAVC { return 0 }
            if s.isHEVC { return 1 }
            if s.isAV1 { return 2 }
            return 3
        }
        return pool.sorted { lhs, rhs in
            if lhs.id != rhs.id { return lhs.id > rhs.id }
            if codecRank(lhs) != codecRank(rhs) { return codecRank(lhs) < codecRank(rhs) }
            return lhs.bandwidth > rhs.bandwidth
        }.first
    }

    /// 选择音频流：优先 AAC，其次 Dolby E-AC-3 / AC-3，最后 fLaC；同类按码率从高到低。
    public static func pickAudioStream(from streams: [BiliStream]) -> BiliStream? {
        func rank(_ s: BiliStream) -> Int {
            let c = s.codecs.lowercased()
            if c.hasPrefix("mp4a") { return 0 }
            if c.hasPrefix("ec-3") { return 1 }
            if c.hasPrefix("ac-3") { return 2 }
            if c.contains("flac") { return 3 }
            return 4
        }
        return streams.sorted { lhs, rhs in
            if rank(lhs) != rank(rhs) { return rank(lhs) < rank(rhs) }
            return lhs.bandwidth > rhs.bandwidth
        }.first
    }

    /// 下载一个 B 站视频（选定分 P 与画质），自动下载音视频分片并无损合并为可播放的 MP4。
    /// - Returns: 最终输出文件 URL。
    public static func download(
        client: BiliClient,
        video: BiliVideoInfo,
        page: BiliPage,
        preferredQuality: Int?,
        outputDirectory: URL,
        onProgress: @escaping @Sendable (MediaProgress) -> Void
    ) async throws -> URL {
        onProgress(MediaProgress(fraction: 0.01, stage: "获取播放地址"))
        let playInfo = try await client.fetchPlayInfo(bvid: video.bvid, cid: page.cid)

        let fm = FileManager.default
        let workDir = SupportPaths.tempDirectory().appendingPathComponent(
            "bili-\(UUID().uuidString)",
            isDirectory: true
        )
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        let headers = [
            "User-Agent": BiliClient.userAgent,
            "Referer": "https://www.bilibili.com/",
            "Origin": "https://www.bilibili.com"
        ]

        let baseName =
            video.pages.count > 1
            ? "\(video.title) - P\(page.page) \(page.part)"
            : video.title
        let filename = SupportPaths.sanitizeFilename(baseName) + ".mp4"
        try fm.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let finalURL = SupportPaths.uniqueURL(outputDirectory.appendingPathComponent(filename))

        if playInfo.hasDash {
            guard
                let videoStream = pickVideoStream(
                    from: playInfo.videoStreams,
                    preferredQuality: preferredQuality
                )
            else {
                throw DownloadError.noStream
            }
            let audioStream = pickAudioStream(from: playInfo.audioStreams)

            let throttle = ProgressThrottle()
            let videoURL = workDir.appendingPathComponent("video.m4s")
            _ = try await MediaDownload.download(
                urls: videoStream.allURLs,
                headers: headers,
                destination: videoURL
            ) { p in
                guard throttle.shouldEmit(force: p.fraction == 1) else { return }
                onProgress(
                    MediaProgress(
                        fraction: 0.05 + 0.55 * (p.fraction ?? 0),
                        stage: "下载视频",
                        receivedBytes: p.receivedBytes,
                        totalBytes: p.totalBytes
                    )
                )
            }

            var audioURL: URL?
            if let audioStream {
                let target = workDir.appendingPathComponent("audio.m4s")
                _ = try await MediaDownload.download(
                    urls: audioStream.allURLs,
                    headers: headers,
                    destination: target
                ) { p in
                    guard throttle.shouldEmit(force: p.fraction == 1) else { return }
                    onProgress(
                        MediaProgress(
                            fraction: 0.6 + 0.25 * (p.fraction ?? 0),
                            stage: "下载音频",
                            receivedBytes: p.receivedBytes,
                            totalBytes: p.totalBytes
                        )
                    )
                }
                audioURL = target
            }

            onProgress(
                MediaProgress(
                    fraction: 0.88,
                    stage: audioStream.map { $0.codecs.lowercased().contains("flac") } == true
                        ? "转码合并为 MP4" : "无损合并为 MP4"
                )
            )
            if let audioURL {
                if audioStream?.codecs.lowercased().contains("flac") == true {
                    try await FFmpeg.transcodeAudioToAAC(
                        video: videoURL,
                        audio: audioURL,
                        output: finalURL
                    )
                } else {
                    try await FFmpeg.mergeDASH(video: videoURL, audio: audioURL, output: finalURL)
                }
            } else {
                try await FFmpeg.mergeDASH(video: videoURL, audio: nil, output: finalURL)
            }
        } else {
            // 无 DASH（老旧视频 / 番剧）：下载 durl 分段后顺序拼接
            var segments: [URL] = []
            for (index, segment) in playInfo.durlSegments.enumerated() {
                try Task.checkCancellation()
                let target = workDir.appendingPathComponent("seg-\(index).m4s")
                let fractionBase = Double(index) / Double(max(1, playInfo.durlSegments.count))
                _ = try await MediaDownload.download(
                    urls: [segment.url] + segment.backupURLs,
                    headers: headers,
                    destination: target
                ) { p in
                    let sub = p.fraction ?? 0
                    onProgress(
                        MediaProgress(
                            fraction: 0.05 + 0.75
                                * (fractionBase + sub / Double(max(1, playInfo.durlSegments.count))),
                            stage: "下载分段 \(index + 1)/\(playInfo.durlSegments.count)",
                            receivedBytes: p.receivedBytes,
                            totalBytes: p.totalBytes
                        )
                    )
                }
                segments.append(target)
            }
            onProgress(MediaProgress(fraction: 0.88, stage: "拼接分段为 MP4"))
            try await FFmpeg.concat(segments: segments, output: finalURL, workDirectory: workDir)
        }

        guard fm.fileExists(atPath: finalURL.path),
            ((try? fm.attributesOfItem(atPath: finalURL.path)[.size] as? NSNumber)?.int64Value ?? 0)
                > 0
        else {
            throw FFmpegError.failed(exitCode: -1, message: "合并后的文件不存在或为空")
        }
        onProgress(MediaProgress(fraction: 1.0, stage: "已完成"))
        return finalURL
    }
}

// MARK: - 抖音下载

public enum DouyinDownloader {
    /// 下载抖音作品：视频保存为无水印 MP4；图文作品下载全部图片到同名子文件夹。
    public static func download(
        client: DouyinClient,
        item: DouyinItem,
        outputDirectory: URL,
        onProgress: @escaping @Sendable (MediaProgress) -> Void
    ) async throws -> [URL] {
        onProgress(MediaProgress(fraction: 0.02, stage: "解析无水印地址"))
        let resolved = try await client.resolveShare(awemeID: item.id)
        let fm = FileManager.default
        try fm.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let baseName = SupportPaths.sanitizeFilename("\(item.authorName) - \(item.desc)")
        let headers = [
            "User-Agent": DouyinClient.mobileUserAgent,
            "Referer": "https://www.iesdouyin.com/"
        ]

        if resolved.isImagePost && !resolved.imageURLs.isEmpty {
            let folder = SupportPaths.uniqueURL(
                outputDirectory.appendingPathComponent(baseName, isDirectory: true)
            )
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            var files: [URL] = []
            let total = resolved.imageURLs.count
            for (index, urlString) in resolved.imageURLs.enumerated() {
                try Task.checkCancellation()
                let pathExtension = URL(string: urlString)?.pathExtension ?? ""
                let ext = pathExtension.isEmpty ? "jpg" : pathExtension
                let target = folder.appendingPathComponent(
                    String(format: "%02d.%@", index + 1, ext)
                )
                let throttle = ProgressThrottle()
                _ = try await MediaDownload.download(
                    urls: [urlString],
                    headers: headers,
                    destination: target
                ) { p in
                    guard throttle.shouldEmit(force: p.fraction == 1) else { return }
                    let fraction = (Double(index) + (p.fraction ?? 0)) / Double(total)
                    onProgress(
                        MediaProgress(
                            fraction: fraction,
                            stage: "下载图片 \(index + 1)/\(total)",
                            receivedBytes: p.receivedBytes,
                            totalBytes: p.totalBytes
                        )
                    )
                }
                files.append(target)
            }
            onProgress(MediaProgress(fraction: 1.0, stage: "已完成"))
            return files
        }

        guard let playURL = resolved.playURL, !playURL.isEmpty else {
            throw DownloadError.noPlayURL
        }
        let target = SupportPaths.uniqueURL(
            outputDirectory.appendingPathComponent(baseName + ".mp4")
        )
        let throttle = ProgressThrottle()
        _ = try await MediaDownload.download(urls: [playURL], headers: headers, destination: target)
        { p in
            guard throttle.shouldEmit(force: p.fraction == 1) else { return }
            onProgress(
                MediaProgress(
                    fraction: 0.05 + 0.95 * (p.fraction ?? 0),
                    stage: "下载视频",
                    receivedBytes: p.receivedBytes,
                    totalBytes: p.totalBytes
                )
            )
        }
        onProgress(MediaProgress(fraction: 1.0, stage: "已完成"))
        return [target]
    }
}
