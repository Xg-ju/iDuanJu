import SwiftUI

/// 首页混合流的一条：短剧插件 / 抖音 / 红果统一成海报卡，点开走各自原管线
/// （短剧与红果进详情页，抖音进全屏流定位播放）。
struct MixedFeedItem: Identifiable, Hashable {
    enum Payload: Hashable {
        case series(HGSeries)
        case douyin(CoreMediaCard)
    }

    let id: String
    let platform: StageDPlatform
    var detail: String? = nil
    let title: String
    let cover: String
    var meta: String = ""
    var subtitle: String = ""
    let payload: Payload

    static func series(_ series: HGSeries, platform: StageDPlatform, detail: String?) -> MixedFeedItem {
        MixedFeedItem(
            id: "series:\(series.id)",
            platform: platform,
            detail: detail,
            title: series.title,
            cover: series.cover,
            meta: Fmt.meta(series),
            subtitle: series.author ?? series.subtitle ?? "",
            payload: .series(series)
        )
    }

    static func douyin(_ card: CoreMediaCard) -> MixedFeedItem {
        let likes = DouyinCount.text(card.likeCount).map { "♥ \($0)" } ?? ""
        let meta = card.isPhotosPost ? "图文 \(card.photoCount ?? 0)" : likes
        return MixedFeedItem(
            id: "douyin:\(card.id)",
            platform: .douyin,
            title: card.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? card.title! : "无标题",
            cover: CoreModeProvider.coverURL(card.cover) ?? "",
            meta: meta,
            subtitle: card.author.map { "@\($0)" } ?? "",
            payload: .douyin(card)
        )
    }

    static func hongguo(_ card: CoreMediaCard) -> MixedFeedItem {
        let series = card.hgSeries(source: .hongguo)
        var item = MixedFeedItem.series(series, platform: .hongguo, detail: nil)
        if item.meta.isEmpty { item.meta = card.modeCoverBadge ?? "" }
        if item.subtitle.isEmpty { item.subtitle = card.modeMetaLine }
        return item
    }
}

@MainActor
final class MixedFeedModel: ObservableObject {
    enum Phase: Equatable { case idle, loading, ready, failed }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var buckets: [StageDPlatform: [MixedFeedItem]] = [:]
    @Published private(set) var failures: [StageDSourceFailure] = []
    @Published private(set) var loadingMore = false
    @Published private(set) var loadMoreFailure: String?
    /// 本轮实际尝试接入的路数（短剧插件数 + 抖音 + 红果），状态行用。
    @Published private(set) var attemptedSources = 0

    private var douyinCursor = ""
    private var hongguoCursor = ""
    private var douyinHasMore = false
    private var hongguoHasMore = false
    private var pluginPages: [String: Int] = [:]
    private var pluginHasMore: [String: Bool] = [:]
    private var generation = 0
    private var started = false

    /// 混排结果：全部 = 三桶轮转；单平台筛选 = 该桶原序。
    func items(filter: StageDPlatform?) -> [MixedFeedItem] {
        if let filter { return buckets[filter] ?? [] }
        return StageDInterleave.merge(
            [buckets[.shortDrama] ?? [], buckets[.douyin] ?? [], buckets[.hongguo] ?? []],
            id: \.id
        )
    }

    var douyinCards: [CoreMediaCard] {
        (buckets[.douyin] ?? []).compactMap {
            if case .douyin(let card) = $0.payload { return card }
            return nil
        }
    }

    var hasMore: Bool {
        douyinHasMore || hongguoHasMore || pluginHasMore.values.contains(true)
    }

    var totalCount: Int { buckets.values.reduce(0) { $0 + $1.count } }

    /// 可接入的短剧插件（已启用、过成人门）：红果插件与内核红果同源，混合流只取内核一路避免重复。
    private var shortDramaSources: [DramaSource] {
        SourceGate.shared.visibleSites.filter { source in
            guard let pid = source.pluginID, pid != "com.iduanju.hongguo" else { return false }
            return PluginStore.snapshot(pid)?.manifest.type == .shortdrama
        }
    }

    func startIfNeeded() {
        guard !started else { return }
        started = true
        Task { await load(reset: true) }
    }

    func refresh() async { await load(reset: true) }

    func loadMore() {
        guard phase == .ready, hasMore, !loadingMore else { return }
        Task { await load(reset: false) }
    }

    private struct SourceResult: Sendable {
        var platform: StageDPlatform
        var items: [MixedFeedItem] = []
        var failure: StageDSourceFailure?
        var cursor: String = ""
        var hasMore: Bool = false
        var pluginKey: String? = nil
        var pluginPage: Int = 1
    }

    private func load(reset: Bool) async {
        generation += 1
        let gen = generation
        if reset {
            phase = .loading
            failures = []
            loadMoreFailure = nil
            douyinCursor = ""
            hongguoCursor = ""
            pluginPages = [:]
            pluginHasMore = [:]
        } else {
            loadingMore = true
            loadMoreFailure = nil
        }
        defer { if gen == generation { loadingMore = false } }

        let plugins = Array(shortDramaSources.prefix(4))
        if reset { attemptedSources = plugins.count + 2 }

        var jobs: [Task<SourceResult, Never>] = []
        for source in plugins {
            let page = reset ? 1 : (pluginPages[source.rawValue] ?? 1) + 1
            let shouldFetch = reset || pluginHasMore[source.rawValue] == true
            guard shouldFetch else { continue }
            jobs.append(Task { await Self.fetchShortDrama(source: source, page: page) })
        }
        if reset || douyinHasMore {
            let cursor = reset ? "" : douyinCursor
            jobs.append(Task { await Self.fetchDouyin(cursor: cursor) })
        }
        if reset || hongguoHasMore {
            let cursor = reset ? "" : hongguoCursor
            jobs.append(Task { await Self.fetchHongguo(cursor: cursor) })
        }

        var results: [SourceResult] = []
        for job in jobs { results.append(await job.value) }
        guard gen == generation else { return }

        var nextBuckets = reset ? [StageDPlatform: [MixedFeedItem]]() : buckets
        var nextFailures: [StageDSourceFailure] = []
        // 短剧多插件先各自成桶再轮转，避免一个插件刷屏。
        var shortBuckets: [[MixedFeedItem]] = []
        for result in results {
            if let failure = result.failure { nextFailures.append(failure) }
            switch result.platform {
            case .shortDrama:
                if !result.items.isEmpty { shortBuckets.append(result.items) }
                if let key = result.pluginKey {
                    pluginPages[key] = result.pluginPage
                    pluginHasMore[key] = result.hasMore && result.failure == nil
                }
            case .douyin:
                douyinCursor = result.cursor
                douyinHasMore = result.hasMore && result.failure == nil
                nextBuckets[.douyin] = Self.appending(nextBuckets[.douyin] ?? [], result.items)
            case .hongguo:
                hongguoCursor = result.cursor
                hongguoHasMore = result.hasMore && result.failure == nil
                nextBuckets[.hongguo] = Self.appending(nextBuckets[.hongguo] ?? [], result.items)
            default:
                break
            }
        }
        if !shortBuckets.isEmpty {
            let mergedShort = StageDInterleave.merge(shortBuckets, id: \.id)
            nextBuckets[.shortDrama] = Self.appending(nextBuckets[.shortDrama] ?? [], mergedShort)
        }
        buckets = nextBuckets

        if reset {
            failures = nextFailures
            phase = totalCount > 0 ? .ready : .failed
        } else {
            if !nextFailures.isEmpty {
                loadMoreFailure = nextFailures.map { "\($0.sourceLabel)：\($0.message)" }
                    .joined(separator: "；")
            }
            phase = .ready
        }
    }

    private static func appending(_ existing: [MixedFeedItem],
                                  _ incoming: [MixedFeedItem]) -> [MixedFeedItem] {
        var seen = Set(existing.map(\.id))
        return existing + incoming.filter { seen.insert($0.id).inserted }
    }

    // MARK: 各路取数（失败只降级本路）

    private static func fetchShortDrama(source: DramaSource, page: Int) async -> SourceResult {
        let label = source.label
        do {
            let result = try await StageDTimeout.run(seconds: 20) {
                try await JSVideoProvider(source: source).list(
                    SiteCategory(id: JSVideoProvider.homeID, title: "推荐", path: JSVideoProvider.homeID),
                    page: page
                )
            }
            return SourceResult(
                platform: .shortDrama,
                items: result.items.map { .series($0, platform: .shortDrama, detail: label) },
                hasMore: result.hasMore,
                pluginKey: source.rawValue,
                pluginPage: page
            )
        } catch {
            let described = StageDErrorText.describe(error)
            return SourceResult(
                platform: .shortDrama,
                failure: StageDSourceFailure(
                    sourceKey: "short:\(source.rawValue)",
                    sourceLabel: "短剧 · \(label)",
                    message: described.message,
                    needLogin: described.needLogin
                ),
                pluginKey: source.rawValue,
                pluginPage: page
            )
        }
    }

    private static func fetchDouyin(cursor: String) async -> SourceResult {
        guard StageDCoreFeed.kernelLinked else {
            return SourceResult(
                platform: .douyin,
                failure: StageDSourceFailure(
                    sourceKey: "douyin", sourceLabel: "抖音",
                    message: StageDErrorText.kernelUnavailable
                )
            )
        }
        do {
            let page = try await StageDTimeout.run(seconds: 20) {
                try await CoreModeClient.shared.feed(
                    "douyin", channel: "recommend", cursor: cursor, photos: true)
            }
            let cards = StageDCoreFeed.cards(from: page)
                .filter { StageDCardKind.of($0) == .content }
            return SourceResult(
                platform: .douyin,
                items: cards.map(MixedFeedItem.douyin),
                cursor: page.nextCursor ?? "",
                hasMore: (page.hasMore ?? false) && !(page.nextCursor ?? "").isEmpty && !cards.isEmpty
            )
        } catch {
            let described = StageDErrorText.describe(error)
            return SourceResult(
                platform: .douyin,
                failure: StageDSourceFailure(
                    sourceKey: "douyin", sourceLabel: "抖音",
                    message: described.message, needLogin: described.needLogin
                )
            )
        }
    }

    private static func fetchHongguo(cursor: String) async -> SourceResult {
        guard StageDCoreFeed.kernelLinked else {
            return SourceResult(
                platform: .hongguo,
                failure: StageDSourceFailure(
                    sourceKey: "hongguo", sourceLabel: "红果",
                    message: StageDErrorText.kernelUnavailable
                )
            )
        }
        do {
            let page = try await StageDTimeout.run(seconds: 20) {
                try await CoreModeClient.shared.feed(
                    "hongguo", channel: "discover", cursor: cursor, filter: "theme=all")
            }
            let cards = StageDCoreFeed.cards(from: page)
                .filter { StageDCardKind.of($0) == .content }
            return SourceResult(
                platform: .hongguo,
                items: cards.map(MixedFeedItem.hongguo),
                cursor: page.nextCursor ?? "",
                hasMore: (page.hasMore ?? false) && !(page.nextCursor ?? "").isEmpty && !cards.isEmpty
            )
        } catch {
            let described = StageDErrorText.describe(error)
            return SourceResult(
                platform: .hongguo,
                failure: StageDSourceFailure(
                    sourceKey: "hongguo", sourceLabel: "红果",
                    message: described.message, needLogin: described.needLogin
                )
            )
        }
    }
}

/// 首页「综合」页：短剧 + 抖音 + 红果混排，平台徽章标明出处。
struct MixedHomeFeedView: View {
    @StateObject private var model = MixedFeedModel()
    @ObservedObject private var library = LibraryStore.shared
    @State private var filter: StageDPlatform?
    @State private var douyinRequest: DouyinPlayerRequest?
    @State private var loginPlatform: DiscoverPlatform?
    @Environment(\.layoutMetrics) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var items: [MixedFeedItem] { model.items(filter: filter) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if !library.continueWatching.isEmpty {
                    ContinueRow(items: library.continueWatching)
                }
                if !model.failures.isEmpty, model.phase == .ready {
                    VStack(spacing: 8) {
                        ForEach(model.failures) { failure in
                            StageDFailureRow(
                                failure: failure,
                                onRetry: { Task { await model.refresh() } },
                                onLogin: { openLogin(for: failure) }
                            )
                        }
                    }
                    .padding(.horizontal, layout.pagePadding)
                }
                content
            }
            .padding(.top, 6)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .homePageInset()
        .refreshable { await model.refresh() }
        .task { model.startIfNeeded() }
        .fullScreenCover(item: $douyinRequest) { request in
            DouyinPlayerSheet(request: request)
        }
        .sheet(item: $loginPlatform) { platform in
            CoreLoginSheet(platform: platform)
                .onDisappear { Task { await model.refresh() } }
        }
        .accessibilityIdentifier("home.page.综合")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                DSSectionHeader(title: "综合推荐", inset: 0)
                Spacer(minLength: 0)
                if model.attemptedSources > 0 {
                    Text(statusText)
                        .dsFont(12, relativeTo: .caption)
                        .foregroundStyle(STVTheme.tertiary)
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    filterChip(title: "全部", platform: nil)
                    filterChip(title: "短剧", platform: .shortDrama)
                    filterChip(title: "抖音", platform: .douyin)
                    filterChip(title: "红果", platform: .hongguo)
                }
            }
            .compatScrollBounceBasedOnSize(axes: .horizontal)
        }
        .padding(.horizontal, layout.pagePadding)
    }

    private var statusText: String {
        let ok = max(0, model.attemptedSources - model.failures.count)
        return model.failures.isEmpty
            ? "短剧 · 抖音 · 红果混排"
            : "已接入 \(ok)/\(model.attemptedSources) 路"
    }

    private func filterChip(title: String, platform: StageDPlatform?) -> some View {
        let active = filter == platform
        let count = platform.map { model.buckets[$0]?.count ?? 0 } ?? model.totalCount
        return Button {
            DS.tick()
            withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { filter = platform }
        } label: {
            HStack(spacing: 4) {
                if let platform {
                    Image(systemName: platform.symbol).font(.stv(11, weight: .bold))
                }
                Text(count > 0 ? "\(title) \(count)" : title)
                    .font(.stv(13, weight: active ? .bold : .medium))
            }
            .foregroundStyle(active ? STVTheme.onAccent : STVTheme.secondary)
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background(active ? STVTheme.accent : STVTheme.glass, in: Capsule())
            .overlay(Capsule().strokeBorder(active ? Color.clear : STVTheme.cardBorder, lineWidth: 0.8))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("mixed.filter.\(title)")
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle, .loading:
            LazyVGrid(columns: layout.posterGridItems(spacing: 10), spacing: 16) {
                ForEach(0..<9, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 6) {
                        ShimmerBlock().aspectRatio(3.0 / 4.0, contentMode: .fit)
                        ShimmerBlock(corner: DS.Radius.xs).frame(height: 12)
                    }
                }
            }
            .padding(.horizontal, layout.pagePadding)
        case .failed:
            VStack(spacing: 14) {
                DSEmptyState(
                    "综合流暂时没内容",
                    systemImage: "rectangle.stack",
                    message: "短剧、抖音、红果三路都没拿到数据，原因在下面。装上短剧插件或稍后重试。",
                    actionTitle: "重试"
                ) { Task { await model.refresh() } }
                ForEach(model.failures) { failure in
                    StageDFailureRow(
                        failure: failure,
                        onRetry: { Task { await model.refresh() } },
                        onLogin: { openLogin(for: failure) }
                    )
                }
                NavigationLink(value: Route.plugins) {
                    PillButtonLabel(title: "前往安装插件")
                }
                .buttonStyle(PressScale())
            }
            .padding(.horizontal, layout.pagePadding)
            .padding(.top, 24)
        case .ready:
            if items.isEmpty {
                DSEmptyState(
                    "这一路暂无内容",
                    systemImage: "rectangle.stack",
                    message: "换个平台筛选看看，或下拉刷新。",
                    actionTitle: "看全部"
                ) { filter = nil }
                .padding(.top, 32)
            } else {
                LazyVGrid(columns: layout.posterGridItems(spacing: 10), spacing: 16) {
                    ForEach(items) { item in
                        cell(item)
                            .onAppear {
                                if item.id == items.suffix(6).first?.id {
                                    model.loadMore()
                                }
                            }
                    }
                }
                .padding(.horizontal, layout.pagePadding)
                footer
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 8) {
            if model.loadingMore {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在加载更多…").dsFont(12, relativeTo: .caption)
                        .foregroundStyle(STVTheme.tertiary)
                }
            } else if let failure = model.loadMoreFailure {
                Text("加载更多部分失败：\(failure)")
                    .dsFont(12, relativeTo: .caption)
                    .foregroundStyle(STVTheme.accentWarm)
                    .multilineTextAlignment(.center)
                Button("重试加载更多") { model.loadMore() }
                    .font(.stv(13, weight: .semibold))
                    .foregroundStyle(STVTheme.accent)
                    .buttonStyle(.plain)
            } else if model.hasMore {
                Button("加载更多") { model.loadMore() }
                    .font(.stv(13, weight: .semibold))
                    .foregroundStyle(STVTheme.accent)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("mixed.loadMore")
            } else {
                Text("没有更多了")
                    .dsFont(12, relativeTo: .caption)
                    .foregroundStyle(STVTheme.tertiary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
        .padding(.horizontal, layout.pagePadding)
    }

    @ViewBuilder
    private func cell(_ item: MixedFeedItem) -> some View {
        let card = StageDPosterCard(
            title: item.title,
            cover: item.cover,
            platform: item.platform,
            detail: item.detail,
            meta: item.meta,
            subtitle: item.subtitle
        )
        switch item.payload {
        case .series(let series):
            NavigationLink(value: Route.series(series)) { card }
                .buttonStyle(PressScale(scale: 0.97))
                .accessibilityIdentifier("mixed.item.\(item.id)")
        case .douyin(let douyinCard):
            Button {
                DS.tick()
                douyinRequest = DouyinPlayerRequest(
                    items: model.douyinCards,
                    startID: douyinCard.id,
                    title: "综合推荐"
                )
            } label: { card }
                .buttonStyle(PressScale(scale: 0.97))
                .accessibilityIdentifier("mixed.item.\(item.id)")
        }
    }

    private func openLogin(for failure: StageDSourceFailure) {
        if failure.sourceKey == "douyin" {
            loginPlatform = DiscoverPlatform.find("douyin")
        } else if failure.sourceKey == "hongguo" {
            loginPlatform = DiscoverPlatform.find("hongguo")
        }
    }
}
