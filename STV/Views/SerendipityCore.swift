import Foundation
import Combine

/// 随便看看（任务 B）：随机短剧的抽样与数据源。
/// 与任务 A 的抖音全屏流并行开发，故全部类型带 Serendipity 前缀、独立成文件，
/// 合并时父级再评估与抖音骨架收敛；这里不依赖 A 的任何新文件。

/// 进入方式：点按骰子 / 摇一摇 = 按收藏题材加权；长按骰子 = 纯随机。
enum SerendipityMode: String, Identifiable {
    case weighted
    case pure
    var id: String { rawValue }
    var label: String { self == .weighted ? "为你随便看看" : "纯随机" }
}

/// 可种子化的 RNG（SplitMix64），让加权洗牌可单测复现；生产用系统熵种子。
struct SerendipityRNG: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    init() {
        var g = SystemRandomNumberGenerator()
        state = g.next()
    }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

/// 用户口味：收藏题材权重 3、观看历史题材权重 1，按 tag 累计。
struct SerendipityTaste {
    var tagWeights: [String: Double] = [:]
    var watchedIDs: Set<String> = []
    var hasSignal: Bool { !tagWeights.isEmpty }

    static func normalize(_ tag: String) -> String {
        tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    @MainActor
    static func current() -> SerendipityTaste {
        var taste = SerendipityTaste()
        for s in LibraryStore.shared.favorites {
            for t in s.tags {
                let k = normalize(t)
                if !k.isEmpty { taste.tagWeights[k, default: 0] += 3 }
            }
        }
        for p in LibraryStore.shared.continueWatching {
            taste.watchedIDs.insert(p.series.id)
            for t in p.series.tags {
                let k = normalize(t)
                if !k.isEmpty { taste.tagWeights[k, default: 0] += 1 }
            }
        }
        return taste
    }

    /// 候选权重：基础 1 + 命中题材权重（封顶，避免单一题材霸屏）；看过的降权到 1/4。
    /// 纯随机模式恒为 1（只保留会话去重，不做任何口味/历史干预）。
    /// 无收藏且无历史（hasSignal == false）时加权模式自然退化为纯随机。
    func weight(of s: HGSeries, mode: SerendipityMode) -> Double {
        guard mode == .weighted, hasSignal else { return 1 }
        var bonus = 0.0
        for t in s.tags {
            bonus += tagWeights[Self.normalize(t)] ?? 0
        }
        var w = 1 + min(bonus, 12)
        if watchedIDs.contains(s.id) { w *= 0.25 }
        return max(w, 0.05)
    }
}

enum SerendipitySampler {
    /// Efraimidis–Spirakis 加权洗牌：key = u^(1/w)，按 key 降序即加权随机排列，
    /// 一次排好整批队列，后续「换一个 / 上下滑」直接取下一条，不重复抽。
    static func weightedOrder(_ items: [HGSeries], taste: SerendipityTaste,
                              mode: SerendipityMode, rng: inout SerendipityRNG) -> [HGSeries] {
        items.map { s -> (HGSeries, Double) in
            let u = Double(rng.next() >> 11) / Double(1 << 53) // [0,1)
            let w = taste.weight(of: s, mode: mode)
            return (s, pow(max(u, 1e-12), 1.0 / w))
        }
        .sorted { $0.1 > $1.1 }
        .map(\.0)
    }

    /// 去重：同 id 只留首个；同名跨源也只留首个（同一部剧换源重复出现没意义）。
    static func dedup(_ items: [HGSeries]) -> [HGSeries] {
        var seenIDs = Set<String>()
        var seenTitles = Set<String>()
        var out: [HGSeries] = []
        for s in items {
            let titleKey = s.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard seenIDs.insert(s.id).inserted else { continue }
            if !titleKey.isEmpty, !seenTitles.insert(titleKey).inserted { continue }
            out.append(s)
        }
        return out
    }
}

/// 候选池抓取：只用现有短剧片源（红果内置/插件、黄果、短剧插件），
/// 排除长视频 / 直播 / 成人 / 平台源；尊重 SourceGate 可见性，不造假数据。
enum SerendipityPool {
    struct Result {
        var items: [HGSeries] = []
        var errors: [String] = []
    }

    @MainActor
    static func fetch() async -> Result {
        var jobs: [() async throws -> [HGSeries]] = []

        // 红果：装了红果插件时走插件（与 Catalog.effectiveSource 路由一致），否则内置榜单。
        let hongguoPlugin = Catalog.effectiveSource(for: .hongguo)
        if hongguoPlugin == .hongguo {
            var rng = SerendipityRNG()
            let genres: [HGRankGenre] = [.all, .human, .comic, .ai]
            let subs: [HGRankSub] = [.hot, .recommend, .new, .mustWatch, .hotSearch]
            for _ in 0..<3 {
                let genre = genres[Int(rng.next() % UInt64(genres.count))]
                let validSubs = subs.filter { genre.subs.contains($0) }
                let sub = validSubs[Int(rng.next() % UInt64(validSubs.count))]
                let offset = [0, 0, 20, 40][Int(rng.next() % 4)]
                jobs.append {
                    try await HongguoClient.shared.rank(sub: sub, genre: genre, offset: offset).items
                }
            }
        }

        // 黄果（仅用户已开启时）。
        if SourceGate.shared.isVisible(.huangguo) {
            var rng = SerendipityRNG()
            let channels = HuangguoClient.aiChannels
            for _ in 0..<2 {
                let ch = channels[Int(rng.next() % UInt64(channels.count))]
                let page = 1 + Int(rng.next() % 3)
                jobs.append { try await HuangguoClient.shared.list(ch, page: page).items }
            }
        }

        // 已开启的短剧插件（含红果插件）：首页/随机分类各取一页。
        let pluginSources = SourceGate.shared.visibleSites.filter {
            $0.pluginID != nil && !$0.isLongVideo && !$0.isLivePlugin && !$0.isAdult
        }
        for source in pluginSources.prefix(6) {
            jobs.append {
                let provider = JSVideoProvider(source: source)
                let cats = provider.categories
                guard let cat = cats.randomElement() else { return [] }
                return try await provider.list(cat, page: 1).items
            }
        }

        guard !jobs.isEmpty else {
            return Result(items: [], errors: ["没有可用的短剧片源"])
        }

        var result = Result()
        await withTaskGroup(of: Swift.Result<[HGSeries], Error>.self) { group in
            for job in jobs {
                group.addTask {
                    do { return .success(try await job()) }
                    catch { return .failure(error) }
                }
            }
            for await r in group {
                switch r {
                case .success(let items): result.items += items
                case .failure(let e): result.errors.append(e.localizedDescription)
                }
            }
        }
        result.items = SerendipitySampler.dedup(result.items.filter(isEligible))
        return result
    }

    @MainActor
    static func isEligible(_ s: HGSeries) -> Bool {
        !s.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !s.source.isLongVideo
            && !s.source.isLivePlugin
            && !s.source.isAdult
            && SourceGate.shared.isVisible(s)
    }
}

/// 全屏流队列模型：整批加权洗牌后顺序消费；接近队尾自动补抓；
/// 同一会话看过的（已滑过/换掉的）不再出现，池子耗尽才允许重洗（仍避开当前条）。
@MainActor
final class SerendipityFeedModel: ObservableObject {
    @Published private(set) var queue: [HGSeries] = []
    @Published private(set) var index: Int = 0
    @Published private(set) var loading = false
    @Published private(set) var loadError: String?
    /// 补抓后仍无新条目：已把现有池子刷完（UI 提示可重刷一轮）。
    @Published private(set) var exhausted = false

    let mode: SerendipityMode
    private var taste: SerendipityTaste
    private var seen: Set<String> = []
    private var rng = SerendipityRNG()
    private let fetcher: () async -> SerendipityPool.Result
    private var refillTask: Task<Void, Never>?

    var current: HGSeries? { queue.indices.contains(index) ? queue[index] : nil }
    var next: HGSeries? { queue.indices.contains(index + 1) ? queue[index + 1] : nil }
    var isEmpty: Bool { queue.isEmpty }

    init(mode: SerendipityMode,
         taste: SerendipityTaste? = nil,
         fetcher: @escaping () async -> SerendipityPool.Result = { await SerendipityPool.fetch() }) {
        self.mode = mode
        self.taste = taste ?? SerendipityTaste()
        self.fetcher = fetcher
        if taste == nil { self.taste = SerendipityTaste.current() }
    }

    func loadInitial() async {
        guard queue.isEmpty, !loading else { return }
        loading = true
        loadError = nil
        let result = await fetcher()
        loading = false
        let fresh = result.items.filter { !seen.contains($0.id) }
        guard !fresh.isEmpty else {
            loadError = result.errors.first ?? "片源暂时没有返回短剧"
            return
        }
        queue = SerendipitySampler.weightedOrder(fresh, taste: taste, mode: mode, rng: &rng)
        index = 0
        if let cur = current { seen.insert(cur.id) }
        prefetchNextDetail()
    }

    /// 换一个 / 下滑到下一条。队尾时先补抓；补不到且池子不止一条则重洗一轮。
    func advance() {
        if index + 1 < queue.count {
            index += 1
            if let cur = current { seen.insert(cur.id) }
            prefetchNextDetail()
            refillIfNeeded()
            return
        }
        refill(thenAdvance: true)
    }

    /// 上滑回上一条（队列内回退，不重新抽）。
    func retreat() {
        guard index > 0 else { return }
        index -= 1
    }

    func jump(to i: Int) {
        guard queue.indices.contains(i), i != index else { return }
        index = i
        if let cur = current { seen.insert(cur.id) }
        prefetchNextDetail()
        refillIfNeeded()
    }

    func retry() async {
        exhausted = false
        if queue.isEmpty {
            await loadInitial()
        } else {
            refill(thenAdvance: index + 1 >= queue.count)
        }
    }

    private func refillIfNeeded() {
        guard queue.count - index <= 5 else { return }
        refill(thenAdvance: false)
    }

    private func refill(thenAdvance: Bool) {
        guard refillTask == nil else { return }
        refillTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.fetcher()
            self.refillTask = nil
            let known = Set(self.queue.map(\.id))
            let fresh = result.items.filter { !self.seen.contains($0.id) && !known.contains($0.id) }
            if !fresh.isEmpty {
                self.exhausted = false
                self.queue += SerendipitySampler.weightedOrder(fresh, taste: self.taste, mode: self.mode, rng: &self.rng)
                if thenAdvance { self.advance() }
                self.prefetchNextDetail()
            } else if thenAdvance {
                // 池子刷完：重洗一轮（避开当前条打头），只有一条时如实提示。
                let pool = self.queue.filter { $0.id != self.current?.id }
                guard !pool.isEmpty else {
                    self.exhausted = true
                    return
                }
                self.seen = self.current.map { [$0.id] } ?? []
                self.queue = SerendipitySampler.weightedOrder(pool, taste: self.taste, mode: self.mode, rng: &self.rng)
                self.index = 0
                if let cur = self.current { self.seen.insert(cur.id) }
                self.prefetchNextDetail()
            } else if self.queue.count - self.index <= 1 {
                self.exhausted = true
            }
        }
    }

    /// 预加载下一条：提前拉详情（Catalog 有缓存，进页即播）+ 封面由邻页 CoverView 承担。
    private func prefetchNextDetail() {
        guard let next else { return }
        Task { _ = try? await Catalog.detail(next) }
    }
}
