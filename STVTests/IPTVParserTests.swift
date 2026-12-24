import XCTest
@testable import STV

/// 电视直播 m3u 解析：用户自备列表的真实形态（http / 非标端口 / 局域网 /
/// 内联头 / 同名多线路 / txt 兜底），与插件导入的严格通道分开测。
final class IPTVParserTests: XCTestCase {
    func testParsesGroupsLogosAndMergesDuplicateLines() throws {
        let text = """
        #EXTM3U x-tvg-url="https://example.com/epg.xml"
        #EXTINF:-1 tvg-id="cctv1" tvg-logo="https://example.com/cctv1.png" group-title="央视",CCTV-1 综合
        http://192.168.1.10:8080/live/cctv1.m3u8
        #EXTINF:-1 group-title="央视",CCTV-1 综合
        https://example.com/backup/cctv1.m3u8?token=abc
        #EXTINF:-1 group-title="卫视;高清",湖南卫视
        http://example.com/hunan.m3u8
        #EXTINF:-1,无分组频道
        rtsp://example.com/stream1
        """
        let channels = try IPTVParser.parse(text)
        XCTAssertEqual(channels.count, 3)
        XCTAssertEqual(channels[0].name, "CCTV-1 综合")
        XCTAssertEqual(channels[0].group, "央视")
        XCTAssertEqual(channels[0].logo, "https://example.com/cctv1.png")
        XCTAssertEqual(channels[0].urls.count, 2)
        XCTAssertEqual(channels[1].group, "卫视")
        XCTAssertEqual(channels[2].group, IPTVParser.ungrouped)
    }

    func testLogoFormsResolveAndNormalize() throws {
        // 单引号 / 无引号 / 备用键 / 相对 / 根相对 / 协议相对 / &amp; / http：
        // 以前只有双引号绝对地址能存下，其余台标一律占位图。
        let text = """
        #EXTM3U
        #EXTINF:-1 tvg-logo='https://example.com/a.png' group-title='央视',单引号
        http://example.com/a.m3u8
        #EXTINF:-1 tvg-logo=http://example.com/b.png group-title=央视,无引号
        http://example.com/b.m3u8
        #EXTINF:-1 logo="logos/c.png",相对路径
        http://example.com/c.m3u8
        #EXTINF:-1 tvg-logo="/img/d.png",根相对
        http://example.com/d.m3u8
        #EXTINF:-1 tvg-logo="//cdn.example.com/e.png",协议相对
        http://example.com/e.m3u8
        #EXTINF:-1 tvg-logo="https://example.com/f.png?w=100&amp;h=50",实体
        http://example.com/f.m3u8
        #EXTINF:-1 tvg-logo="file:///etc/passwd",危险scheme
        http://example.com/g.m3u8
        """
        let channels = try IPTVParser.parse(
            text, baseURL: URL(string: "http://example.com/lists/tv.m3u"))
        XCTAssertEqual(channels.map(\.logo), [
            "https://example.com/a.png",
            "http://example.com/b.png",
            "http://example.com/lists/logos/c.png",
            "http://example.com/img/d.png",
            "http://cdn.example.com/e.png",
            "https://example.com/f.png?w=100&h=50",
            nil,
        ])
        // 无列表 URL（粘贴/文件）时相对台标无从补全，丢弃而不是存坏地址。
        let pasted = try IPTVParser.parse(text)
        XCTAssertNil(pasted[2].logo)
        XCTAssertEqual(pasted[4].logo, "https://cdn.example.com/e.png")
    }

    func testLogoHeadersExcludeCookie() throws {
        let text = """
        #EXTM3U
        #EXTINF:-1 tvg-logo="https://example.com/a.png",频道A
        #EXTVLCOPT:http-user-agent=MyUA/1.0
        #EXTVLCOPT:http-referrer=https://example.com/
        #EXTVLCOPT:http-cookie=session=secret
        http://example.com/a.m3u8
        """
        let channel = try XCTUnwrap(IPTVParser.parse(text).first)
        XCTAssertEqual(channel.logoHeaders,
                       ["User-Agent": "MyUA/1.0", "Referer": "https://example.com/"])
        // 播放器桥接同样只带过滤后的头。
        let source = IPTVSource(id: "s", name: "n", kind: .paste, urlString: nil,
                                channels: [channel], importedAt: Date(), updatedAt: Date())
        let episode = try XCTUnwrap(IPTVPlayback.detail(for: source).episodes.first)
        XCTAssertEqual(LiveHooks.logoHeaders(episode), channel.logoHeaders)
    }

    func testInlineAndVlcHeaders() throws {
        let text = """
        #EXTM3U
        #EXTINF:-1 group-title="测试",频道A
        #EXTVLCOPT:http-user-agent=MyUA/1.0
        #EXTVLCOPT:http-referrer=https://example.com/
        http://example.com/a.m3u8
        #EXTINF:-1 group-title="测试",频道B
        http://example.com/b.m3u8|User-Agent=OtherUA&Referer=https://ref.example.com/
        """
        let channels = try IPTVParser.parse(text)
        XCTAssertEqual(channels.count, 2)
        XCTAssertEqual(channels[0].headers["User-Agent"], "MyUA/1.0")
        XCTAssertEqual(channels[0].headers["Referer"], "https://example.com/")
        XCTAssertEqual(channels[1].urls, ["http://example.com/b.m3u8"])
        XCTAssertEqual(channels[1].headers["User-Agent"], "OtherUA")
        XCTAssertEqual(channels[1].headers["Referer"], "https://ref.example.com/")
    }

    func testRelativeURLsResolveAgainstListURL() throws {
        let text = """
        #EXTM3U
        #EXTINF:-1,相对频道
        live/rel.m3u8
        """
        let channels = try IPTVParser.parse(
            text, baseURL: URL(string: "https://example.com/lists/tv.m3u"))
        XCTAssertEqual(channels.first?.urls, ["https://example.com/lists/live/rel.m3u8"])
    }

    func testGenreTextFallback() throws {
        let text = """
        央视,#genre#
        CCTV-1,http://example.com/cctv1.m3u8
        CCTV-2,http://example.com/cctv2.m3u8
        卫视,#genre#
        湖南卫视,http://example.com/hunan.m3u8
        """
        let channels = try IPTVParser.parse(text)
        XCTAssertEqual(channels.map(\.name), ["CCTV-1", "CCTV-2", "湖南卫视"])
        XCTAssertEqual(channels.map(\.group), ["央视", "央视", "卫视"])
    }

    func testRejectsHLSPlaylistAndEmpty() {
        let hls = """
        #EXTM3U
        #EXT-X-TARGETDURATION:10
        #EXT-X-MEDIA-SEQUENCE:1
        #EXTINF:10,
        seg1.ts
        """
        XCTAssertThrowsError(try IPTVParser.parse(hls)) { error in
            XCTAssertEqual((error as? IPTVParser.Failure), .hlsPlaylist)
        }
        XCTAssertThrowsError(try IPTVParser.parse("  \n ")) { error in
            XCTAssertEqual((error as? IPTVParser.Failure), .empty)
        }
        XCTAssertThrowsError(try IPTVParser.parse("#EXTM3U\n# nothing here")) { error in
            XCTAssertEqual((error as? IPTVParser.Failure), .noChannels)
        }
    }

    func testDropsDangerousSchemes() throws {
        let text = """
        #EXTM3U
        #EXTINF:-1,本地文件
        file:///etc/passwd
        #EXTINF:-1,正常频道
        http://example.com/ok.m3u8
        """
        let channels = try IPTVParser.parse(text)
        XCTAssertEqual(channels.map(\.name), ["正常频道"])
    }

    func testPlaybackDetailIsLiveChannelList() {
        let source = IPTVSource(
            id: "s1", name: "我的列表", kind: .paste, urlString: nil,
            channels: [
                IPTVChannel(name: "CCTV-1", group: "央视", logo: "https://example.com/l.png",
                            urls: ["http://example.com/1.m3u8", "http://example.com/1b.m3u8"]),
                IPTVChannel(name: "湖南卫视", group: "卫视", logo: nil,
                            urls: ["http://example.com/2.m3u8"])
            ],
            importedAt: Date(), updatedAt: Date())
        let detail = IPTVPlayback.detail(for: source)
        XCTAssertTrue(detail.isLive)
        XCTAssertEqual(detail.episodes.count, 2)
        XCTAssertEqual(detail.episodes[0].title, "CCTV-1")
        XCTAssertEqual(detail.episodes[0].page, "央视")
        XCTAssertEqual(detail.episodes[0].vid, "http://example.com/1.m3u8")
        XCTAssertEqual(LiveHooks.sourceCount(detail.episodes[0]), 2)
        XCTAssertEqual(LiveHooks.logo(detail.episodes[0]), "https://example.com/l.png")
        XCTAssertEqual(IPTVPlayback.series(for: source).source, .iptv)
    }

    func testPlatformEntryIsLocalLive() {
        let platform = DiscoverPlatform.find("iptv")
        XCTAssertEqual(platform?.name, "电视直播")
        XCTAssertEqual(platform?.form, .live)
        XCTAssertEqual(platform?.kind, .live)
        XCTAssertEqual(platform?.isLocal, true)
        XCTAssertTrue(PlatformSwitcherGroup.live.platformIDs.contains("iptv"))
    }
}
