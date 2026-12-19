import Foundation

/// 评论区里的一张图片（附带来源评论信息，便于在界面里展示与命名）。
public struct CommentPictureItem: Hashable, Sendable, Identifiable {
    public let id: String
    public let url: String
    public let width: Int
    public let height: Int
    public let author: String
    public let commentText: String
    public let commentRpid: Int64
    public let rootRpid: Int64
    public let isSubComment: Bool

    public init(
        url: String,
        width: Int,
        height: Int,
        author: String,
        commentText: String,
        commentRpid: Int64,
        rootRpid: Int64,
        isSubComment: Bool
    ) {
        self.id = "\(commentRpid)-\(url)"
        self.url = url
        self.width = width
        self.height = height
        self.author = author
        self.commentText = commentText
        self.commentRpid = commentRpid
        self.rootRpid = rootRpid
        self.isSubComment = isSubComment
    }
}

public struct CommentScanResult: Sendable {
    public let pictures: [CommentPictureItem]
    public let commentsScanned: Int
    public let allCount: Int
    public let nextOffset: String?
    public let isEnd: Bool
}

/// 扫描 B 站视频评论区，收集主评论与楼中楼里的图片。
public enum CommentScanner {
    /// 扫描一页评论（并展开带图/高楼的楼中楼）。
    ///
    /// - Parameters:
    ///   - client: 已登录或匿名的 B 站客户端。
    ///   - oid: 视频 aid。
    ///   - mode: 3 = 热门（默认），2 = 最新。
    ///   - offset: 翻页游标，首页传空字符串。
    ///   - maxSubPages: 每条主评论最多拉取的楼中楼页数（每页 20 条）。
    /// - Returns: 本页收集到的图片与翻页状态。
    /// - Throws: 拉取评论失败时抛出 `BiliError`。
    public static func scanPage(
        client: BiliClient,
        oid: Int,
        mode: Int,
        offset: String,
        maxSubPages: Int = 3
    ) async throws -> CommentScanResult {
        let page = try await client.fetchCommentPage(oid: oid, mode: mode, offset: offset)
        var pictures: [CommentPictureItem] = []
        var seenPictureURLs = Set<String>()
        var commentsScanned = 0

        func appendPictures(of comment: BiliComment, rootRpid: Int64) {
            for pic in comment.pictures {
                let item = CommentPictureItem(
                    url: pic.src,
                    width: pic.width,
                    height: pic.height,
                    author: comment.author,
                    commentText: comment.message,
                    commentRpid: comment.rpid,
                    rootRpid: rootRpid,
                    isSubComment: comment.isSub
                )
                if seenPictureURLs.insert(item.url).inserted {
                    pictures.append(item)
                }
            }
        }

        for root in page.comments {
            commentsScanned += 1
            appendPictures(of: root, rootRpid: root.rpid)

            var subs = page.subComments[root.rpid] ?? []
            var seenSubIDs = Set(subs.map { $0.rpid })
            if root.subCount > subs.count {
                var pageIndex = 1
                while pageIndex <= maxSubPages && subs.count < root.subCount {
                    try Task.checkCancellation()
                    let more =
                        (try? await client.fetchSubReplies(
                            oid: oid,
                            root: root.rpid,
                            page: pageIndex
                        )) ?? []
                    if more.isEmpty { break }
                    for sub in more where seenSubIDs.insert(sub.rpid).inserted {
                        subs.append(sub)
                    }
                    if more.count < 20 { break }
                    pageIndex += 1
                }
            }
            for sub in subs {
                commentsScanned += 1
                appendPictures(of: sub, rootRpid: root.rpid)
            }
        }

        return CommentScanResult(
            pictures: pictures,
            commentsScanned: commentsScanned,
            allCount: page.allCount,
            nextOffset: page.nextOffset,
            isEnd: page.isEnd || page.comments.isEmpty
        )
    }
}

/// 下载收集到的评论图片（保留原图格式）。
public enum CommentImageDownloader {
    public static func download(
        items: [CommentPictureItem],
        to directory: URL,
        onProgress: @escaping @Sendable (MediaProgress) -> Void
    ) async throws -> [URL] {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var files: [URL] = []
        let headers = [
            "User-Agent": BiliClient.userAgent,
            "Referer": "https://www.bilibili.com/"
        ]
        let total = max(1, items.count)
        for (index, item) in items.enumerated() {
            try Task.checkCancellation()
            guard let url = URL(string: item.url) else { continue }
            let ext = url.pathExtension.isEmpty ? "jpg" : url.pathExtension
            let name = String(
                format: "%04d_%@_%@.%@",
                index + 1,
                String(item.rootRpid),
                String(item.commentRpid),
                ext
            )
            let target = SupportPaths.uniqueURL(directory.appendingPathComponent(name))
            let throttle = ProgressThrottle()
            do {
                _ = try await MediaDownload.download(
                    urls: [item.url],
                    headers: headers,
                    destination: target
                ) { p in
                    guard throttle.shouldEmit(force: p.fraction == 1) else { return }
                    let fraction = (Double(index) + (p.fraction ?? 0)) / Double(total)
                    onProgress(
                        MediaProgress(
                            fraction: fraction,
                            stage: "下载图片 \(index + 1)/\(items.count)",
                            receivedBytes: p.receivedBytes,
                            totalBytes: p.totalBytes
                        )
                    )
                }
                files.append(target)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // 单张失败不打断整批；界面按结果数量提示
                try? fm.removeItem(at: target)
            }
        }
        onProgress(MediaProgress(fraction: 1.0, stage: "已完成"))
        return files
    }
}
