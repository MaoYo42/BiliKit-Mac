import Foundation

public enum HTTPError: LocalizedError, Sendable {
    case badURL(String)
    case transport(String)
    case status(Int)
    case decoding(String)
    case api(code: Int, message: String)

    public var errorDescription: String? {
        switch self {
        case .badURL(let s): return "链接无效：\(s)"
        case .transport(let s): return "网络请求失败：\(s)"
        case .status(let code): return "服务器返回 HTTP \(code)"
        case .decoding(let s): return "数据解析失败：\(s)"
        case .api(let code, let message): return "接口返回错误 \(code)：\(message)"
        }
    }
}

/// 简单的线程安全 cookie 罐：每个平台的 client 各持一份，不依赖系统共享存储。
public final class CookieJar: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    public init() {}

    public init(cookies: [String: String]) {
        storage = cookies
    }

    public func value(_ name: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[name]
    }

    public func set(_ name: String, _ value: String) {
        lock.lock()
        defer { lock.unlock() }
        storage[name] = value
    }

    public func remove(_ name: String) {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: name)
    }

    public func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        storage.removeAll()
    }

    public func headerValue() -> String {
        lock.lock()
        defer { lock.unlock() }
        return storage.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "; ")
    }

    public var all: [String: String] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    /// 从响应头里的 Set-Cookie 提取 name=value（忽略属性）。
    public func ingest(response: HTTPURLResponse) {
        ingest(setCookieHeaders: HTTPClient.setCookieHeaders(from: response))
    }

    public func ingest(setCookieHeaders: [String]) {
        for line in setCookieHeaders {
            let parts = line.split(separator: ";", omittingEmptySubsequences: true)
            guard let first = parts.first else { continue }
            let pair = first.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { continue }
            let name = pair[0].trimmingCharacters(in: .whitespaces)
            let value = pair[1].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !value.isEmpty, value != "deleted" else { continue }
            // 属性行（Path/Domain/Expires/...）不会出现在首段，无需额外过滤
            set(name, value)
        }
    }
}

/// 基于 URLSession 的轻量 HTTP 客户端：自动带 cookie、默认 UA/Referer，返回 JSON 字典。
public final class HTTPClient: @unchecked Sendable {
    public let session: URLSession
    public let jar: CookieJar
    public let defaultHeaders: [String: String]

    public init(
        jar: CookieJar = CookieJar(),
        defaultHeaders: [String: String] = [:],
        timeout: TimeInterval = 20
    ) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = 60
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
        self.jar = jar
        self.defaultHeaders = defaultHeaders
    }

    public static func setCookieHeaders(from response: HTTPURLResponse) -> [String] {
        var result: [String] = []
        // HTTPURLResponse 在 Foundation 里可通过 allHeaderFields 拿到重复的 Set-Cookie
        for (key, value) in response.allHeaderFields {
            guard let keyString = key as? String, keyString.lowercased() == "set-cookie" else {
                continue
            }
            if let list = value as? [String] {
                result.append(contentsOf: list)
            } else if let single = value as? String {
                result.append(single)
            }
        }
        return result
    }

    public func request(
        _ url: URL,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        sendCookies: Bool = true
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        for (k, v) in defaultHeaders { request.setValue(v, forHTTPHeaderField: k) }
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        if sendCookies {
            let cookie = jar.headerValue()
            if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        }
        return request
    }

    @discardableResult
    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw HTTPError.transport("非 HTTP 响应")
            }
            jar.ingest(response: http)
            return (data, http)
        } catch let error as HTTPError {
            throw error
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw HTTPError.transport(error.localizedDescription)
        }
    }

    public func json(for request: URLRequest) async throws -> [String: Any] {
        let (data, http) = try await data(for: request)
        guard (200..<300).contains(http.statusCode) else { throw HTTPError.status(http.statusCode) }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HTTPError.decoding("响应不是 JSON")
        }
        return object
    }
}

extension Dictionary where Key == String, Value == Any {
    public func dict(_ key: String) -> [String: Any]? { self[key] as? [String: Any] }
    public func array(_ key: String) -> [Any]? { self[key] as? [Any] }
    public func dictArray(_ key: String) -> [[String: Any]] {
        (self[key] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
    }
    public func string(_ key: String) -> String? {
        if let value = self[key] as? String { return value }
        if let number = self[key] as? NSNumber { return number.stringValue }
        return nil
    }
    public func int(_ key: String) -> Int? {
        if let number = self[key] as? NSNumber { return number.intValue }
        if let text = self[key] as? String { return Int(text) }
        return nil
    }
    public func int64(_ key: String) -> Int64? {
        if let number = self[key] as? NSNumber { return number.int64Value }
        if let text = self[key] as? String { return Int64(text) }
        return nil
    }
    public func bool(_ key: String) -> Bool? {
        if let number = self[key] as? NSNumber { return number.boolValue }
        if let text = self[key] as? String { return text == "true" || text == "1" }
        return nil
    }
}

extension String {
    /// 仅保留 RFC 3986 unreserved 字符的百分号编码，用于 query 值与 WBI 签名。
    public func urlQueryEncoded() -> String {
        var allowed = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~"
        )
        allowed.remove(charactersIn: "")
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }

    /// 把 http:// 图片地址升为 https://，并去掉 @xxx 缩放后缀以取原图。
    public func normalizedImageURL(keepSizeSuffix: Bool = false) -> String {
        var result = self
        if result.hasPrefix("//") { result = "https:" + result }
        if result.hasPrefix("http://") { result = "https://" + result.dropFirst(7) }
        if !keepSizeSuffix, let at = result.lastIndex(of: "@"),
            result[result.startIndex..<at].contains("/")
        {
            let tail = result[at...]
            // 仅当后缀像尺寸参数（@100w_100h.webp 等）时去掉
            if tail.contains("w_")
                || tail.dropFirst().allSatisfy({
                    $0.isNumber || $0 == "w" || $0 == "h" || $0 == "."
                })
            {
                result = String(result[..<at])
            }
        }
        return result
    }
}
/// 进度回调节流：约每 0.1 秒最多触发一次，force 时必触发。
public final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date.distantPast
    private let interval: TimeInterval

    public init(interval: TimeInterval = 0.1) { self.interval = interval }

    public func shouldEmit(force: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        if force || now.timeIntervalSince(last) >= interval {
            last = now
            return true
        }
        return false
    }
}
