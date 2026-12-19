import Foundation
import Testing

@testable import BiliMediaTools

/// 真实网络端到端验证，默认跳过。
///
/// 设置环境变量 `BILIKIT_SWIPE_LIVE=1` 后运行：`BILIKIT_SWIPE_LIVE=1 swift test --filter LiveTests`。
let liveEnabled = ProcessInfo.processInfo.environment["BILIKIT_SWIPE_LIVE"] == "1"

@Suite("真实接口联调", .enabled(if: liveEnabled), .serialized)
struct LiveTests {
    @Test func bilibiliDownloadProducesPlayableMP4() async throws {
        let client = BiliClient()
        let info = try await client.resolveInput("https://www.bilibili.com/video/BV1GJ411x7h7/")
        #expect(info.bvid == "BV1GJ411x7h7")
        let play = try await client.fetchPlayInfo(bvid: info.bvid, cid: info.cid)
        #expect(play.hasDash)
        let outDir = SupportPaths.tempDirectory().appendingPathComponent(
            "live-test-bili",
            isDirectory: true
        )
        let url = try await BiliDownloader.download(
            client: client,
            video: info,
            page: info.pages[0],
            preferredQuality: nil,
            outputDirectory: outDir,
            onProgress: { _ in }
        )
        let size =
            (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?
            .int64Value ?? 0
        #expect(size > 100_000)
        print("LIVE bili output:", url.path, size)
        // 交给 AVFoundation 验证是否是可播放的普通 MP4（不是分段）
        let probe = try await FFprobe.probe(url)
        print("LIVE bili probe:", probe)
        #expect(probe.contains("mp4"))
        try? FileManager.default.removeItem(at: outDir)
    }

    @Test func bilibiliCommentPictures() async throws {
        let client = BiliClient()
        let info = try await client.resolveInput("BV1wRUaziE5z")
        let result = try await CommentScanner.scanPage(
            client: client,
            oid: info.aid,
            mode: 2,
            offset: ""
        )
        print(
            "LIVE comment: scanned",
            result.commentsScanned,
            "pictures",
            result.pictures.count,
            "all",
            result.allCount
        )
        #expect(result.commentsScanned > 0)
    }

    @Test func douyinShareResolveAndDownload() async throws {
        let client = DouyinClient()
        let item = try await client.resolveShare(awemeID: "7695376249594582891")
        #expect(item.playURL?.isEmpty == false)
        let outDir = SupportPaths.tempDirectory().appendingPathComponent(
            "live-test-douyin",
            isDirectory: true
        )
        let files = try await DouyinDownloader.download(
            client: client,
            item: item,
            outputDirectory: outDir,
            onProgress: { _ in }
        )
        #expect(files.count == 1)
        let size =
            (try FileManager.default.attributesOfItem(atPath: files[0].path)[.size] as? NSNumber)?
            .int64Value ?? 0
        print("LIVE douyin output:", files[0].path, size)
        #expect(size > 100_000)
        try? FileManager.default.removeItem(at: outDir)
    }

    @Test func douyinFeed() async throws {
        let client = DouyinClient()
        let items = try await client.fetchFeed()
        print(
            "LIVE douyin feed count:",
            items.count,
            items.prefix(3).map { "\($0.id) \($0.authorName): \($0.desc.prefix(20))" }
        )
        #expect(!items.isEmpty)
    }
}

enum FFprobe {
    static func probe(_ url: URL) async throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffprobe")
        process.arguments = [
            "-v", "error", "-show_entries",
            "format=format_name,duration:stream=codec_type,codec_name", "-of", "default=nw=1",
            url.path
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}
