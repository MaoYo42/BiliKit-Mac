import Foundation

public enum DouyinError: LocalizedError, Sendable {
    case blocked
    case notFound
    case parsing(String)

    public var errorDescription: String? {
        switch self {
        case .blocked:
            return "抖音暂时限制了这次推荐流请求（blocked）。稍等一会儿再试，或到「解析下载」粘贴视频链接并加入「我的列表」继续刷。"
        case .notFound:
            return "没有找到该抖音视频，链接可能已失效或作品已删除"
        case .parsing(let detail):
            return "抖音数据解析失败：\(detail)"
        }
    }
}

/// 抖音作品（视频或图文）。
///
/// 字段来自网页推荐流或分享页 `_ROUTER_DATA`。
public struct DouyinItem: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let desc: String
    public let authorName: String
    public let authorAvatar: String?
    public let coverURL: String?
    public let diggCount: Int
    public let commentCount: Int
    public let shareCount: Int
    public let collectCount: Int
    public let durationMs: Int
    public let width: Int
    public let height: Int
    public let isImagePost: Bool
    public let imageURLs: [String]
    public let musicTitle: String?
    /// 无水印播放地址（由分享页解析得到，带时效；为空时再次解析即可）。
    public let playURL: String?

    public init(
        id: String,
        desc: String,
        authorName: String,
        authorAvatar: String?,
        coverURL: String?,
        diggCount: Int,
        commentCount: Int,
        shareCount: Int,
        collectCount: Int,
        durationMs: Int,
        width: Int,
        height: Int,
        isImagePost: Bool,
        imageURLs: [String],
        musicTitle: String?,
        playURL: String?
    ) {
        self.id = id
        self.desc = desc
        self.authorName = authorName
        self.authorAvatar = authorAvatar
        self.coverURL = coverURL
        self.diggCount = diggCount
        self.commentCount = commentCount
        self.shareCount = shareCount
        self.collectCount = collectCount
        self.durationMs = durationMs
        self.width = width
        self.height = height
        self.isImagePost = isImagePost
        self.imageURLs = imageURLs
        self.musicTitle = musicTitle
        self.playURL = playURL
    }

    public var durationText: String {
        let seconds = max(0, durationMs / 1000)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    public func with(playURL: String?) -> DouyinItem {
        DouyinItem(
            id: id,
            desc: desc,
            authorName: authorName,
            authorAvatar: authorAvatar,
            coverURL: coverURL,
            diggCount: diggCount,
            commentCount: commentCount,
            shareCount: shareCount,
            collectCount: collectCount,
            durationMs: durationMs,
            width: width,
            height: height,
            isImagePost: isImagePost,
            imageURLs: imageURLs,
            musicTitle: musicTitle,
            playURL: playURL
        )
    }
}

/// 抖音数据结构解析（纯函数，输入为 JSONSerialization 得到的字典）。
public enum DouyinParser {
    /// 从推荐流响应解析作品列表。
    public static func items(fromFeed json: [String: Any]) -> [DouyinItem] {
        json.dictArray("aweme_list").compactMap { item(fromAweme: $0) }
    }

    /// 从单个 aweme 字典解析（推荐流与分享页共用）。
    public static func item(fromAweme dict: [String: Any]) -> DouyinItem? {
        guard let id = dict.string("aweme_id"), !id.isEmpty else { return nil }
        let video = dict.dict("video") ?? [:]
        let author = dict.dict("author") ?? [:]
        let stats = dict.dict("statistics") ?? [:]
        let music = dict.dict("music") ?? [:]

        let images: [String] = dict.dictArray("images").compactMap { firstURLString($0) }
        let playAddr = video.dict("play_addr") ?? [:]
        let rawPlay = firstURLString(playAddr) ?? ""
        let playURL = rawPlay.isEmpty ? nil : watermarkFree(rawPlay)

        var cover =
            (video.dict("cover").flatMap(firstURLString))
            ?? (dict.dict("cover").flatMap(firstURLString))
            ?? images.first

        if cover == nil, let origin = video.dict("origin_cover").flatMap(firstURLString) {
            cover = origin
        }

        let avatar =
            (author.dict("avatar_thumb").flatMap(firstURLString))
            ?? (author.dict("avatar_medium").flatMap(firstURLString))
            ?? (author.dict("avatar_larger").flatMap(firstURLString))

        let isImage = !images.isEmpty || (dict.int("aweme_type") == 68)

        return DouyinItem(
            id: id,
            desc: dict.string("desc") ?? "",
            authorName: author.string("nickname") ?? "抖音用户",
            authorAvatar: avatar,
            coverURL: cover,
            diggCount: stats.int("digg_count") ?? 0,
            commentCount: stats.int("comment_count") ?? 0,
            shareCount: stats.int("share_count") ?? 0,
            collectCount: stats.int("collect_count") ?? 0,
            durationMs: video.int("duration") ?? 0,
            width: video.int("width") ?? 0,
            height: video.int("height") ?? 0,
            isImagePost: isImage,
            imageURLs: images,
            musicTitle: music.string("title"),
            playURL: isImage ? nil : playURL
        )
    }

    /// 把分享页 playwm 地址替换为无水印的 play 地址。
    public static func watermarkFree(_ url: String) -> String {
        url.replacingOccurrences(of: "/playwm/", with: "/play/")
            .replacingOccurrences(of: "playwm", with: "play")
    }

    private static func firstURLString(_ dict: [String: Any]) -> String? {
        if let list = dict["url_list"] as? [String] {
            return list.first(where: { !$0.isEmpty })
        }
        if let list = dict["url_list"] as? [Any] {
            return list.compactMap { $0 as? String }.first(where: { !$0.isEmpty })
        }
        if let url = dict["url"] as? String, !url.isEmpty { return url }
        return nil
    }

    /// 从分享页 HTML 里截出 `window._ROUTER_DATA = {...}` 的 JSON 对象。
    public static func extractRouterData(fromHTML html: String) -> [String: Any]? {
        guard let marker = html.range(of: "window._ROUTER_DATA") else { return nil }
        guard let start = html[marker.upperBound...].firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var index = start
        while index < html.endIndex {
            let ch = html[index]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                switch ch {
                case "\"": inString = true
                case "{": depth += 1
                case "}":
                    depth -= 1
                    if depth == 0 {
                        let slice = html[start...index]
                        guard let data = String(slice).data(using: .utf8) else { return nil }
                        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                    }
                default: break
                }
            }
            index = html.index(after: index)
        }
        return nil
    }

    /// 从 `_ROUTER_DATA` 里找到 `videoInfoRes.item_list[0]` 并解析为作品。
    public static func item(fromRouterData json: [String: Any]) -> DouyinItem? {
        let loader = json.dict("loaderData") ?? [:]
        for (_, value) in loader {
            guard let page = value as? [String: Any], let info = page.dict("videoInfoRes") else {
                continue
            }
            if let first = info.dictArray("item_list").first, let item = item(fromAweme: first) {
                return item
            }
        }
        return nil
    }
}
