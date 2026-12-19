import CryptoKit
import Foundation

/// 哔哩哔哩 WBI 签名：`w_rid = md5(排序后的 query + mixinKey)`。
public enum WBI {
    /// 官方的 64 位重排表。
    static let mixinTable: [Int] = [
        46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
        27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
        37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4,
        22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52
    ]

    public static func md5Hex(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 从 img_url / sub_url 提取文件名 stem。
    public static func keyStem(fromURL url: String) -> String {
        let last = url.split(separator: "/").last.map(String.init) ?? url
        return last.split(separator: ".").first.map(String.init) ?? last
    }

    /// 由 wbi_img 的 img_url 与 sub_url 派生 32 位 mixinKey。
    public static func mixinKey(imgURL: String, subURL: String) -> String {
        let raw = Array(keyStem(fromURL: imgURL) + keyStem(fromURL: subURL))
        var out = ""
        out.reserveCapacity(32)
        for index in mixinTable where index < raw.count {
            out.append(raw[index])
            if out.count == 32 { break }
        }
        return out
    }

    /// 对参数签名，返回可直接拼到 URL 上的 query（已含 wts 与 w_rid）。
    public static func signedQuery(
        params: [String: String],
        mixinKey: String,
        now: Int64 = Int64(Date().timeIntervalSince1970)
    ) -> String {
        var cleaned: [String: String] = [:]
        let forbidden = Set("!'()*")
        for (key, value) in params {
            cleaned[key] = String(value.filter { !forbidden.contains($0) })
        }
        cleaned["wts"] = String(now)
        let sorted = cleaned.keys.sorted()
        let query = sorted.map {
            "\($0.urlQueryEncoded())=\((cleaned[$0] ?? "").urlQueryEncoded())"
        }
        .joined(separator: "&")
        let wRid = md5Hex(query + mixinKey)
        return query + "&w_rid=" + wRid
    }
}
