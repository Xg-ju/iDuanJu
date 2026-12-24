import XCTest
@testable import STV

final class SerendipityTests: XCTestCase {
    private func series(_ id: String, title: String? = nil, tags: [String] = []) -> HGSeries {
        HGSeries(source: .hongguo, seriesId: id, title: title ?? "剧\(id)", cover: "", tags: tags)
    }

    func testWeightUsesTasteAndWatchedDownweight() {
        var taste = SerendipityTaste()
        taste.tagWeights = ["复仇": 6, "豪门": 3]
        taste.watchedIDs = ["w1"]
        XCTAssertEqual(taste.weight(of: series("a", tags: ["复仇"]), mode: .weighted), 7)
        XCTAssertEqual(taste.weight(of: series("b", tags: ["复仇", "豪门"]), mode: .weighted), 10)
        XCTAssertEqual(taste.weight(of: series("c", tags: ["甜宠"]), mode: .weighted), 1)
        XCTAssertEqual(taste.weight(of: series("w1", tags: ["复仇"]), mode: .weighted), 1.75)
        // 纯随机不看口味与历史。
        XCTAssertEqual(taste.weight(of: series("a", tags: ["复仇"]), mode: .pure), 1)
        XCTAssertEqual(taste.weight(of: series("w1", tags: ["复仇"]), mode: .pure), 1)
    }

    func testNoSignalDegradesToPure() {
        let taste = SerendipityTaste()
        XCTAssertFalse(taste.hasSignal)
        XCTAssertEqual(taste.weight(of: series("a", tags: ["复仇"]), mode: .weighted), 1)
    }

    func testWeightedOrderIsPermutationAndDeterministic() {
        let items = (0..<20).map { series("\($0)", tags: $0 % 3 == 0 ? ["复仇"] : []) }
        var taste = SerendipityTaste()
        taste.tagWeights = ["复仇": 9]
        var rng1 = SerendipityRNG(seed: 42)
        var rng2 = SerendipityRNG(seed: 42)
        let a = SerendipitySampler.weightedOrder(items, taste: taste, mode: .weighted, rng: &rng1)
        let b = SerendipitySampler.weightedOrder(items, taste: taste, mode: .weighted, rng: &rng2)
        XCTAssertEqual(a.map(\.id), b.map(\.id))
        XCTAssertEqual(Set(a.map(\.id)), Set(items.map(\.id)))
    }

    func testDedupByIDAndTitle() {
        let items = [
            series("1", title: "同名剧"),
            series("1", title: "同名剧"),
            HGSeries(source: .huangguo, seriesId: "x", title: "同名剧", cover: ""),
            series("2", title: "另一部")
        ]
        XCTAssertEqual(SerendipitySampler.dedup(items).map(\.id), ["hongguo:1", "hongguo:2"])
    }

    @MainActor
    func testModelSessionDedupAndRefill() async {
        var call = 0
        let model = SerendipityFeedModel(mode: .pure, taste: SerendipityTaste()) {
            call += 1
            let base = call * 100
            return SerendipityPool.Result(
                items: (0..<8).map { HGSeries(source: .hongguo, seriesId: "\(base + $0)", title: "剧\(base + $0)", cover: "") },
                errors: []
            )
        }
        await model.loadInitial()
        XCTAssertEqual(model.queue.count, 8)
        var visited: [String] = []
        for _ in 0..<20 {
            if let cur = model.current { visited.append(cur.id) }
            model.advance()
            // 等补抓任务落定。
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(Set(visited).count, visited.count, "同一会话不应重复出现：\(visited)")
    }

    @MainActor
    func testModelEmptyPoolReportsError() async {
        let model = SerendipityFeedModel(mode: .weighted, taste: SerendipityTaste()) {
            SerendipityPool.Result(items: [], errors: ["没有可用的短剧片源"])
        }
        await model.loadInitial()
        XCTAssertTrue(model.isEmpty)
        XCTAssertEqual(model.loadError, "没有可用的短剧片源")
    }
}
