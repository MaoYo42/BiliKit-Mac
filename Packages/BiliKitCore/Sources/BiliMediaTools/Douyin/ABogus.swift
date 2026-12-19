import Foundation

/// 抖音网页端 `a_bogus` 请求签名（bdms.js v1.0.1.19-fix.01）。
///
/// 从 TikTokDownloader `src/encrypt/aBogus.py`（Apache-2.0，改编自 Evil0ctal）
/// 逐行移植。除配置与随机源外无可变状态；`userAgent` 必须与请求实际发送的
/// User-Agent 一致，签名中的摘要链与其绑定。
public struct ABogus: Sendable {
    public typealias RandomSource = @Sendable () -> Double

    public static let defaultUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
    public static let defaultBrowserInfo = "1536|742|1536|864|1536|864|1536|864|MacIntel"

    private static let alphabets: [String: String] = [
        "s3": "ckdp1h4ZKsUB80/Mfvw36XIgR25+WQAlEi7NLboqYTOPuzmFjJnryx9HVGDaStCe",
        "s4": "Dkdpgh2ZmsQB80/MfvV36XI1R45-WUAlEixNLwoqYTOPuzKFjJnry79HbGcaStCe"
    ]
    private static let salt = "dhzx"
    private static let headerMagic: (Int, Int) = (3, 82)
    private static let sdkVersion: (Int, Int, Int, Int) = (1, 0, 1, 0)
    private static let payloadKey = 0xD3
    private static let fortnightEpochMs: Int64 = 1_721_836_800_000
    private static let pageID = 6241
    private static let aid = 6383
    private static let noiseMasks = [0x91, 0x42, 0x2C]
    private static let dataMasks = [0x6E, 0xBD, 0xD3]
    private static let envFlags = 1
    private static let detectFlags = 14
    private static let nrFlags = 0x21
    private static let tripwireLocked = 3
    private static let callBucket = 6

    private static let fieldOrder: [String] = [
        "L34", "L44", "L56", "L61", "L73", "L29", "L70", "L45", "L35", "L49",
        "L38", "L66", "L51", "L68", "L28", "L48", "L64", "L47", "L30", "L71",
        "L26", "L55", "L31", "L69", "L59", "L40", "L62", "L63", "L27", "L72",
        "L41", "L74", "L57", "L52", "L42", "L39", "L33", "L67", "L53", "L43",
        "L65", "L46", "L36", "L24", "L60", "L32", "L79", "L80", "L84", "L85"
    ]

    private struct DigestChain {
        let slots: (String, String, String)
        let indices: (Int, Int)
        let canary: (Int, Int, Int)
    }

    private static let digestChains: [(name: String, chain: DigestChain)] = [
        ("query", DigestChain(slots: ("L48", "L49", "L51"), indices: (9, 18), canary: (3, 11, 12))),
        ("body", DigestChain(slots: ("L52", "L53", "L55"), indices: (10, 19), canary: (4, 8, 9))),
        (
            "user_agent",
            DigestChain(slots: ("L56", "L57", "L59"), indices: (11, 21), canary: (5, 12, 13))
        )
    ]

    private static let headerNoiseBands: [String: Int] = [
        "chrome": 0, "firefox": 40, "safari": 81, "edge": 125, "huawei": 170, "other": 210
    ]
    private static let tripwireSet = 0xB2
    private static let tripwireFree = 0x4D

    private let userAgent: String
    private let browserInfo: String
    private let random: RandomSource

    public init(
        userAgent: String = ABogus.defaultUserAgent,
        browserInfo: String = ABogus.defaultBrowserInfo,
        random: @escaping RandomSource = { Double.random(in: 0..<1) }
    ) {
        self.userAgent = userAgent
        self.browserInfo = browserInfo
        self.random = random
    }

    // MARK: - 公开入口

    /// 计算一次请求的 a_bogus 值（未做 URL 百分号编码）。
    /// - Parameters:
    ///   - query: 即将发送的 query 字符串，不含 a_bogus 本身。
    ///   - body: POST 请求体字符串，GET 留空；body 参与哈希，签名与实际发送不一致即错误签名。
    ///   - contentType: 仅 multipart/form-data 时 SDK 会哈希空 body。
    ///   - nowMs: 毫秒时钟，测试时可固定。
    /// - Returns: 32 个字符的 a_bogus 值。
    public func value(
        query: String,
        body: String = "",
        contentType: String = "",
        nowMs: Int64? = nil
    ) -> String {
        var signedBody = body
        if contentType.lowercased().contains("multipart/form-data") { signedBody = "" }
        let now = nowMs ?? Int64((Date().timeIntervalSince1970 * 1000).rounded())
        let fields = fields(query: query, body: signedBody, nowMs: now)

        let version =
            maskPair(Self.sdkVersion.0, Self.sdkVersion.1)
            + maskPair(
                Self.sdkVersion.2,
                Self.sdkVersion.3,
                low: probeNoise(),
                high: tripwireNoise()
            )

        var checksum = 0
        for byte in version { checksum ^= byte }
        for name in Self.fieldOrder { checksum ^= fields[name] ?? 0 }

        var bodyBytes: [Int] = []
        bodyBytes.reserveCapacity(120)
        for name in Self.fieldOrder { bodyBytes.append(fields[name] ?? 0) }
        bodyBytes.append(contentsOf: Self.jsBytes(browserInfo))
        bodyBytes.append(contentsOf: Self.jsBytes("\((now + 3) & 0xFF),"))
        bodyBytes.append(checksum)

        let header = maskPair(
            Self.headerMagic.0,
            Self.headerMagic.1,
            high: headerNoise(userAgent: userAgent, random: random)
        )
        let frame = expandNoise(bodyBytes)
        let sealed = Self.rc4(key: [Self.payloadKey], data: version + frame)
        return Self.encodeBase64(header + sealed, alphabet: "s4")
    }

    // MARK: - 字段

    private func fields(query: String, body: String, nowMs: Int64) -> [String: Int] {
        let digests: [String: [Int]] = [
            "query": Self.digestOf(query),
            "body": Self.digestOf(body),
            "user_agent": Self.userAgentDigest(userAgent)
        ]
        let ink = nowMs - 1
        let fortnights = Int((nowMs - Self.fortnightEpochMs) / (1000 * 60 * 60 * 24 * 14))
        let infoBytes = Self.jsBytes(browserInfo)
        let tailBytes = Self.jsBytes("\((nowMs + 3) & 0xFF),")

        var fields: [String: Int] = [
            "L24": 41,
            "L26": fortnights,
            "L27": Self.callBucket,
            "L28": 3,
            "L35": Self.envFlags & 0xFF,
            "L36": (Self.envFlags / 256) & 0xFF,
            "L38": Self.nrFlags & 0xFF,
            "L39": (Self.nrFlags >> 8) & 0xFF,
            "L66": Self.tripwireLocked,
            "L79": infoBytes.count & 0xFF,
            "L80": (infoBytes.count >> 8) & 0xFF,
            "L84": tailBytes.count & 0xFF,
            "L85": (tailBytes.count >> 8) & 0xFF
        ]
        for (index, byte) in Self.leBytes(nowMs, count: 6).enumerated() {
            fields["L\(29 + index)"] = byte
        }
        for (index, byte) in Self.leBytes(Int64(Self.detectFlags), count: 4).enumerated() {
            fields["L\(44 + index)"] = byte
        }
        for index in 0..<4 { fields["L\(40 + index)"] = 0 }
        for (index, byte) in Self.leBytes(ink, count: 6).enumerated() {
            fields["L\(60 + index)"] = byte
        }
        for (index, byte) in Self.leBytes(Int64(Self.pageID), count: 4).enumerated() {
            fields["L\(67 + index)"] = byte
        }
        for (index, byte) in Self.leBytes(Int64(Self.aid), count: 4).enumerated() {
            fields["L\(71 + index)"] = byte
        }
        for (name, chain) in Self.digestChains {
            let digest = digests[name] ?? []
            let first = chain.indices.0 < digest.count ? digest[chain.indices.0] : 0
            let second = chain.indices.1 < digest.count ? digest[chain.indices.1] : 0
            let third = Self.canary(
                digest,
                offset: chain.canary.0,
                sentinel: chain.canary.1,
                fallback: chain.canary.2
            )
            fields[chain.slots.0] = first
            fields[chain.slots.1] = second
            fields[chain.slots.2] = third
        }
        return fields
    }

    // MARK: - 随机与噪声

    private static func familyOf(userAgent: String) -> String {
        let ua = userAgent.lowercased()
        for name in ["edg", "huawei", "firefox", "chrome", "safari"] where ua.contains(name) {
            return name == "edg" ? "edge" : name
        }
        return "other"
    }

    private func headerNoise(userAgent: String, random: RandomSource) -> Int {
        let base =
            Self.headerNoiseBands[Self.familyOf(userAgent: userAgent)] ?? Self.headerNoiseBands[
                "other"
            ] ?? 0
        return (base + Int(random() * 40)) & 0xFF
    }

    private func probeNoise() -> Int {
        let value = Int(random() * 240)
        return value > 109 ? value + value % 2 + 1 : value
    }

    private func tripwireNoise() -> Int {
        (Int(random() * 255) & Self.tripwireFree) | Self.tripwireSet
    }

    private func maskPair(
        _ lowPayload: Int,
        _ highPayload: Int,
        low: Int? = nil,
        high: Int? = nil
    ) -> [Int] {
        let noise = Int(random() * 65535)
        let lo = low ?? (noise & 0xFF)
        let hi = high ?? ((noise >> 8) & 0xFF)
        return [
            (lo & 0xAA) | (lowPayload & 0x55),
            (lo & 0x55) | (lowPayload & 0xAA),
            (hi & 0xAA) | (highPayload & 0x55),
            (hi & 0x55) | (highPayload & 0xAA)
        ]
    }

    private func expandNoise(_ body: [Int]) -> [Int] {
        var out: [Int] = []
        out.reserveCapacity(body.count / 3 * 4 + 4)
        var offset = 0
        while offset < body.count {
            let group = Array(body[offset..<min(offset + 3, body.count)])
            if group.count < 3 {
                out.append(group[0])
                if group.count > 1 && group[1] != 0 { out.append(group[1]) }
                break
            }
            let noise = Int(random() * 1000) & 0xFF
            for i in 0..<3 {
                out.append((noise & Self.noiseMasks[i]) | (group[i] & Self.dataMasks[i]))
            }
            out.append(
                (group[0] & Self.noiseMasks[0]) | (group[1] & Self.noiseMasks[1])
                    | (group[2] & Self.noiseMasks[2])
            )
            offset += 3
        }
        return out
    }

    // MARK: - 编码与哈希

    /// 按 SDK 的 charCodeAt 规则把字符串转为字节（UTF-16 码元，高位非零先输出高字节）。
    static func jsBytes(_ text: String) -> [Int] {
        var out: [Int] = []
        for unit in text.utf16 {
            let code = Int(unit)
            if code & 0xFF00 != 0 { out.append((code >> 8) & 0xFF) }
            out.append(code & 0xFF)
        }
        return out
    }

    private static func leBytes(_ value: Int64, count: Int) -> [Int] {
        (0..<count).map { Int((value >> (8 * Int64($0))) & 0xFF) }
    }

    private static func canary(_ digest: [Int], offset: Int, sentinel: Int, fallback: Int) -> Int {
        guard offset < digest.count else { return fallback }
        for byte in digest[offset...] where byte != sentinel { return byte }
        return fallback
    }

    /// SM3(SM3(text + salt))，共 32 个字节值。
    static func digestOf(_ text: String) -> [Int] {
        let inner = SM3.hash(text + salt)
        return SM3.hash(inner).map { Int($0) }
    }

    /// 第三条链：RC4 加密 User-Agent，s3 字母表 base64 后做一次 SM3。
    static func userAgentDigest(_ userAgent: String) -> [Int] {
        let key = [envFlags / 256, envFlags % 256, detectFlags % 256]
        let sealed = rc4(
            key: key,
            data: jsBytes(userAgent.trimmingCharacters(in: .whitespacesAndNewlines))
        )
        let encoded = encodeBase64(sealed, alphabet: "s3")
        return SM3.hash(encoded).map { Int($0) }
    }

    /// SDK 的 RC4：S 盒降序初始化，密钥调度使用乘法，与标准 RC4 不同。
    static func rc4(key: [Int], data: [Int]) -> [Int] {
        var box = [Int](repeating: 0, count: 256)
        for i in 0..<256 { box[255 - i] = i }
        var j = 0
        for i in 0..<256 {
            j = (j * box[i] + j + key[i % key.count]) % 256
            box.swapAt(i, j)
        }
        var out = [Int](repeating: 0, count: data.count)
        var i = 0
        j = 0
        for index in 0..<data.count {
            i = (i + 1) % 256
            j = (j + box[i]) % 256
            box.swapAt(i, j)
            out[index] = data[index] ^ box[(box[i] + box[j]) % 256]
        }
        return out
    }

    /// SDK 字母表上的 base64 编码，字面量 "=" 填充。
    static func encodeBase64(_ data: [Int], alphabet: String) -> String {
        let table = Array(alphabets[alphabet] ?? alphabets["s3"] ?? "")
        var out: [Character] = []
        var offset = 0
        while offset < data.count {
            let chunk = Array(data[offset..<min(offset + 3, data.count)])
            var block = 0
            for k in 0..<3 { block = (block << 8) | (k < chunk.count ? chunk[k] : 0) }
            let shifts = [18, 12, 6, 0]
            for digit in shifts.prefix(chunk.count + 1) {
                out.append(table[(block >> digit) & 0x3F])
            }
            offset += 3
        }
        let pad = (4 - out.count % 4) % 4
        if pad > 0 { out.append(contentsOf: [Character](repeating: "=", count: pad)) }
        return String(out)
    }
}
