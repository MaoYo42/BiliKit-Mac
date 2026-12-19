import Foundation

public enum BiliError: LocalizedError, Sendable {
    case api(code: Int, message: String)
    case notFound
    case notLoggedIn
    case parsing(String)

    public var errorDescription: String? {
        switch self {
        case .api(let code, let message):
            switch code {
            case -403, -412: return "哔哩哔哩拒绝了请求（\(code)：\(message)），登录后再试或稍后重试"
            case -404: return "视频不存在或已下架（-404）"
            case 62002, 62004, 62012: return "该视频受权限限制，无法解析（\(code)）"
            default: return "哔哩哔哩接口返回错误 \(code)：\(message)"
            }
        case .notFound: return "没有识别到哔哩哔哩视频链接或 BV 号"
        case .notLoggedIn: return "尚未登录哔哩哔哩"
        case .parsing(let detail): return "哔哩哔哩数据解析失败：\(detail)"
        }
    }
}

// MARK: - 视频信息

public struct BiliPage: Codable, Hashable, Sendable, Identifiable {
    public let cid: Int
    public let page: Int
    public let part: String
    public let duration: Int
    public var id: Int { cid }

    public init(cid: Int, page: Int, part: String, duration: Int) {
        self.cid = cid
        self.page = page
        self.part = part
        self.duration = duration
    }
}

public struct BiliVideoInfo: Codable, Hashable, Sendable, Identifiable {
    public let bvid: String
    public let aid: Int
    public let cid: Int
    public let title: String
    public let desc: String
    public let ownerName: String
    public let ownerFace: String?
    public let cover: String
    public let duration: Int
    public let pages: [BiliPage]
    public var id: String { bvid }

    public init(
        bvid: String,
        aid: Int,
        cid: Int,
        title: String,
        desc: String,
        ownerName: String,
        ownerFace: String?,
        cover: String,
        duration: Int,
        pages: [BiliPage]
    ) {
        self.bvid = bvid
        self.aid = aid
        self.cid = cid
        self.title = title
        self.desc = desc
        self.ownerName = ownerName
        self.ownerFace = ownerFace
        self.cover = cover
        self.duration = duration
        self.pages = pages
    }
}

// MARK: - 播放地址（DASH / durl）

public struct BiliStream: Codable, Hashable, Sendable, Identifiable {
    public let id: Int
    public let codecid: Int
    public let codecs: String
    public let mimeType: String
    public let width: Int
    public let height: Int
    public let bandwidth: Int
    public let baseURL: String
    public let backupURLs: [String]

    public var identifier: String { "\(id)-\(codecid)-\(codecs)-\(bandwidth)" }
    public var allURLs: [String] { [baseURL] + backupURLs }
    public var isAVC: Bool { codecs.lowercased().hasPrefix("avc") || codecid == 7 }
    public var isHEVC: Bool {
        codecs.lowercased().hasPrefix("hev") || codecs.lowercased().hasPrefix("hvc")
            || codecid == 12
    }
    public var isAV1: Bool { codecs.lowercased().hasPrefix("av01") || codecid == 13 }
}

public struct BiliDurlSegment: Codable, Hashable, Sendable {
    public let url: String
    public let backupURLs: [String]
    public let lengthMs: Int
    public let size: Int
}

public struct BiliQualityOption: Codable, Hashable, Sendable, Identifiable {
    public let id: Int
    public let name: String
    public let available: Bool
    public var identifier: Int { id }

    public init(id: Int, name: String, available: Bool) {
        self.id = id
        self.name = name
        self.available = available
    }
}

public struct BiliPlayInfo: Codable, Hashable, Sendable {
    public let quality: Int
    public let videoStreams: [BiliStream]
    public let audioStreams: [BiliStream]
    public let qualities: [BiliQualityOption]
    public let durlSegments: [BiliDurlSegment]

    public var hasDash: Bool { !videoStreams.isEmpty }
}

// MARK: - 评论与图片

public struct BiliPicture: Codable, Hashable, Sendable {
    public let src: String
    public let width: Int
    public let height: Int

    public init(src: String, width: Int, height: Int) {
        self.src = src
        self.width = width
        self.height = height
    }
}

public struct BiliComment: Codable, Hashable, Sendable, Identifiable {
    public let rpid: Int64
    public let rootRpid: Int64?
    public let author: String
    public let message: String
    public let ctime: Int
    public let like: Int
    public let pictures: [BiliPicture]
    public let subCount: Int
    public let isSub: Bool

    public var id: Int64 { rpid }
}

public struct BiliCommentPage: Sendable {
    public let comments: [BiliComment]
    public let subComments: [Int64: [BiliComment]]
    public let nextOffset: String?
    public let isEnd: Bool
    public let allCount: Int
}

public struct BiliAccount: Codable, Hashable, Sendable {
    public let mid: Int64
    public let name: String
    public let face: String?
}

public struct BiliQRCode: Sendable, Hashable {
    public let url: String
    public let key: String
}

public enum BiliQRState: Sendable, Equatable {
    case waiting
    case scanned
    case expired
    case confirmed
}

// MARK: - 解析

public enum BiliParser {
    public static func qualityName(_ id: Int) -> String {
        switch id {
        case 127: return "8K 超高清"
        case 126: return "杜比视界"
        case 125: return "HDR 真彩"
        case 120: return "4K 超清"
        case 116: return "1080P 60帧"
        case 112: return "1080P+ 高码率"
        case 80: return "1080P 高清"
        case 74: return "720P 60帧"
        case 64: return "720P 高清"
        case 32: return "480P 清晰"
        case 16: return "360P 流畅"
        default: return "画质 \(id)"
        }
    }

    /// 从 `/x/web-interface/view` 的 data 解析视频信息。
    public static func videoInfo(fromView data: [String: Any]) -> BiliVideoInfo? {
        guard let bvid = data.string("bvid"), let aid = data.int("aid"), let cid = data.int("cid")
        else { return nil }
        let owner = data.dict("owner") ?? [:]
        let pages = data.dictArray("pages").compactMap { page -> BiliPage? in
            guard let pageCID = page.int("cid") else { return nil }
            return BiliPage(
                cid: pageCID,
                page: page.int("page") ?? 1,
                part: page.string("part") ?? "",
                duration: page.int("duration") ?? 0
            )
        }
        let cover = (data.string("pic") ?? "").normalizedImageURL()
        return BiliVideoInfo(
            bvid: bvid,
            aid: aid,
            cid: cid,
            title: data.string("title") ?? bvid,
            desc: data.string("desc") ?? "",
            ownerName: owner.string("name") ?? "UP主",
            ownerFace: owner.string("face")?.normalizedImageURL(),
            cover: cover,
            duration: data.int("duration") ?? 0,
            pages: pages.isEmpty
                ? [BiliPage(cid: cid, page: 1, part: "正片", duration: data.int("duration") ?? 0)]
                : pages
        )
    }

    /// 从 `/x/player/wbi/playurl` 的 data 解析 DASH 与 durl。
    public static func playInfo(fromPlayURL data: [String: Any]) -> BiliPlayInfo {
        var videoStreams: [BiliStream] = []
        var audioStreams: [BiliStream] = []
        var durlSegments: [BiliDurlSegment] = []

        if let dash = data.dict("dash") {
            for raw in dash.dictArray("video") {
                guard let stream = stream(from: raw) else { continue }
                videoStreams.append(stream)
            }
            for raw in dash.dictArray("audio") {
                guard let stream = stream(from: raw) else { continue }
                audioStreams.append(stream)
            }
            if let dolby = dash.dict("dolby"), let audio = dolby.dict("audio"),
                let stream = stream(from: audio)
            {
                audioStreams.append(stream)
            }
            if let flac = dash.dict("flac"), let audio = flac.dict("audio"),
                let stream = stream(from: audio)
            {
                audioStreams.append(stream)
            }
        }
        for raw in data.dictArray("durl") {
            guard let url = raw.string("url") ?? raw.string("base_url"), !url.isEmpty else {
                continue
            }
            let backups = (raw["backup_url"] as? [Any])?.compactMap { $0 as? String } ?? []
            durlSegments.append(
                BiliDurlSegment(
                    url: url,
                    backupURLs: backups,
                    lengthMs: raw.int("length") ?? 0,
                    size: raw.int("size") ?? 0
                )
            )
        }

        let quality = data.int("quality") ?? 0
        let ids =
            (data["accept_quality"] as? [Any])?.compactMap { ($0 as? NSNumber)?.intValue } ?? []
        let names = (data["accept_description"] as? [Any])?.compactMap { $0 as? String } ?? []
        let dashQualityIDs = Set(videoStreams.map { $0.id })
        var qualities: [BiliQualityOption] = []
        for (index, id) in ids.enumerated() {
            let name = index < names.count ? names[index] : qualityName(id)
            let available = dashQualityIDs.isEmpty ? true : dashQualityIDs.contains(id)
            qualities.append(BiliQualityOption(id: id, name: name, available: available))
        }
        if qualities.isEmpty {
            for id in dashQualityIDs.sorted(by: >) {
                qualities.append(BiliQualityOption(id: id, name: qualityName(id), available: true))
            }
        }
        return BiliPlayInfo(
            quality: quality,
            videoStreams: videoStreams,
            audioStreams: audioStreams,
            qualities: qualities,
            durlSegments: durlSegments
        )
    }

    private static func stream(from raw: [String: Any]) -> BiliStream? {
        let base = raw.string("baseUrl") ?? raw.string("base_url") ?? raw.string("url") ?? ""
        guard !base.isEmpty else { return nil }
        let backups =
            (raw["backupUrl"] as? [Any] ?? raw["backup_url"] as? [Any])?.compactMap {
                $0 as? String
            } ?? []
        return BiliStream(
            id: raw.int("id") ?? 0,
            codecid: raw.int("codecid") ?? 0,
            codecs: raw.string("codecs") ?? "",
            mimeType: raw.string("mimeType") ?? raw.string("mime_type") ?? "",
            width: raw.int("width") ?? 0,
            height: raw.int("height") ?? 0,
            bandwidth: raw.int("bandwidth") ?? 0,
            baseURL: base,
            backupURLs: backups
        )
    }

    // MARK: 评论

    /// 解析一条评论/回复字典。
    public static func comment(
        from raw: [String: Any],
        rootRpid: Int64?,
        isSub: Bool
    ) -> BiliComment? {
        guard let rpid = raw.int64("rpid") else { return nil }
        let member = raw.dict("member") ?? [:]
        let content = raw.dict("content") ?? [:]
        let pictures: [BiliPicture] = content.dictArray("pictures").compactMap { pic in
            guard let src = pic.string("img_src"), !src.isEmpty else { return nil }
            return BiliPicture(
                src: src.normalizedImageURL(),
                width: pic.int("img_width") ?? 0,
                height: pic.int("img_height") ?? 0
            )
        }
        return BiliComment(
            rpid: rpid,
            rootRpid: rootRpid,
            author: member.string("uname") ?? "bilibili 用户",
            message: content.string("message") ?? "",
            ctime: raw.int("ctime") ?? 0,
            like: raw.int("like") ?? 0,
            pictures: pictures,
            subCount: raw.int("rcount") ?? 0,
            isSub: isSub
        )
    }

    /// 解析 `/x/v2/reply/wbi/main` 的一页。
    public static func commentPage(fromMain data: [String: Any]) -> BiliCommentPage {
        var comments: [BiliComment] = []
        var seen = Set<Int64>()
        let roots = data.dictArray("top_replies") + data.dictArray("replies")
        var subComments: [Int64: [BiliComment]] = [:]
        for raw in roots {
            guard let root = comment(from: raw, rootRpid: nil, isSub: false) else { continue }
            if seen.contains(root.rpid) { continue }
            seen.insert(root.rpid)
            comments.append(root)
            let inline = raw.dictArray("replies").compactMap {
                comment(from: $0, rootRpid: root.rpid, isSub: true)
            }
            if !inline.isEmpty {
                subComments[root.rpid] = inline.filter { seen.insert($0.rpid).inserted }
            }
        }
        let cursor = data.dict("cursor") ?? [:]
        let pagination = cursor.dict("pagination_reply") ?? [:]
        let isEnd = cursor.bool("is_end") ?? true
        let nextOffset = pagination.string("next_offset")
        return BiliCommentPage(
            comments: comments,
            subComments: subComments,
            nextOffset: isEnd ? nil : nextOffset,
            isEnd: isEnd || nextOffset == nil,
            allCount: cursor.int("all_count") ?? 0
        )
    }

    /// 解析 `/x/v2/reply/reply` 的一页子回复。
    public static func subComments(fromReply data: [String: Any], rootRpid: Int64) -> [BiliComment]
    {
        data.dictArray("replies").compactMap { comment(from: $0, rootRpid: rootRpid, isSub: true) }
    }
}
