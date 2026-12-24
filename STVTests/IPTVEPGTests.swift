import XCTest
@testable import STV

/// 电视直播节目单：m3u 头 EPG 地址 / tvg-id 抽取、XMLTV 解析与匹配。
/// 全部用虚构 example.com 数据，不依赖任何真实节目单源。
final class IPTVEPGTests: XCTestCase {
    private var noon: Date {
        IPTVXMLTV.parseDate("20261224120000 +0800")!
    }

    // MARK: m3u 头与 tvg-id

    func testExtractsEPGURLsAndTvgIDs() throws {
        let text = """
        #EXTM3U x-tvg-url="https://example.com/epg.xml,https://example.com/epg2.xml.gz" url-tvg="https://example.com/alt.xml"
        #EXTINF:-1 tvg-id="cctv1" tvg-name="CCTV1" group-title="央视",CCTV-1 综合
        http://example.com/cctv1.m3u8
        #EXTINF:-1 tvg-id='hunan' group-title="卫视",湖南卫视
        http://example.com/hunan.m3u8
        #EXTINF:-1 group-title="卫视",无ID频道
        http://example.com/noid.m3u8
        """
        let meta = IPTVEPGMeta.extract(from: text)
        XCTAssertEqual(meta.epgURLs, [
            "https://example.com/epg.xml",
            "https://example.com/epg2.xml.gz",
            "https://example.com/alt.xml"
        ])
        let channels = meta.applying(to: try IPTVParser.parse(text))
        XCTAssertEqual(channels.map(\.tvgID), ["cctv1", "hunan", nil])
    }

    func testRelativeEPGURLResolvesAgainstListURL() {
        let meta = IPTVEPGMeta.extract(
            from: "#EXTM3U x-tvg-url=\"epg.xml\"\n#EXTINF:-1,频道\nhttp://example.com/a.m3u8",
            baseURL: URL(string: "https://example.com/lists/tv.m3u"))
        XCTAssertEqual(meta.epgURLs, ["https://example.com/lists/epg.xml"])
        // 非 http(s) 的 EPG 地址不放行。
        XCTAssertNil(IPTVEPGMeta.normalizedEPGURL("file:///etc/epg.xml"))
    }

    func testManualEPGURLOverridesHeader() {
        var source = IPTVSource(
            id: "s1", name: "列表", kind: .paste, urlString: nil,
            channels: [], epgURLs: ["https://example.com/header.xml"],
            importedAt: Date(), updatedAt: Date())
        XCTAssertEqual(IPTVEPGStore.effectiveURLs(for: source),
                       ["https://example.com/header.xml"])
        source.manualEPGURL = "https://example.com/manual.xml"
        XCTAssertEqual(IPTVEPGStore.effectiveURLs(for: source),
                       ["https://example.com/manual.xml"])
    }

    // MARK: XMLTV

    private var xmltv: Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <tv>
          <channel id="cctv1"><display-name>CCTV-1</display-name></channel>
          <channel id="hunan"><display-name>湖南卫视</display-name></channel>
          <programme channel="cctv1" start="20261224110000 +0800" stop="20261224123000 +0800">
            <title>午间新闻</title>
          </programme>
          <programme channel="cctv1" start="20261224123000 +0800">
            <title>今日说法</title>
          </programme>
          <programme channel="cctv1" start="20261224133000 +0800" stop="20261224143000 +0800">
            <title>电视剧场</title>
          </programme>
          <programme channel="hunan" start="20261224113000 +0800" stop="20261224130000 +0800">
            <title>午间剧场</title>
          </programme>
          <programme channel="cctv1" start="20261220110000 +0800" stop="20261220120000 +0800">
            <title>窗口外旧节目</title>
          </programme>
        </tv>
        """.utf8)
    }

    func testParsesXMLTVAndFillsMissingStop() {
        let data = IPTVXMLTV.parse(xmltv, now: noon)
        XCTAssertEqual(data.channelCount, 2)
        let cctv = data.programsByID["cctv1"] ?? []
        // 窗口外（4 天前）节目被过滤；缺 stop 的用下一条开始补齐。
        XCTAssertEqual(cctv.map(\.title), ["午间新闻", "今日说法", "电视剧场"])
        XCTAssertEqual(cctv[1].end, IPTVXMLTV.parseDate("20261224133000 +0800"))
    }

    func testNowNextByTvgIDAndByDisplayName() {
        let data = IPTVXMLTV.parse(xmltv, now: noon)
        let byID = IPTVChannel(name: "CCTV-1 综合", group: "央视", logo: nil,
                               tvgID: "cctv1", urls: ["http://example.com/1.m3u8"])
        let pair = data.nowNext(for: byID, at: noon)
        XCTAssertEqual(pair.now?.title, "午间新闻")
        XCTAssertEqual(pair.next?.title, "今日说法")

        // 没有 tvg-id：频道名归一化对 display-name。
        let byName = IPTVChannel(name: "湖南卫视高清", group: "卫视", logo: nil,
                                 urls: ["http://example.com/2.m3u8"])
        XCTAssertEqual(data.nowNext(for: byName, at: noon).now?.title, "午间剧场")

        // 节目单没覆盖的频道：诚实为空，不编造。
        let uncovered = IPTVChannel(name: "不存在的台", group: "其他", logo: nil,
                                    tvgID: "nope", urls: ["http://example.com/3.m3u8"])
        let empty = data.nowNext(for: uncovered, at: noon)
        XCTAssertNil(empty.now)
        XCTAssertNil(empty.next)
    }

    func testParseDateVariants() {
        XCTAssertEqual(IPTVXMLTV.parseDate("20261224120000 +0800"),
                       IPTVXMLTV.parseDate("20261224120000 +08:00"))
        XCTAssertEqual(IPTVXMLTV.parseDate("20261224040000 +0000"), noon)
        XCTAssertEqual(IPTVXMLTV.parseDate("202612240400Z"), noon)
        XCTAssertNotNil(IPTVXMLTV.parseDate("202612241200"))
        XCTAssertNil(IPTVXMLTV.parseDate("not-a-date"))
        XCTAssertNil(IPTVXMLTV.parseDate("2026"))
    }

    func testNormalizeStripsQualitySuffixes() {
        XCTAssertEqual(IPTVEPGMatch.normalize("CCTV-1 综合高清"), "cctv1")
        XCTAssertEqual(IPTVEPGMatch.normalize("湖南卫视 HD"), "湖南卫视")
        // 剥完太短就不剥，避免误配。
        XCTAssertEqual(IPTVEPGMatch.normalize("高清"), "高清")
    }

    // MARK: 旧存档兼容

    func testDecodesLegacySourceJSONWithoutEPGFields() throws {
        let json = """
        [{"id":"s1","name":"旧列表","kind":"paste","channels":[
          {"name":"CCTV-1","group":"央视","urls":["http://example.com/1.m3u8"],"headers":{}}
        ],"importedAt":"2026-12-20T00:00:00Z","updatedAt":"2026-12-20T00:00:00Z"}]
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let sources = try decoder.decode([IPTVSource].self, from: Data(json.utf8))
        XCTAssertEqual(sources.first?.channels.first?.name, "CCTV-1")
        XCTAssertNil(sources.first?.channels.first?.tvgID)
        XCTAssertNil(sources.first?.epgURLs)
        XCTAssertNil(sources.first?.manualEPGURL)
    }
}
