import XCTest
@testable import STV

/// 观影报告统计口径：历史只有每部剧的最新进度，周期按最近一次观看时间划分；
/// 时长是带覆盖范围的估算，无时长记录时为 nil，绝不编造。
final class WatchReportTests: XCTestCase {
    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func progress(_ id: String, source: DramaSource = .hongguo, episode: Int,
                          seconds: Double = 0, duration: Double = 0,
                          tags: [String] = [], updatedAt: Date) -> WatchProgress {
        WatchProgress(series: HGSeries(source: source, seriesId: id, title: "剧\(id)", cover: "", tags: tags),
                      episodeIndex: max(episode - 1, 0), episodeNumber: episode,
                      seconds: seconds, duration: duration, updatedAt: updatedAt)
    }

    private var now: Date { date(2026, 12, 24) }

    func testMonthFiltersByLastWatchedAndSumsEpisodes() {
        let report = WatchReport.make(period: .month, now: now, calendar: calendar, progress: [
            progress("a", episode: 10, updatedAt: date(2026, 12, 1)),
            progress("b", episode: 5, updatedAt: date(2026, 12, 24, 9)),
            progress("c", episode: 99, updatedAt: date(2026, 11, 30)), // 上月，不计入本月
            progress("d", source: .jable, episode: 1, updatedAt: date(2026, 12, 20)), // 长视频不计集数
        ], favorites: [])

        XCTAssertEqual(report.periodLabel, "2026 年 12 月")
        XCTAssertEqual(report.seriesCount, 3)
        XCTAssertEqual(report.longVideoCount, 1)
        XCTAssertEqual(report.episodeTotal, 15)
        XCTAssertEqual(report.activeDays, 3)
        XCTAssertFalse(report.isEmpty)
        XCTAssertEqual(report.deepest.map(\.seriesID), ["hongguo:a", "hongguo:b"])
    }

    func testYearIncludesEarlierMonths() {
        let report = WatchReport.make(period: .year, now: now, calendar: calendar, progress: [
            progress("a", episode: 10, updatedAt: date(2026, 1, 15)),
            progress("b", episode: 5, updatedAt: date(2025, 12, 31)), // 去年
        ], favorites: [])

        XCTAssertEqual(report.periodLabel, "2026 年")
        XCTAssertEqual(report.seriesCount, 1)
        XCTAssertEqual(report.episodeTotal, 10)
    }

    func testEstimatedDurationUsesCurrentEpisodeDurationAndReportsCoverage() {
        let report = WatchReport.make(period: .month, now: now, calendar: calendar, progress: [
            // 看到第 11 集、当前集 100 秒 / 单集 120 秒 → 估算 10×120+100 = 1300 秒
            progress("a", episode: 11, seconds: 100, duration: 120, updatedAt: date(2026, 12, 10)),
            // 无单集时长记录：不进估算，只影响覆盖分母
            progress("b", episode: 30, updatedAt: date(2026, 12, 11)),
        ], favorites: [])

        XCTAssertEqual(report.estimatedSeconds, 1300)
        XCTAssertEqual(report.estimateSeriesCount, 1)
        XCTAssertEqual(report.seriesCount, 2)
        XCTAssertEqual(report.estimatedDurationText, "约 22 分钟")
    }

    func testNoDurationRecordsMeansNoEstimate() {
        let report = WatchReport.make(period: .month, now: now, calendar: calendar, progress: [
            progress("a", episode: 30, updatedAt: date(2026, 12, 10)),
        ], favorites: [])

        XCTAssertNil(report.estimatedSeconds)
        XCTAssertNil(report.estimatedDurationText)
        XCTAssertEqual(report.estimateSeriesCount, 0)
    }

    func testDirtyDurationValuesAreClamped() {
        let report = WatchReport.make(period: .month, now: now, calendar: calendar, progress: [
            // 秒数超过时长、时长异常大：都钳制后再估算，不放大脏数据
            progress("a", episode: 2, seconds: 999_999, duration: 999_999, updatedAt: date(2026, 12, 10)),
            progress("b", episode: 2, seconds: .nan, duration: .infinity, updatedAt: date(2026, 12, 10)),
        ], favorites: [])

        XCTAssertEqual(report.estimateSeriesCount, 1)
        XCTAssertEqual(report.estimatedSeconds, 2 * 6 * 3600)
    }

    func testFavoritesNewVersusUnknownDate() {
        let favA = HGSeries(seriesId: "a", title: "A", cover: "")
        let favB = HGSeries(seriesId: "b", title: "B", cover: "")
        let favC = HGSeries(seriesId: "c", title: "C", cover: "")
        let favD = HGSeries(seriesId: "d", title: "D", cover: "")
        let report = WatchReport.make(period: .month, now: now, calendar: calendar, progress: [], favorites: [
            (favA, date(2026, 12, 5)),                       // 本月新增
            (favB, date(2026, 10, 5)),                       // 旧收藏
            (favC, nil),                                     // 无时间记录
            (favD, Date(timeIntervalSince1970: 0.5)),        // 云端合成时间戳
        ])

        XCTAssertEqual(report.newFavoriteCount, 1)
        XCTAssertEqual(report.totalFavoriteCount, 4)
        XCTAssertEqual(report.favoritesWithoutDate, 2)
        XCTAssertFalse(report.isEmpty)
    }

    func testGenrePreferenceDedupesSeriesAndDropsJunkTags() {
        let fav = HGSeries(seriesId: "a", title: "剧a", cover: "", tags: ["都市", "逆袭"])
        let report = WatchReport.make(period: .month, now: now, calendar: calendar, progress: [
            progress("a", episode: 3, tags: ["都市", " 2026 ", ""], updatedAt: date(2026, 12, 10)),
            progress("b", episode: 3, tags: ["都市", "悬疑"], updatedAt: date(2026, 12, 11)),
            progress("c", episode: 3, tags: [], updatedAt: date(2026, 12, 12)),
        ], favorites: [(fav, date(2026, 12, 3))])

        // a 在历史与新增收藏里是同一部，只计一次，标签取并集（都市 / 逆袭）
        XCTAssertEqual(report.taggedSeriesCount, 2)
        XCTAssertEqual(report.topTags.first, WatchReport.TagCount(tag: "都市", count: 2))
        XCTAssertEqual(Set(report.topTags.map(\.tag)), ["都市", "逆袭", "悬疑"])
    }

    func testEmptyReport() {
        let report = WatchReport.make(period: .month, now: now, calendar: calendar, progress: [
            progress("a", episode: 3, updatedAt: date(2026, 11, 1)),
        ], favorites: [])

        XCTAssertTrue(report.isEmpty)
        XCTAssertEqual(report.seriesCount, 0)
        XCTAssertNil(report.estimatedSeconds)
        XCTAssertTrue(report.topTags.isEmpty)
        XCTAssertTrue(report.deepest.isEmpty)
    }
}
