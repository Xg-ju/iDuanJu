import XCTest
@testable import STV

/// E 流：TVBox 粘贴导入解析 + AirPlay 可投判定（纯函数，不碰内核/播放器）。
final class TVBoxAirPlayTests: XCTestCase {

    // MARK: 导入解析

    func testParseBareURLsOnePerLine() {
        let items = TVBoxImportParser.parse("""
        https://a.example.com/config.json
        https://b.example.com/tv.json
        """)
        XCTAssertEqual(items.map(\.url),
                       ["https://a.example.com/config.json",
                        "https://b.example.com/tv.json"])
        XCTAssertTrue(items.allSatisfy { $0.kind == .sub && $0.name.isEmpty })
    }

    func testParseNamedLines() {
        let items = TVBoxImportParser.parse("""
        我的订阅,https://a.example.com/c.json
        备用源，https://b.example.com/c.json
        直播源 https://c.example.com/live.m3u
        """)
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(items[0].name, "我的订阅")
        XCTAssertEqual(items[1].name, "备用源")
        XCTAssertEqual(items[2].name, "直播源")
        XCTAssertEqual(items[2].kind, .live, "m3u 应自动识别为直播")
    }

    func testParseM3U8AndLiveTxtGuessedLive() {
        let items = TVBoxImportParser.parse("""
        https://a.example.com/channels.m3u8
        https://a.example.com/live.txt
        https://a.example.com/config.txt
        """)
        XCTAssertEqual(items.map(\.kind), [.live, .live, .sub])
    }

    func testParseJSONForms() {
        let array = TVBoxImportParser.parse(
            #"[{"name":"甲","url":"https://a.example.com/c.json"},{"url":"https://b.example.com/l.m3u"}]"#)
        XCTAssertEqual(array.map(\.name), ["甲", ""])
        XCTAssertEqual(array.map(\.kind), [.sub, .live])

        let object = TVBoxImportParser.parse(
            #"{"urls":["https://a.example.com/c.json"]}"#)
        XCTAssertEqual(object.map(\.url), ["https://a.example.com/c.json"])
    }

    func testParseExtractsFromProseAndDedupes() {
        let items = TVBoxImportParser.parse(
            "分享一个源 https://a.example.com/c.json 很好用，再发一次 https://a.example.com/c.json。")
        XCTAssertEqual(items.map(\.url), ["https://a.example.com/c.json"])
    }

    func testParseNoLinkReturnsEmpty() {
        XCTAssertTrue(TVBoxImportParser.parse("").isEmpty)
        XCTAssertTrue(TVBoxImportParser.parse("没有链接的一段话").isEmpty)
        XCTAssertTrue(TVBoxImportParser.parse("ftp://a.example.com/c.json").isEmpty)
    }

    func testParseDefaultKindApplies() {
        let items = TVBoxImportParser.parse("https://a.example.com/list",
                                            defaultKind: .live)
        XCTAssertEqual(items.first?.kind, .live)
    }

    // MARK: AirPlay 判定

    private func stream(headers: [String: String] = [:], key: String = "") -> HGStream {
        HGStream(url: "https://cdn.example.com/v.m3u8", key: key, headers: headers)
    }

    func testAirPlayDirectHTTPSCastable() {
        let blocker = PlaybackCoordinator.airPlayBlocker(
            engineKind: .avplayer,
            source: .remote(URL(string: "https://cdn.example.com/v.m3u8")!, [:]),
            stream: stream(), ready: true)
        XCTAssertNil(blocker)
    }

    func testAirPlayLocalFileCastable() {
        let blocker = PlaybackCoordinator.airPlayBlocker(
            engineKind: .avplayer,
            source: .file(URL(fileURLWithPath: "/tmp/v.mp4")),
            stream: nil, ready: true)
        XCTAssertNil(blocker)
    }

    func testAirPlayMPVNeedsSwitch() {
        let blocker = PlaybackCoordinator.airPlayBlocker(
            engineKind: .mpv,
            source: .remote(URL(string: "https://cdn.example.com/v.mp4")!, [:]),
            stream: stream(), ready: true)
        XCTAssertEqual(blocker, .mpvEngine)
    }

    func testAirPlayLocalProxyBlockedBeforeEngine() {
        // 切引擎也投不了时先说代理原因，不让人白切。
        let blocker = PlaybackCoordinator.airPlayBlocker(
            engineKind: .mpv,
            source: .direct(URL(string: "http://127.0.0.1:8080/pl.m3u8")!),
            stream: stream(), ready: true)
        XCTAssertEqual(blocker, .localProxy)
    }

    func testAirPlayCustomHeadersBlocked() {
        let blocker = PlaybackCoordinator.airPlayBlocker(
            engineKind: .avplayer,
            source: .remote(URL(string: "https://cdn.example.com/v.m3u8")!,
                            ["Referer": "https://site.example.com/"]),
            stream: stream(headers: ["Referer": "https://site.example.com/"]),
            ready: true)
        XCTAssertEqual(blocker, .customHeaders)
    }

    func testAirPlayLocalSchemeBlocked() {
        let loader = HLSPlayback(headers: [:], keyHex: "")
        let blocker = PlaybackCoordinator.airPlayBlocker(
            engineKind: .avplayer,
            source: .stream(loader, "https://cdn.example.com/v.m3u8"),
            stream: stream(), ready: true)
        XCTAssertEqual(blocker, .localScheme)
    }

    func testAirPlayNotReady() {
        XCTAssertEqual(
            PlaybackCoordinator.airPlayBlocker(
                engineKind: .avplayer, source: nil, stream: nil, ready: false),
            .notReady)
    }
}
