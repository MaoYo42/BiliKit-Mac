import Foundation

/// 从用户输入（链接或分享文本）里识别平台与内容 ID。
public enum LinkParser {
    public static func bvid(from text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "BV[0-9A-Za-z]{10}") else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
            let r = Range(match.range, in: text)
        else { return nil }
        return String(text[r])
    }

    public static func aid(from text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: "(?i)(?:^|[^0-9a-z])av(\\d{1,12})")
        else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
            let r = Range(match.range(at: 1), in: text)
        else { return nil }
        return Int(text[r])
    }

    public static func douyinID(from text: String) -> String? {
        let patterns = [
            "https?://[^\\s]*?douyin\\.com/(?:video|note|slides)/(\\d{15,21})",
            "https?://[^\\s]*?iesdouyin\\.com/share/(?:video|slides)/(\\d{15,21})",
            "modal_id=(\\d{15,21})",
            "aweme_id=(\\d{15,21})"
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            if let match = regex.firstMatch(in: text, range: range),
                let r = Range(match.range(at: 1), in: text)
            {
                return String(text[r])
            }
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 15, trimmed.count <= 21, trimmed.allSatisfy({ $0.isNumber }) {
            return trimmed
        }
        return nil
    }

    public static func firstURL(in text: String) -> URL? {
        guard
            let detector = try? NSDataDetector(
                types: NSTextCheckingResult.CheckingType.link.rawValue
            )
        else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = detector.firstMatch(in: text, range: range), let url = match.url else {
            return nil
        }
        return url
    }

    public static func isBilibiliShortLink(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "b23.tv" || host.hasSuffix(".b23.tv") || host == "bili2233.cn"
    }

    public static func isDouyinShortLink(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "v.douyin.com" || host.hasSuffix(".v.douyin.com")
    }

    public static func isDouyinHost(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host.contains("douyin.com") || host.contains("iesdouyin.com")
    }

    public static func isBilibiliHost(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host.contains("bilibili.com") || host.contains("b23.tv")
            || host.contains("bili2233.cn")
    }
}

/// 解析 b23.tv / v.douyin.com 等短链：跟随跳转后返回最终 URL。
public enum ShortLinkResolver {
    public static func resolve(_ url: URL, userAgent: String) async -> URL? {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        let session = URLSession(configuration: config)
        do {
            let (_, response) = try await session.data(for: request)
            return response.url
        } catch {
            return nil
        }
    }
}
