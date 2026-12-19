import Foundation

/// 哔哩哔哩客户端：WBI 签名请求、视频信息/播放地址解析、扫码登录与评论拉取。
///
/// actor 隔离会话状态（cookie、mixinKey 缓存、账户）。登录 cookie 只保存在本机
/// `~/Library/Application Support/SwipeTools/bili_cookies.json`（0600 权限）。
public actor BiliClient {
    public static let userAgent = ABogus.defaultUserAgent
    private static let referer = "https://www.bilibili.com/"

    private let http: HTTPClient
    private let jar: CookieJar
    private var mixinKeyCache: (key: String, date: Date)?
    public private(set) var account: BiliAccount?
    private var bootstrapped = false

    public init() {
        let jar = CookieJar(cookies: Self.loadSavedCookies())
        self.jar = jar
        self.http = HTTPClient(
            jar: jar,
            defaultHeaders: [
                "User-Agent": Self.userAgent,
                "Referer": Self.referer,
                "Origin": "https://www.bilibili.com"
            ]
        )
    }

    public var isLoggedIn: Bool { jar.value("SESSDATA") != nil }

    // MARK: - Cookie 持久化

    private static func loadSavedCookies() -> [String: String] {
        let url = SupportPaths.biliCookiesFile()
        guard let data = try? Data(contentsOf: url),
            let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String]
        else { return [:] }
        return dict
    }

    private func persistCookies() {
        let url = SupportPaths.biliCookiesFile()
        let data =
            (try? JSONSerialization.data(withJSONObject: jar.all, options: [.sortedKeys])) ?? Data()
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) { try? fm.removeItem(at: url) }
        fm.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    // MARK: - 基础请求

    /// 访问一次首页拿 buvid3 / b_nut 等匿名 cookie（评论区接口需要）。
    public func bootstrapIfNeeded() async {
        if bootstrapped, jar.value("buvid3") != nil { return }
        if jar.value("buvid3") == nil, let url = URL(string: "https://www.bilibili.com/") {
            let request = http.request(url)
            _ = try? await http.data(for: request)
        }
        bootstrapped = true
    }

    private func fetchMixinKey() async throws -> String {
        if let cached = mixinKeyCache, Date().timeIntervalSince(cached.date) < 6 * 3600 {
            return cached.key
        }
        guard let url = URL(string: "https://api.bilibili.com/x/web-interface/nav") else {
            throw BiliError.parsing("nav URL 无效")
        }
        let json = try await http.json(for: http.request(url))
        guard let wbi = json.dict("data")?.dict("wbi_img"),
            let imgURL = wbi.string("img_url"), let subURL = wbi.string("sub_url")
        else {
            throw BiliError.parsing("nav 响应缺少 wbi_img")
        }
        let key = WBI.mixinKey(imgURL: imgURL, subURL: subURL)
        mixinKeyCache = (key, Date())
        return key
    }

    private func wbiGet(_ path: String, params: [String: String]) async throws -> [String: Any] {
        await bootstrapIfNeeded()
        let key = try await fetchMixinKey()
        let query = WBI.signedQuery(params: params, mixinKey: key)
        guard let url = URL(string: "https://api.bilibili.com\(path)?\(query)") else {
            throw BiliError.parsing("URL 无效")
        }
        return try await checkedJSON(http.request(url))
    }

    private func plainGet(_ path: String, params: [String: String]) async throws -> [String: Any] {
        await bootstrapIfNeeded()
        guard var components = URLComponents(string: "https://api.bilibili.com\(path)") else {
            throw BiliError.parsing("URL 无效")
        }
        components.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components.url else { throw BiliError.parsing("URL 无效") }
        return try await checkedJSON(http.request(url))
    }

    private func checkedJSON(_ request: URLRequest) async throws -> [String: Any] {
        let json = try await http.json(for: request)
        let code = json.int("code") ?? -1
        if code != 0 {
            throw BiliError.api(
                code: code,
                message: json.string("message") ?? json.string("msg") ?? "未知错误"
            )
        }
        return json
    }

    // MARK: - 视频信息与播放地址

    /// 解析任意用户输入（BV 号 / av 号 / 链接 / b23 短链）。
    public func resolveInput(_ text: String) async throws -> BiliVideoInfo {
        var bvid = LinkParser.bvid(from: text)
        var aid = LinkParser.aid(from: text)
        if bvid == nil, aid == nil, let url = LinkParser.firstURL(in: text) {
            if LinkParser.isBilibiliShortLink(url),
                let finalURL = await ShortLinkResolver.resolve(url, userAgent: Self.userAgent)?
                    .absoluteString
            {
                bvid = LinkParser.bvid(from: finalURL)
                aid = LinkParser.aid(from: finalURL)
            } else if LinkParser.isBilibiliHost(url) {
                bvid = LinkParser.bvid(from: url.absoluteString)
                aid = LinkParser.aid(from: url.absoluteString)
            }
        }
        guard bvid != nil || aid != nil else { throw BiliError.notFound }
        var params: [String: String] = [:]
        if let bvid { params["bvid"] = bvid } else if let aid { params["aid"] = String(aid) }
        let json = try await plainGet("/x/web-interface/view", params: params)
        guard let data = json.dict("data"), let info = BiliParser.videoInfo(fromView: data) else {
            throw BiliError.parsing("view 响应缺少字段")
        }
        return info
    }

    /// 取播放地址（DASH 优先；无 DASH 时返回 durl 分段）。
    ///
    /// - Parameters:
    ///   - bvid: 视频 BV 号。
    ///   - cid: 分 P 的 cid。
    ///   - qn: 请求的最高画质 ID（127 = 尝试最高，服务端按账号权限降级）。
    /// - Returns: 解析后的播放信息，DASH 时含音视频分片地址，否则含 durl 分段。
    /// - Throws: 网络请求失败或接口返回错误码时抛出 `BiliError`。
    public func fetchPlayInfo(bvid: String, cid: Int, qn: Int = 127) async throws -> BiliPlayInfo {
        let params: [String: String] = [
            "bvid": bvid,
            "cid": String(cid),
            "qn": String(qn),
            "fnval": "4048",
            "fnver": "0",
            "fourk": "1"
        ]
        let json = try await wbiGet("/x/player/wbi/playurl", params: params)
        guard let data = json.dict("data") else { throw BiliError.parsing("playurl 响应缺少 data") }
        let info = BiliParser.playInfo(fromPlayURL: data)
        if !info.hasDash && info.durlSegments.isEmpty { throw BiliError.parsing("playurl 没有可用视频流") }
        return info
    }

    // MARK: - 扫码登录

    public func requestQRCode() async throws -> BiliQRCode {
        guard
            let url = URL(
                string:
                    "https://passport.bilibili.com/x/passport-login/web/qrcode/generate?source=main-fe-header"
            )
        else {
            throw BiliError.parsing("二维码 URL 无效")
        }
        let json = try await http.json(for: http.request(url))
        guard let data = json.dict("data"), let qrURL = data.string("url"),
            let key = data.string("qrcode_key")
        else {
            throw BiliError.parsing("二维码响应缺少字段")
        }
        return BiliQRCode(url: qrURL, key: key)
    }

    /// 轮询一次扫码状态。
    ///
    /// 确认成功后自动写入 cookie、落盘并刷新账户信息。
    public func pollQRCode(key: String) async throws -> BiliQRState {
        guard
            let url = URL(
                string:
                    "https://passport.bilibili.com/x/passport-login/web/qrcode/poll?qrcode_key=\(key.urlQueryEncoded())&source=main-fe-header"
            )
        else {
            throw BiliError.parsing("轮询 URL 无效")
        }
        let json = try await http.json(for: http.request(url))
        guard let data = json.dict("data") else { return .waiting }
        let stateCode = data.int("code") ?? -1
        switch stateCode {
        case 0:
            persistCookies()
            await refreshAccount()
            return .confirmed
        case 86101:
            return .waiting
        case 86090:
            return .scanned
        case 86038:
            return .expired
        default:
            return .waiting
        }
    }

    @discardableResult
    public func refreshAccount() async -> BiliAccount? {
        guard let url = URL(string: "https://api.bilibili.com/x/web-interface/nav") else {
            return nil
        }
        guard let json = try? await http.json(for: http.request(url)),
            let data = json.dict("data"), data.bool("isLogin") == true
        else {
            account = nil
            return nil
        }
        guard let mid = data.int64("mid"), let name = data.string("uname") else { return nil }
        let info = BiliAccount(mid: mid, name: name, face: data.string("face"))
        account = info
        return info
    }

    public func logout() {
        jar.removeAll()
        account = nil
        try? FileManager.default.removeItem(at: SupportPaths.biliCookiesFile())
    }

    // MARK: - 评论

    /// 拉取一页主评论（mode 3 = 热门，2 = 最新）。
    ///
    /// 未登录账号通常只能拿到 3 条。
    public func fetchCommentPage(
        oid: Int,
        mode: Int,
        offset: String
    ) async throws -> BiliCommentPage {
        let pagination = "{\"offset\":\"\(offset)\"}"
        let params: [String: String] = [
            "oid": String(oid),
            "type": "1",
            "mode": String(mode),
            "pagination_str": pagination,
            "plat": "1",
            "web_location": "1315875"
        ]
        let json = try await wbiGet("/x/v2/reply/wbi/main", params: params)
        guard let data = json.dict("data") else {
            return BiliCommentPage(
                comments: [],
                subComments: [:],
                nextOffset: nil,
                isEnd: true,
                allCount: 0
            )
        }
        return BiliParser.commentPage(fromMain: data)
    }

    /// 拉取某条主评论下的一页子回复（pn 从 1 开始，每页 20 条）。
    public func fetchSubReplies(
        oid: Int,
        root: Int64,
        page: Int,
        pageSize: Int = 20
    ) async throws -> [BiliComment] {
        let params: [String: String] = [
            "oid": String(oid),
            "type": "1",
            "root": String(root),
            "ps": String(pageSize),
            "pn": String(page)
        ]
        let json = try await plainGet("/x/v2/reply/reply", params: params)
        guard let data = json.dict("data") else { return [] }
        return BiliParser.subComments(fromReply: data, rootRpid: root)
    }
}
