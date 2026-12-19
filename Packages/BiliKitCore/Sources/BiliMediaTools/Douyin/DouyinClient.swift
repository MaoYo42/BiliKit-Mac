import Foundation

/// 抖音网页端客户端：维护 ttwid 会话、生成 a_bogus 签名、拉取推荐流和解析分享页。
///
/// actor 隔离会话状态；网络请求经 HTTPClient（自带 cookie 罐）。
public actor DouyinClient {
    public static let webUserAgent = ABogus.defaultUserAgent
    public static let mobileUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    private let http: HTTPClient
    private let jar: CookieJar
    private let abogus: ABogus
    private var sessionReady = false

    public init() {
        let jar = CookieJar()
        self.jar = jar
        self.http = HTTPClient(jar: jar)
        self.abogus = ABogus(userAgent: Self.webUserAgent)
    }

    // MARK: - 会话

    /// 注册 ttwid 并访问一次首页拿到 __ac_nonce 等基础 cookie。
    ///
    /// 同一实例只做一次。
    public func ensureSession() async throws {
        if sessionReady, jar.value("ttwid") != nil { return }
        let body = Data(
            #"{"region":"cn","aid":1768,"needFid":false,"service":"www.ixigua.com","migrate_info":{"ticket":"","source":"node"},"cbUrlProtocol":"https","union":true}"#
                .utf8
        )
        guard let registerURL = URL(string: "https://ttwid.bytedance.com/ttwid/union/register/")
        else { return }
        let registerRequest = http.request(
            registerURL,
            method: "POST",
            headers: ["User-Agent": Self.webUserAgent, "Content-Type": "application/json"],
            body: body,
            sendCookies: false
        )
        _ = try await http.data(for: registerRequest)

        if let homeURL = URL(string: "https://www.douyin.com/") {
            let homeRequest = http.request(homeURL, headers: ["User-Agent": Self.webUserAgent])
            _ = try? await http.data(for: homeRequest)
        }
        sessionReady = true
    }

    public func resetSession() {
        sessionReady = false
        jar.removeAll()
    }

    // MARK: - 推荐流

    private static func randomMsToken(length: Int = 156) -> String {
        let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        return String((0..<length).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] })
    }

    /// 推荐流固定参数，与网页端 tab/feed 请求一致。
    func feedParams() -> [(String, String)] {
        [
            ("device_platform", "webapp"),
            ("aid", "6383"),
            ("channel", "channel_pc_web"),
            ("pc_client_type", "1"),
            ("pc_libra_divert", "Darwin"),
            ("support_h265", "1"),
            ("support_dash", "1"),
            ("version_code", "170400"),
            ("version_name", "17.4.0"),
            ("cookie_enabled", "true"),
            ("screen_width", "1920"),
            ("screen_height", "1080"),
            ("browser_language", "zh-CN"),
            ("browser_platform", "MacIntel"),
            ("browser_name", "Chrome"),
            ("browser_version", "126.0.0.0"),
            ("browser_online", "true"),
            ("engine_name", "Blink"),
            ("engine_version", "126.0.0.0"),
            ("os_name", "Mac OS"),
            ("os_version", "10.15.7"),
            ("cpu_core_num", "8"),
            ("device_memory", "8"),
            ("platform", "PC"),
            ("downlink", "10"),
            ("effective_type", "4g"),
            ("round_trip_time", "50"),
            ("msToken", Self.randomMsToken())
        ]
    }

    /// 拉取一次推荐流（通常返回若干条；抖音对未登录 IP 有频率限制，失败时抛出 `.blocked`）。
    public func fetchFeed() async throws -> [DouyinItem] {
        try await ensureSession()
        let query = feedParams().map { "\($0.0)=\($0.1)" }.joined(separator: "&")
        let signature = abogus.value(query: query)
        let urlString =
            "https://www.douyin.com/aweme/v1/web/tab/feed/?\(query)&a_bogus=\(signature.urlQueryEncoded())"
        guard let url = URL(string: urlString) else { throw DouyinError.parsing("推荐流 URL 无效") }
        let request = http.request(
            url,
            headers: [
                "User-Agent": Self.webUserAgent,
                "Referer": "https://www.douyin.com/",
                "Accept": "application/json, text/plain, */*"
            ]
        )
        let (data, httpResponse) = try await http.data(for: request)
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw HTTPError.status(httpResponse.statusCode)
        }
        let text =
            String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? ""
        if text == "blocked" { throw DouyinError.blocked }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw DouyinError.blocked
        }
        if let status = json.int("status_code"), status != 0 {
            throw DouyinError.parsing(json.string("status_msg") ?? "status_code \(status)")
        }
        let items = DouyinParser.items(fromFeed: json)
        if items.isEmpty { throw DouyinError.blocked }
        return items
    }

    // MARK: - 分享页解析

    /// 解析单条作品：先走分享页拿到无水印播放地址（图文则是图片列表）。
    public func resolveShare(awemeID: String) async throws -> DouyinItem {
        let paths = ["video", "slides"]
        for path in paths {
            guard let url = URL(string: "https://www.iesdouyin.com/share/\(path)/\(awemeID)/")
            else { continue }
            let request = http.request(
                url,
                headers: ["User-Agent": Self.mobileUserAgent],
                sendCookies: false
            )
            guard let (data, response) = try? await http.data(for: request),
                (200..<300).contains(response.statusCode),
                let html = String(data: data, encoding: .utf8),
                let router = DouyinParser.extractRouterData(fromHTML: html),
                let item = DouyinParser.item(fromRouterData: router)
            else { continue }
            return item
        }
        throw DouyinError.notFound
    }

    /// 从任意用户输入（分享文本 / 链接 / ID）解析作品；短链会自动跟随跳转。
    public func resolveInput(_ text: String) async throws -> DouyinItem {
        var awemeID = LinkParser.douyinID(from: text)
        if awemeID == nil, let url = LinkParser.firstURL(in: text),
            LinkParser.isDouyinShortLink(url) || LinkParser.isDouyinHost(url)
        {
            if let finalURL = await ShortLinkResolver.resolve(url, userAgent: Self.mobileUserAgent)?
                .absoluteString
            {
                awemeID = LinkParser.douyinID(from: finalURL)
            }
        }
        guard let id = awemeID else { throw DouyinError.notFound }
        return try await resolveShare(awemeID: id)
    }
}
