import XCTest
@testable import STV

/// 阶段 D 纯逻辑：混排轮转、内核卡分类、超时降级、分组顺序。
final class StageDTests: XCTestCase {

    func testInterleaveRoundRobinPreservesBucketOrder() {
        let merged = StageDInterleave.merge(
            [["s1", "s2", "s3"], ["d1", "d2"], ["h1"]],
            id: { $0 }
        )
        XCTAssertEqual(merged, ["s1", "d1", "h1", "s2", "d2", "s3"])
    }

    func testInterleaveDedupesByID() {
        let merged = StageDInterleave.merge(
            [["a", "b", "a"], ["b", "c"]],
            id: { $0 }
        )
        XCTAssertEqual(merged, ["a", "b", "c"])
    }

    func testInterleaveEmptyBuckets() {
        XCTAssertEqual(StageDInterleave.merge([[String]](), id: { $0 }), [])
        XCTAssertEqual(StageDInterleave.merge([[], ["x"], []], id: { $0 }), ["x"])
    }

    func testCardKindClassification() {
        XCTAssertEqual(StageDCardKind.of(CoreMediaCard(id: "user:123")), .user)
        XCTAssertEqual(StageDCardKind.of(CoreMediaCard(id: "live:456")), .live)
        var live = CoreMediaCard(id: "789")
        live.isLive = true
        XCTAssertEqual(StageDCardKind.of(live), .live)
        XCTAssertEqual(StageDCardKind.of(CoreMediaCard(id: "789")), .content)
    }

    func testCoreFeedFlattensShelvesAndFiltersDeadEnds() {
        let page = CoreFeedPage(
            hero: nil,
            shelves: [
                CoreShelf(id: "a", title: "收藏夹", aspect: nil,
                          items: [CoreMediaCard(id: "1"), CoreMediaCard(id: "dyn:2")],
                          hasMore: nil, cursor: nil),
                CoreShelf(id: "b", title: "历史", aspect: nil,
                          items: [CoreMediaCard(id: "1"), CoreMediaCard(id: "3")],
                          hasMore: nil, cursor: nil)
            ],
            items: nil, filters: nil, nextCursor: nil, hasMore: nil, prevCursor: nil
        )
        XCTAssertEqual(StageDCoreFeed.cards(from: page).map(\.id), ["1", "3"])
        XCTAssertEqual(
            StageDCoreFeed.shelfCards(from: page, titleContains: ["收藏"]).map(\.id),
            ["1"]
        )
        XCTAssertEqual(
            StageDCoreFeed.shelfCards(from: page, titleContains: ["不存在"]).map(\.id),
            []
        )
    }

    func testGlobalSearchGroupOrderMatchesSpec() {
        XCTAssertEqual(
            GlobalSearchGroup.allCases.map(\.title),
            ["短剧", "抖音", "影视", "小说", "音乐", "用户", "直播"]
        )
    }

    func testMixedItemBadgesAndIDs() {
        let series = HGSeries(source: .plugin("com.example.short"), seriesId: "42",
                              title: "测试剧", cover: "https://example.com/c.jpg",
                              episodeCount: 80)
        let short = MixedFeedItem.series(series, platform: .shortDrama, detail: "示例短剧")
        XCTAssertEqual(short.platform, .shortDrama)
        XCTAssertEqual(short.detail, "示例短剧")
        XCTAssertEqual(short.id, "series:p.com.example.short:42")

        var card = CoreMediaCard(id: "dy1")
        card.title = "抖音作品"
        card.author = "作者"
        let douyin = MixedFeedItem.douyin(card)
        XCTAssertEqual(douyin.platform, .douyin)
        XCTAssertEqual(douyin.subtitle, "@作者")
        XCTAssertEqual(douyin.id, "douyin:dy1")
    }

    func testTimeoutReturnsValueWhenFast() async throws {
        let value = try await StageDTimeout.run(seconds: 5) { 42 }
        XCTAssertEqual(value, 42)
    }

    func testTimeoutThrowsWhenSlow() async {
        do {
            _ = try await StageDTimeout.run(seconds: 0.05) {
                try await Task.sleep(nanoseconds: 2_000_000_000)
                return 1
            }
            XCTFail("should have timed out")
        } catch {
            XCTAssertTrue(error is StageDTimeout.TimedOut)
        }
    }

    func testErrorTextNeedLogin() {
        let api = CoreAPIError(code: "need_login", message: "login required",
                               action: nil, status: 401, verifyPageURL: nil)
        let described = StageDErrorText.describe(api)
        XCTAssertTrue(described.needLogin)
    }
}
