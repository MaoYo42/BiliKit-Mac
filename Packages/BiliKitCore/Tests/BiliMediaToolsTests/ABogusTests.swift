import Foundation
import Testing

@testable import BiliMediaTools

@Suite("a_bogus 签名")
struct ABogusTests {
    /// 与 Python 参考实现使用同一组确定性随机序列（LCG），固定移植后的标准输出。
    private static func stubRandom() -> ABogus.RandomSource {
        final class Box: @unchecked Sendable { var x: Int64 = 123_456_789 }
        let box = Box()
        return {
            box.x = (box.x &* 1_103_515_245 &+ 12_345) % (1 << 31)
            return Double(box.x) / Double(1 << 31)
        }
    }

    @Test func sm3KnownVector() {
        let hex = SM3.hash("abc").map { String(format: "%02x", $0) }.joined()
        #expect(hex == "66c7f0f462eeedd9d1f2d46bdc10e4e24167c4875cf2f7a2297da02b8f4ba8e0")
        #expect(SM3.hash("").count == 32)
    }

    @Test func jsBytesUsesUTF16CodeUnits() {
        #expect(ABogus.jsBytes("世a") == [78, 22, 97])
    }

    @Test func matchesPythonReferenceVector() {
        let ua = ABogus.defaultUserAgent
        let ab = ABogus(userAgent: ua, random: Self.stubRandom())
        let v1 = ab.value(
            query: "a=1&b=hello%E4%B8%96%E7%95%8C&msToken=abc",
            nowMs: 1_797_659_400_000
        )
        #expect(
            v1
                == "dyU5hzyiQqRVedFtYOGwCy3lYCj/rBSyM4TKWudPHOPULhFObWP9mceccxois0D7UYpih9I78VUAbDncNtXTpC9pzmpfSoXWlGVn90XLhqN6TeG/LrDze0hFFwBK0QJNlQClEIDRUsMn2jVR9H5FlpMa95F9QRDgbrp9pZS9SEW6fWSkin3hOHggxyGq0D=="
        )

        let ab2 = ABogus(userAgent: ua, random: Self.stubRandom())
        let v2 = ab2.value(
            query: "device_platform=webapp&aid=6383&msToken=xyz",
            body: "k=v&x=2",
            nowMs: 1_797_659_500_000
        )
        #expect(
            v2
                == "dyU5hzyiQqRVedFtYOGwCyalmyj/rBSyZGTKSOnPHPPHLhzccSP9YSHccxOis0m7UYpih9I78VWnbDncNt6TpC9pzmpfSOXSlGVn900Lhqq6TeG/LrDze0hFFwBK0QJNlQClEIDRUsMn2jVR9H5FlpMa95F9QRDgbrp9pZS9SEW6fWSkin3hOHgDxLPt0Sc7"
        )
    }

    @Test func outputShape() {
        let value = ABogus().value(query: "a=1", nowMs: Int64(Date().timeIntervalSince1970 * 1000))
        #expect(value.count > 150)
        #expect(
            value.allSatisfy { $0.isLetter || $0.isNumber || $0 == "/" || $0 == "-" || $0 == "=" }
        )
    }
}
