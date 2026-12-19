import Foundation
import Testing

@testable import BiliMediaTools

func fixtureData(_ name: String) throws -> Data {
    guard
        let url = Bundle.module.url(
            forResource: name,
            withExtension: "json",
            subdirectory: "Fixtures"
        )
    else {
        throw NSError(
            domain: "fixture",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "missing fixture \(name)"]
        )
    }
    return try Data(contentsOf: url)
}

func fixtureJSON(_ name: String) throws -> [String: Any] {
    let data = try fixtureData(name)
    guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw NSError(
            domain: "fixture",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "invalid fixture \(name)"]
        )
    }
    return json
}

@Suite("WBI 签名")
struct WBITests {
    @Test func mixinKeyDerivation() {
        let key = WBI.mixinKey(
            imgURL: "https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png",
            subURL: "https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png"
        )
        #expect(key == "ea1db124af3c7062474693fa704f4ff8")
    }

    @Test func signedQueryMatchesReference() {
        let params = [
            "bvid": "BV1GJ411x7h7", "cid": "137649199", "qn": "127", "fnval": "4048", "fnver": "0",
            "fourk": "1"
        ]
        let query = WBI.signedQuery(
            params: params,
            mixinKey: "ea1db124af3c7062474693fa704f4ff8",
            now: 1_700_000_000
        )
        #expect(
            query
                == "bvid=BV1GJ411x7h7&cid=137649199&fnval=4048&fnver=0&fourk=1&qn=127&wts=1700000000&w_rid=2cbb9ff3f8e13e2106af90c229a73c57"
        )
    }
}

@Suite("B 站数据解析")
struct BiliParserTests {
    @Test func viewFixture() throws {
        let json = try fixtureJSON("bili_view")
        let data = try #require(json.dict("data"))
        let info = try #require(BiliParser.videoInfo(fromView: data))
        #expect(info.bvid == "BV1GJ411x7h7")
        #expect(info.aid == 80_433_022)
        #expect(info.pages.count == 1)
        #expect(info.title.contains("Never Gonna Give You Up"))
        #expect(info.cover.hasPrefix("https://"))
    }

    @Test func playURLFixtureUsesDashAndPrefersAVC() throws {
        let json = try fixtureJSON("bili_playurl")
        let data = try #require(json.dict("data"))
        let info = BiliParser.playInfo(fromPlayURL: data)
        #expect(info.hasDash)
        #expect(!info.audioStreams.isEmpty)
        let video = try #require(
            BiliDownloader.pickVideoStream(from: info.videoStreams, preferredQuality: nil)
        )
        #expect(video.isAVC)
        #expect(video.id == info.videoStreams.map { $0.id }.max())
        let audio = try #require(BiliDownloader.pickAudioStream(from: info.audioStreams))
        #expect(audio.codecs.hasPrefix("mp4a"))
        // 匿名访问只拿到 ≤480P 时，高画质选项应标为不可用
        let opt80 = info.qualities.first { $0.id == 80 }
        if let opt80 { #expect(opt80.available == false) }
    }

    @Test func commentMainFixtureCollectsPictures() throws {
        let json = try fixtureJSON("bili_comment_main")
        let data = try #require(json.dict("data"))
        let page = BiliParser.commentPage(fromMain: data)
        #expect(page.comments.count == 4)  // 3 条评论 + 1 条置顶（top_replies）
        #expect(page.allCount == 1318)
        let pictures = page.comments.flatMap { $0.pictures }
        #expect(pictures.count == 3)
        #expect(pictures.allSatisfy { $0.src.hasPrefix("https://") && !$0.src.contains(" ") })
    }

    @Test func subRepliesFixture() throws {
        let json = try fixtureJSON("bili_comment_reply")
        let data = try #require(json.dict("data"))
        let subs = BiliParser.subComments(fromReply: data, rootRpid: 3_760_801_399)
        #expect(subs.count == 20)
        #expect(subs.allSatisfy { $0.isSub && $0.rootRpid == 3_760_801_399 })
    }

    @Test func commentPicturesAreNormalizedToOriginalHTTPS() {
        #expect(
            "http://i0.hdslb.com/bfs/new_dyn/a.png".normalizedImageURL()
                == "https://i0.hdslb.com/bfs/new_dyn/a.png"
        )
        #expect(
            "https://i0.hdslb.com/bfs/new_dyn/a.png@320w_200h.webp".normalizedImageURL()
                == "https://i0.hdslb.com/bfs/new_dyn/a.png"
        )
    }
}

@Suite("抖音数据解析")
struct DouyinParserTests {
    @Test func feedFixture() throws {
        let json = try fixtureJSON("douyin_feed")
        let items = DouyinParser.items(fromFeed: json)
        #expect(items.count == 2)
        let first = try #require(items.first)
        #expect(first.id == "7695376249594582891")
        #expect(first.authorName == "段俊")
        #expect(first.diggCount > 0)
        #expect(first.durationMs == 17467)
        #expect(first.isImagePost == false)
        #expect(first.coverURL?.isEmpty == false)
        #expect(first.playURL?.isEmpty == false)
    }

    @Test func shareRouterFixtureResolvesWatermarkFreeURL() throws {
        let json = try fixtureJSON("douyin_share_router")
        let item = try #require(DouyinParser.item(fromRouterData: json))
        #expect(item.id == "7695376249594582891")
        #expect(item.authorName == "段俊")
        let play = try #require(item.playURL)
        #expect(!play.contains("playwm"))
        #expect(play.contains("/play/") || play.contains("play?"))
        #expect(item.isImagePost == false)
    }

    @Test func extractRouterDataHandlesNestedBracesAndStrings() {
        let html =
            "<script>window._ROUTER_DATA = {\"a\":{\"b\":\"x}y\"},\"c\":[1,2,{\"d\":true}]}</script><script>window.a=1</script>"
        let json = DouyinParser.extractRouterData(fromHTML: html)
        #expect(json?.dict("a")?.string("b") == "x}y")
        #expect(json?.array("c")?.count == 3)
        #expect(DouyinParser.extractRouterData(fromHTML: "<html></html>") == nil)
    }

    @Test func imagePostFromAwemeDict() {
        let aweme: [String: Any] = [
            "aweme_id": "1234567890123456789",
            "desc": "图文作品",
            "aweme_type": 68,
            "author": [
                "nickname": "图文作者",
                "avatar_thumb": ["url_list": ["https://p3.douyinpic.com/avatar.jpg"]]
            ],
            "statistics": [
                "digg_count": 12, "comment_count": 3, "share_count": 1, "collect_count": 4
            ],
            "images": [
                ["url_list": ["https://p3.douyinpic.com/1.jpg", "https://backup/1.jpg"]],
                ["url_list": ["https://p3.douyinpic.com/2.jpg"]]
            ],
            "video": ["duration": 15000, "width": 1080, "height": 1440]
        ]
        let item = DouyinParser.item(fromAweme: aweme)
        #expect(item?.isImagePost == true)
        #expect(item?.imageURLs.count == 2)
        #expect(item?.playURL == nil)
    }
}

@Suite("链接识别")
struct LinkParserTests {
    @Test func bilibiliLinks() {
        #expect(
            LinkParser.bvid(from: "https://www.bilibili.com/video/BV1GJ411x7h7/?p=1")
                == "BV1GJ411x7h7"
        )
        #expect(
            LinkParser.bvid(from: "【标题】 https://m.bilibili.com/video/BV1GJ411x7h7")
                == "BV1GJ411x7h7"
        )
        #expect(LinkParser.aid(from: "https://www.bilibili.com/video/av80433022") == 80_433_022)
        #expect(LinkParser.bvid(from: "av80433022") == nil)
    }

    @Test func douyinLinks() {
        let share = "8.88 复制打开抖音，看看【段俊的作品】 https://www.douyin.com/video/7695376249594582891 02/11"
        #expect(LinkParser.douyinID(from: share) == "7695376249594582891")
        #expect(
            LinkParser.douyinID(
                from: "https://www.iesdouyin.com/share/video/7695376249594582891/?region=CN"
            ) == "7695376249594582891"
        )
        #expect(LinkParser.douyinID(from: "7695376249594582891") == "7695376249594582891")
        #expect(
            LinkParser.douyinID(
                from:
                    "https://www.douyin.com/video/7695376249594582891?modal_id=7695376249594582892"
            ) == "7695376249594582891"
        )
        #expect(LinkParser.douyinID(from: "https://www.douyin.com/") == nil)
    }

    @Test func filenameSanitizing() {
        #expect(SupportPaths.sanitizeFilename("a/b:c*d?e\"f<g>h|i\nj") == "a b c d e f g h i j")
        #expect(SupportPaths.sanitizeFilename("...") == "未命名")
        #expect(SupportPaths.sanitizeFilename("正常 标题").hasPrefix("正常 标题"))
    }
}
