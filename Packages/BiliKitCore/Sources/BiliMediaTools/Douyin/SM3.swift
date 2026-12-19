import Foundation

/// SM3 国密哈希（GM/T 0004-2012），用于抖音网页端 a_bogus 签名。
///
/// 从 TikTokDownloader `src/encrypt/sm3.py` 移植，同样按 Apache-2.0 授权，
/// 见仓库的 THIRD_PARTY_NOTICES.md。纯函数、无状态，可在任意线程调用。
public enum SM3 {
    private static let iv: [UInt32] = [
        0x7380_166F, 0x4914_B2B9, 0x1724_42D7, 0xDA8A_0600,
        0xA96F_30BC, 0x1631_38AA, 0xE38D_EE4D, 0xB0FB_0E4E
    ]
    private static let t0: UInt32 = 0x79CC_4519
    private static let t1: UInt32 = 0x7A87_9D8A

    @inline(__always)
    private static func rotl(_ x: UInt32, _ n: UInt32) -> UInt32 {
        let s = Int(n % 32)
        if s == 0 { return x }
        return (x << UInt32(s)) | (x >> UInt32(32 - s))
    }

    /// 返回 32 字节摘要。
    public static func hash(_ message: [UInt8]) -> [UInt8] {
        var padded = message
        let bitLength = UInt64(message.count) * 8
        padded.append(0x80)
        while padded.count % 64 != 56 { padded.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) {
            padded.append(UInt8((bitLength >> UInt64(shift)) & 0xFF))
        }

        var state = iv
        var w = [UInt32](repeating: 0, count: 68)
        var w1 = [UInt32](repeating: 0, count: 64)
        var offset = 0
        while offset < padded.count {
            for i in 0..<16 {
                let b = offset + i * 4
                w[i] =
                    (UInt32(padded[b]) << 24) | (UInt32(padded[b + 1]) << 16)
                    | (UInt32(padded[b + 2]) << 8) | UInt32(padded[b + 3])
            }
            for i in 16..<68 {
                var x = w[i - 16] ^ w[i - 9] ^ rotl(w[i - 3], 15)
                x = x ^ rotl(x, 15) ^ rotl(x, 23)
                w[i] = x ^ rotl(w[i - 13], 7) ^ w[i - 6]
            }
            for i in 0..<64 { w1[i] = w[i] ^ w[i + 4] }

            var a = state[0]
            var b = state[1]
            var c = state[2]
            var d = state[3]
            var e = state[4]
            var f = state[5]
            var g = state[6]
            var h = state[7]
            for j in 0..<64 {
                let t = j < 16 ? t0 : t1
                let ss1 = rotl(rotl(a, 12) &+ e &+ rotl(t, UInt32(j)), 7)
                let ss2 = ss1 ^ rotl(a, 12)
                let ff: UInt32 = j < 16 ? (a ^ b ^ c) : ((a & b) | (a & c) | (b & c))
                let gg: UInt32 = j < 16 ? (e ^ f ^ g) : ((e & f) | (~e & g))
                let tt1 = ff &+ d &+ ss2 &+ w1[j]
                let tt2 = gg &+ h &+ ss1 &+ w[j]
                d = c
                c = rotl(b, 9)
                b = a
                a = tt1
                h = g
                g = rotl(f, 19)
                f = e
                e = tt2 ^ rotl(tt2, 9) ^ rotl(tt2, 17)
            }
            state[0] ^= a
            state[1] ^= b
            state[2] ^= c
            state[3] ^= d
            state[4] ^= e
            state[5] ^= f
            state[6] ^= g
            state[7] ^= h
            offset += 64
        }

        var out: [UInt8] = []
        out.reserveCapacity(32)
        for word in state {
            out.append(UInt8((word >> 24) & 0xFF))
            out.append(UInt8((word >> 16) & 0xFF))
            out.append(UInt8((word >> 8) & 0xFF))
            out.append(UInt8(word & 0xFF))
        }
        return out
    }

    public static func hash(_ text: String) -> [UInt8] { hash(Array(text.utf8)) }
}
