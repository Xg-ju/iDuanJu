import SwiftUI

// MARK: - 全局搜索聚合（阶段 D）
//
// 一次输入，并发搜现有全部数据源，按 短剧 / 抖音 / 影视 / 小说 / 音乐 / 用户 / 直播
// 分组呈现。每一路都是现有搜索接口（片源插件 search、内核 searchSections、
// 小说插件/书源搜索、音乐聚合搜歌），失败只降级该路并在组内显形，不造假结果。

enum GlobalSearchGroup: String, CaseIterable, Hashable {
    case shortDrama
    case douyin
    case filmTV
    case novel
    case music
    case user
    case live

    var title: String {
        switch self {
        case .shortDrama: return "短剧"
        case .douyin: return "抖音"
        case .filmTV: return "影视"
        case .novel: return "小说"
        case .music: return "音乐"
        case .user: return "用户"
        case .live: return "直播"
        }
    }

    var platform: StageDPlatform {
        switch self {
        case .shortDrama: return .shortDrama
        case .douyin: return .douyin
        case .filmTV: return .filmTV
        case .novel: return .novel
        case .music: return .music
        case .user: return .user
        case .live: return .live
        }
    }

    /// 海报网格组（其余走行列表；直播走横封面网格）。
    var usesPosterGrid: Bool {
        switch self {
        case .shortDrama, .douyin, .filmTV: return true
        case .novel, .music, .user, .live: return false
        }
    }
}

struct GlobalSearchItem: Identifiable, Hashable {
    enum Payload: Hashable {
        case series(HGSeries)
        case douyin(CoreMediaCard)
        case douyinUser(CoreMediaCard)
        case douyinLive(CoreMediaCard)
        case liveCore(CoreMediaCard)
        case novelLegado([LegadoSearchItem])
        case novelPlugin(pluginID: String, item: PluginNovelItem)
        case music(MusicTrack)
    }

    let id: String
    let group: GlobalSearchGroup
    let platform: StageDPlatform
    var detail: String? = nil
    let title: String
    let cover: String
    var meta: String = ""
    var subtitle: String = ""
    let payload: Payload
}

@MainActor
final class GlobalSearchModel: ObservableObject {
    @Published private(set) var term = ""
    @Published private(set) var items: [GlobalSearchGroup: [GlobalSearchItem]] = [:]
    @Published private(set) var failures: [GlobalSearchGroup: [StageDSourceFailure]] = [:]
    @Published private(set) var searching = false
    @Published private(set) var finishedProviders = 0
    @Published private(set) var totalProviders = 0
    private var generation = 0
    private var searchTask: Task<Void, Never>?

    var hasSearched: Bool { !term.isEmpty }
    var totalCount: Int { items.values.reduce(0) { $0 + $1.count } }
    var failureCount: Int { failures.values.reduce(0) { $0 + $1.count } }

    func douyinCards() -> [CoreMediaCard] {
        (items[.douyin] ?? []).compactMap {
            if case .douyin(let card) = $0.payload { return card }
            return nil
        }
    }

    func musicTracks() -> [MusicTrack] {
        (items[.music] ?? []).compactMap {
            if case .music(let track) = $0.payload { return track }
            return nil
        }
    }

    func cancel() {
        generation += 1
        searchTask?.cancel()
        searching = false
    }

    func search(_ raw: String) {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        generation += 1
        let gen = generation
        term = query
        items = [:]
        failures = [:]
        finishedProviders = 0
        searching = true
        LibraryStore.shared.addSearch(query)
        searchTask?.cancel()
        searchTask = Task { await run(query: query, generation: gen) }
    }

    private struct GroupFailure: Sendable {
        var group: GlobalSearchGroup
        var failure: StageDSourceFailure
    }

    private struct ProviderResult: Sendable {
        var items: [GlobalSearchItem] = []
        var failures: [GroupFailure] = []
    }

    private func run(query: String, generation gen: Int) async {
        let providers = Self.providers(query: query)
        totalProviders = providers.count
        await withTaskGroup(of: ProviderResult.self) { group in
            for provider in providers {
                group.addTask { await provider() }
            }
            for await result in group {
                guard gen == generation else { group.cancelAll(); return }
                finishedProviders += 1
                for item in result.items {
                    var list = items[item.group] ?? []
                    if !list.contains(where: { $0.id == item.id }) {
                        list.append(item)
                        items[item.group] = list
                    }
                }
                for entry in result.failures {
                    var list = failures[entry.group] ?? []
                    if !list.contains(where: { $0.sourceKey == entry.failure.sourceKey }) {
                        list.append(entry.failure)
                        failures[entry.group] = list
                    }
                }
            }
        }
        if gen == generation { searching = false }
    }

    // MARK: Provider 装配（全部复用现有搜索）

    private typealias Provider = @Sendable () async -> ProviderResult

    @MainActor
    private static func providers(query: String) -> [Provider] {
        var providers: [Provider] = []
        let gate = SourceGate.shared
        let kernelLinked = StageDCoreFeed.kernelLinked

        // 短剧：shortdrama 插件 + 内核红果（红果插件已装时只走插件，避免同剧两条）。
        let shortSources = gate.searchSources.filter { source in
            guard let pid = source.pluginID else { return false }
            return PluginStore.snapshot(pid)?.manifest.type == .shortdrama
        }
        for source in shortSources {
            providers.append { await pluginSearch(source: source, query: query, group: .shortDrama, platform: .shortDrama) }
        }
        let hasHongguoPlugin = shortSources.contains { $0.pluginID == "com.iduanju.hongguo" }
        if !hasHongguoPlugin {
            providers.append {
                await coreSearch(mode: "hongguo", label: "红果", source: .hongguo,
                                 query: query, group: .shortDrama, platform: .hongguo,
                                 detail: nil, kernelLinked: kernelLinked)
            }
        }

        // 抖音：视频进抖音组，用户卡进用户组，直播卡进直播组。
        providers.append { await douyinSearch(query: query, kernelLinked: kernelLinked) }

        // 影视：video 插件 + 内核人人/TVBox/B站。
        let filmSources = gate.searchSources.filter { source in
            guard let pid = source.pluginID else { return false }
            return PluginStore.snapshot(pid)?.manifest.type == .video
        }
        for source in filmSources {
            providers.append { await pluginSearch(source: source, query: query, group: .filmTV, platform: .filmTV) }
        }
        for (mode, label, source) in [("renren", "人人视频", DramaSource.renren),
                                      ("tvbox", "影视 TVBox", DramaSource.tvbox),
                                      ("bili", "哔哩哔哩", DramaSource.bili)] {
            providers.append {
                await coreSearch(mode: mode, label: label, source: source,
                                 query: query, group: .filmTV, platform: .filmTV,
                                 detail: label, kernelLinked: kernelLinked)
            }
        }

        // 小说：小说插件 + Legado 书源 + 内核番茄/微信读书。
        for plugin in PluginStore.novelPlugins() {
            providers.append { await novelPluginSearch(plugin: plugin, query: query) }
        }
        let legadoSources = LegadoSourceStore.shared.enabled
        if !legadoSources.isEmpty {
            providers.append { await legadoSearch(sources: legadoSources, query: query) }
        }
        for (mode, label, source) in [("fanqie", "番茄小说", DramaSource.fanqie),
                                      ("weread", "微信读书", DramaSource.weread)] {
            providers.append {
                await coreSearch(mode: mode, label: label, source: source,
                                 query: query, group: .novel, platform: .novel,
                                 detail: label, kernelLinked: kernelLinked)
            }
        }

        // 音乐：现有聚合搜歌（音乐插件 + MusicFree + NAS）。配置在主线程先取好再并发。
        let musicSources = MusicStore.shared.enabledOnlineSources
        let nasConfigs = MusicStore.shared.nasConfigs
        providers.append {
            await musicSearch(query: query, enabledSources: musicSources, nasConfigs: nasConfigs)
        }

        // 直播：聚合直播内核 + live 插件。
        providers.append { await liveCoreSearch(query: query, kernelLinked: kernelLinked) }
        let liveSources = gate.searchSources.filter { $0.isLivePlugin }
        for source in liveSources {
            providers.append { await pluginSearch(source: source, query: query, group: .live, platform: .live) }
        }

        return providers
    }

    private static func failure(_ group: GlobalSearchGroup, key: String,
                                label: String, error: Error) -> GroupFailure {
        let described = StageDErrorText.describe(error)
        return GroupFailure(group: group, failure: StageDSourceFailure(
            sourceKey: key, sourceLabel: label,
            message: described.message, needLogin: described.needLogin))
    }

    private static func kernelFailure(_ group: GlobalSearchGroup, key: String,
                                      label: String) -> GroupFailure {
        GroupFailure(group: group, failure: StageDSourceFailure(
            sourceKey: key, sourceLabel: label,
            message: StageDErrorText.kernelUnavailable))
    }

    /// 片源插件搜索（短剧 / 影视 / 直播共用，JSVideoProvider.search）。
    private static func pluginSearch(source: DramaSource, query: String,
                                     group: GlobalSearchGroup,
                                     platform: StageDPlatform) async -> ProviderResult {
        do {
            let page = try await StageDTimeout.run(seconds: 20) {
                try await JSVideoProvider(source: source).search(query, page: 1, cursor: nil)
            }
            let items = page.items.prefix(30).map { series in
                GlobalSearchItem(
                    id: "series:\(series.id)",
                    group: group,
                    platform: platform,
                    detail: source.label,
                    title: series.title,
                    cover: series.cover,
                    meta: Fmt.meta(series),
                    subtitle: series.author ?? series.subtitle ?? "",
                    payload: .series(series)
                )
            }
            return ProviderResult(items: Array(items))
        } catch {
            return ProviderResult(failures: [
                failure(group, key: "plugin:\(source.rawValue)", label: source.label, error: error)
            ])
        }
    }

    /// 内核模式搜索（searchSections）：内容卡进本组，用户卡进用户组，直播卡进直播组。
    private static func coreSearch(mode: String, label: String, source: DramaSource,
                                   query: String, group: GlobalSearchGroup,
                                   platform: StageDPlatform, detail: String?,
                                   kernelLinked: Bool) async -> ProviderResult {
        guard kernelLinked else {
            return ProviderResult(failures: [kernelFailure(group, key: "core:\(mode)", label: label)])
        }
        do {
            let sections = try await StageDTimeout.run(seconds: 20) {
                try await CoreModeClient.shared.searchSections(mode, keyword: query, cursor: "")
            }
            var items: [GlobalSearchItem] = []
            var failures: [GroupFailure] = []
            let cards = StageDCoreFeed.deduped(sections.flatMap { $0.items ?? [] })
            for card in cards.prefix(40) {
                switch StageDCardKind.of(card) {
                case .user:
                    items.append(GlobalSearchItem(
                        id: "user:\(mode):\(card.id)",
                        group: .user,
                        platform: .user,
                        detail: label,
                        title: card.title ?? card.author ?? "用户",
                        cover: CoreModeProvider.coverURL(card.cover) ?? "",
                        subtitle: card.subtitle ?? "",
                        payload: .series(card.hgSeries(source: source))
                    ))
                case .live:
                    items.append(GlobalSearchItem(
                        id: "series:\(source.rawValue):\(card.id)",
                        group: .live,
                        platform: .live,
                        detail: label,
                        title: card.title ?? card.author ?? "直播间",
                        cover: CoreModeProvider.coverURL(card.cover) ?? "",
                        meta: "直播",
                        subtitle: card.author ?? "",
                        payload: .series(card.hgSeries(source: source))
                    ))
                case .content:
                    let series = card.hgSeries(source: source)
                    items.append(GlobalSearchItem(
                        id: "series:\(series.id)",
                        group: group,
                        platform: platform,
                        detail: detail,
                        title: series.title,
                        cover: series.cover,
                        meta: Fmt.meta(series).isEmpty ? (card.modeCoverBadge ?? "") : Fmt.meta(series),
                        subtitle: card.modeMetaLine,
                        payload: .series(series)
                    ))
                }
            }
            if cards.isEmpty, let sectionError = sections.first(where: { !($0.error ?? "").isEmpty })?.error {
                failures.append(GroupFailure(group: group, failure: StageDSourceFailure(
                    sourceKey: "core:\(mode)", sourceLabel: label, message: sectionError)))
            }
            return ProviderResult(items: items, failures: failures)
        } catch {
            return ProviderResult(failures: [
                failure(group, key: "core:\(mode)", label: label, error: error)
            ])
        }
    }

    private static func douyinSearch(query: String, kernelLinked: Bool) async -> ProviderResult {
        guard kernelLinked else {
            return ProviderResult(failures: [
                kernelFailure(.douyin, key: "core:douyin", label: "抖音"),
                kernelFailure(.user, key: "core:douyin:user", label: "抖音用户")
            ])
        }
        do {
            let sections = try await StageDTimeout.run(seconds: 20) {
                try await CoreModeClient.shared.searchSections("douyin", keyword: query, cursor: "")
            }
            var items: [GlobalSearchItem] = []
            let cards = StageDCoreFeed.deduped(sections.flatMap { $0.items ?? [] })
            for card in cards.prefix(40) {
                switch StageDCardKind.of(card) {
                case .user:
                    items.append(GlobalSearchItem(
                        id: "douyinUser:\(card.id)",
                        group: .user,
                        platform: .douyin,
                        detail: "用户",
                        title: card.title ?? card.author ?? "抖音创作者",
                        cover: CoreModeProvider.coverURL(card.cover) ?? "",
                        subtitle: card.subtitle ?? "",
                        payload: .douyinUser(card)
                    ))
                case .live:
                    items.append(GlobalSearchItem(
                        id: "douyinLive:\(card.id)",
                        group: .live,
                        platform: .douyin,
                        detail: "直播",
                        title: card.title ?? card.author ?? "直播间",
                        cover: CoreModeProvider.coverURL(card.cover) ?? "",
                        meta: "直播中",
                        subtitle: card.author.map { "@\($0)" } ?? "",
                        payload: .douyinLive(card)
                    ))
                case .content:
                    let mixed = MixedFeedItem.douyin(card)
                    items.append(GlobalSearchItem(
                        id: mixed.id,
                        group: .douyin,
                        platform: .douyin,
                        title: mixed.title,
                        cover: mixed.cover,
                        meta: mixed.meta,
                        subtitle: mixed.subtitle,
                        payload: .douyin(card)
                    ))
                }
            }
            var failures: [GroupFailure] = []
            if cards.isEmpty, let sectionError = sections.first(where: { !($0.error ?? "").isEmpty })?.error {
                failures.append(GroupFailure(group: .douyin, failure: StageDSourceFailure(
                    sourceKey: "core:douyin", sourceLabel: "抖音", message: sectionError)))
            }
            return ProviderResult(items: items, failures: failures)
        } catch {
            return ProviderResult(failures: [
                failure(.douyin, key: "core:douyin", label: "抖音", error: error)
            ])
        }
    }

    private static func liveCoreSearch(query: String, kernelLinked: Bool) async -> ProviderResult {
        guard kernelLinked else {
            return ProviderResult(failures: [kernelFailure(.live, key: "core:live", label: "聚合直播")])
        }
        do {
            let sections = try await StageDTimeout.run(seconds: 20) {
                try await CoreModeClient.shared.searchSections("live", keyword: query, cursor: "")
            }
            let cards = StageDCoreFeed.deduped(sections.flatMap { $0.items ?? [] })
            let items = cards.prefix(30).map { card in
                GlobalSearchItem(
                    id: "liveCore:\(card.id)",
                    group: .live,
                    platform: .live,
                    detail: card.livePlatformLabel,
                    title: card.title ?? card.author ?? "直播间",
                    cover: CoreModeProvider.coverURL(card.cover) ?? "",
                    meta: card.isRoomOnline ? "直播中" : "未开播",
                    subtitle: card.author ?? "",
                    payload: .liveCore(card)
                )
            }
            var failures: [GroupFailure] = []
            if cards.isEmpty, let sectionError = sections.first(where: { !($0.error ?? "").isEmpty })?.error {
                failures.append(GroupFailure(group: .live, failure: StageDSourceFailure(
                    sourceKey: "core:live", sourceLabel: "聚合直播", message: sectionError)))
            }
            return ProviderResult(items: Array(items), failures: failures)
        } catch {
            return ProviderResult(failures: [
                failure(.live, key: "core:live", label: "聚合直播", error: error)
            ])
        }
    }

    private static func novelPluginSearch(plugin: InstalledPlugin, query: String) async -> ProviderResult {
        do {
            let result = try await StageDTimeout.run(seconds: 20) {
                try await JSNovelProvider(pluginID: plugin.id).search(query, page: 1)
            }
            let items = result.items.prefix(20).map { item in
                GlobalSearchItem(
                    id: "novelPlugin:\(plugin.id):\(item.id)",
                    group: .novel,
                    platform: .novel,
                    detail: plugin.manifest.name,
                    title: item.title,
                    cover: item.cover,
                    meta: item.status,
                    subtitle: [item.author, item.tags.prefix(2).joined(separator: " · ")]
                        .filter { !$0.isEmpty }.joined(separator: " · "),
                    payload: .novelPlugin(pluginID: plugin.id, item: item)
                )
            }
            return ProviderResult(items: Array(items))
        } catch {
            return ProviderResult(failures: [
                failure(.novel, key: "novelPlugin:\(plugin.id)",
                        label: plugin.manifest.name, error: error)
            ])
        }
    }

    /// Legado 书源搜索：并发 8 路（与小说搜索页同口径），同名同作者合并成一条多源结果。
    private static func legadoSearch(sources: [LegadoSource], query: String) async -> ProviderResult {
        let outcome: (items: [LegadoSearchItem], failures: Int) =
            await withTaskGroup(of: (Bool, [LegadoSearchItem]).self) { group in
                var iterator = sources.makeIterator()
                func enqueue() {
                    guard let source = iterator.next() else { return }
                    group.addTask {
                        do {
                            let items = try await StageDTimeout.run(seconds: 15) {
                                try await LegadoClient.run { try LegadoClient.search(source, key: query) }
                            }
                            return (true, items)
                        } catch {
                            return (false, [])
                        }
                    }
                }
                for _ in 0..<min(8, sources.count) { enqueue() }
                var all: [LegadoSearchItem] = []
                var failures = 0
                for await (ok, items) in group {
                    if ok { all += items } else { failures += 1 }
                    enqueue()
                }
                return (all, failures)
            }

        var order: [String] = []
        var buckets: [String: [LegadoSearchItem]] = [:]
        for item in outcome.items {
            let key = item.name + "|" + item.author.trimmingCharacters(in: .whitespaces)
            if buckets[key] == nil { order.append(key); buckets[key] = [] }
            if !(buckets[key]?.contains(where: { $0.id == item.id }) ?? false) {
                buckets[key]?.append(item)
            }
        }
        let items = order.prefix(30).compactMap { key -> GlobalSearchItem? in
            guard let list = buckets[key], let first = list.first else { return nil }
            return GlobalSearchItem(
                id: "novelLegado:\(key)",
                group: .novel,
                platform: .novel,
                detail: list.count > 1 ? "\(list.count) 个书源" : first.sourceName,
                title: first.name,
                cover: list.first { !$0.cover.isEmpty }?.cover ?? "",
                meta: first.kind,
                subtitle: [first.author, first.latest].filter { !$0.isEmpty }
                    .joined(separator: " · "),
                payload: .novelLegado(list)
            )
        }
        var failures: [GroupFailure] = []
        if outcome.failures > 0 {
            failures.append(GroupFailure(group: .novel, failure: StageDSourceFailure(
                sourceKey: "legado",
                sourceLabel: "书源",
                message: "\(outcome.failures)/\(sources.count) 个书源搜索失败，结果可能不完整")))
        }
        return ProviderResult(items: items, failures: failures)
    }

    private static func musicSearch(query: String,
                                    enabledSources: [MusicSourceKind],
                                    nasConfigs: [MusicNASConfig]) async -> ProviderResult {
        let result = await MusicProviderHub.shared.searchPage(
            query: query,
            page: 1,
            limitPerSource: 20,
            enabledSources: enabledSources,
            nasConfigs: nasConfigs
        )
        if result.queriedSources == 0 {
            return ProviderResult(failures: [GroupFailure(group: .music, failure: StageDSourceFailure(
                sourceKey: "music",
                sourceLabel: "音乐",
                message: "还没安装音乐插件或配置 NAS，装好后这里能搜歌"))])
        }
        let items = result.tracks.prefix(30).map { track in
            GlobalSearchItem(
                id: "music:\(track.id)",
                group: .music,
                platform: .music,
                detail: track.sourceDisplayLabel,
                title: track.title,
                cover: track.coverURL,
                meta: track.formattedDuration,
                subtitle: [track.artist, track.album].filter { !$0.isEmpty }
                    .joined(separator: " · "),
                payload: .music(track)
            )
        }
        return ProviderResult(items: Array(items))
    }
}

// MARK: - 页面

struct GlobalSearchView: View {
    var initialQuery: String? = nil
    @StateObject private var model = GlobalSearchModel()
    @ObservedObject private var library = LibraryStore.shared
    @State private var query = ""
    @State private var groupFilter: GlobalSearchGroup?
    @State private var expandedGroups: Set<GlobalSearchGroup> = []
    @State private var douyinRequest: DouyinPlayerRequest?
    @State private var douyinLiveCard: CoreMediaCard?
    @State private var liveRoomCard: CoreMediaCard?
    @State private var authorTarget: AuthorTarget?
    @State private var loginPlatform: DiscoverPlatform?
    @StateObject private var douyinStore = DouyinInteractionStore()
    @StateObject private var douyinAuth = DouyinAuthStore()
    @FocusState private var focused: Bool
    @Environment(\.layoutMetrics) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct AuthorTarget: Identifiable {
        var authorId: String
        var name: String
        var avatar: String?
        var id: String { authorId }
    }

    private var visibleGroups: [GlobalSearchGroup] {
        GlobalSearchGroup.allCases.filter { group in
            if let groupFilter, groupFilter != group { return false }
            return !(model.items[group]?.isEmpty ?? true)
                || !(model.failures[group]?.isEmpty ?? true)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 固定顶栏（参考 MyDouyin 搜索页）：搜索胶囊 + 结果二级 tab + hairline，
            // 结果/落地内容在下方滚动，顶栏不随滚动消失。
            searchField
                .padding(.horizontal, layout.pagePadding)
                .padding(.top, 6)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            if model.hasSearched {
                groupTabs
                    .padding(.horizontal, layout.pagePadding)
            }
            Hairline()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if model.hasSearched {
                        statusLine
                        if visibleGroups.isEmpty {
                            if model.searching {
                                searchingPlaceholder
                            } else {
                                DSEmptyState(
                                    "没有搜到相关结果",
                                    systemImage: "magnifyingglass",
                                    message: "「\(model.term)」在已接入的各路都没找到，换个关键词试试。"
                                )
                                .padding(.top, 32)
                            }
                        } else {
                            ForEach(visibleGroups, id: \.self) { group in
                                groupSection(group)
                            }
                        }
                    } else {
                        landing
                    }
                }
                .padding(.horizontal, layout.pagePadding)
                .padding(.top, 12)
                .padding(.bottom, 32)
            }
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .dsNavigation("全局搜索")
        .task {
            if let initialQuery, !initialQuery.isEmpty, !model.hasSearched {
                query = initialQuery
                model.search(initialQuery)
            } else if !model.hasSearched {
                focused = true
            }
        }
        .onDisappear { model.cancel() }
        .fullScreenCover(item: $douyinRequest) { request in
            DouyinPlayerSheet(request: request)
        }
        .fullScreenCover(item: $douyinLiveCard) { card in
            DouyinLiveRoomView(
                mode: "douyin",
                card: card,
                authStore: douyinAuth,
                onLogin: {
                    douyinLiveCard = nil
                    presentAfterDismiss { loginPlatform = DiscoverPlatform.find("douyin") }
                },
                onClose: { douyinLiveCard = nil }
            )
        }
        .fullScreenCover(item: $liveRoomCard) { card in
            LiveHubRoomView(card: card) { liveRoomCard = nil }
        }
        .sheet(item: $authorTarget) { target in
            DouyinAuthorView(
                mode: "douyin",
                authorId: target.authorId,
                authorName: target.name,
                authorAvatar: target.avatar,
                store: douyinStore,
                onPick: { card, works in
                    authorTarget = nil
                    presentAfterDismiss {
                        if card.isLiveCard {
                            douyinLiveCard = card
                        } else {
                            douyinRequest = DouyinPlayerRequest(
                                items: works, startID: card.id, title: target.name)
                        }
                    }
                },
                onLogin: {
                    authorTarget = nil
                    presentAfterDismiss { loginPlatform = DiscoverPlatform.find("douyin") }
                }
            )
        }
        .sheet(item: $loginPlatform) { platform in
            CoreLoginSheet(platform: platform)
                .onDisappear {
                    if model.hasSearched { model.search(model.term) }
                }
        }
        .accessibilityIdentifier("screen.globalSearch")
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.stv(15, weight: .semibold))
                .foregroundStyle(STVTheme.tertiary)
            TextField("搜短剧、抖音、影视、小说、音乐、用户、直播", text: $query)
                .focused($focused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.stv(15))
                .foregroundStyle(STVTheme.text)
                .submitLabel(.search)
                .onSubmit { submit() }
                .accessibilityIdentifier("globalSearch.input")
            if !query.isEmpty {
                Button {
                    query = ""
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(STVTheme.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除")
            }
            Button("搜索") { submit() }
                .font(.stv(14, weight: .semibold))
                .foregroundStyle(STVTheme.accent)
                .buttonStyle(.plain)
                .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .searchBarWidth()
        .ymControlSurface(Capsule(style: .continuous), floating: true)
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(focused ? STVTheme.accent.opacity(0.65) : Color.clear, lineWidth: 1.5)
        }
        .animation(DS.motion(DS.select, reduce: reduceMotion), value: focused)
    }

    private func submit() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        focused = false
        groupFilter = nil
        expandedGroups = []
        model.search(term)
    }

    private var statusLine: some View {
        HStack(spacing: 8) {
            if model.searching {
                ProgressView().controlSize(.small)
                Text("正在搜各平台…已返回 \(model.finishedProviders)/\(model.totalProviders) 路 · 共 \(model.totalCount) 条")
            } else {
                Text("「\(model.term)」共 \(model.totalCount) 条"
                     + (model.failureCount > 0 ? " · \(model.failureCount) 路失败（组内有说明）" : ""))
            }
            Spacer(minLength: 0)
        }
        .dsFont(12, relativeTo: .caption)
        .foregroundStyle(STVTheme.secondary)
        .accessibilityIdentifier("globalSearch.status")
    }

    /// 结果二级 tab（参考 MyDouyin 综合/视频/直播/用户下划线 tab）：
    /// 全部 + 各组，选中粗体 + 强调色指示条，计数跟在标题后。
    private var groupTabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 22) {
                groupTab(title: "全部", group: nil, count: model.totalCount)
                ForEach(GlobalSearchGroup.allCases, id: \.self) { group in
                    groupTab(title: group.title, group: group,
                             count: model.items[group]?.count ?? 0)
                }
            }
        }
        .compatScrollBounceBasedOnSize(axes: .horizontal)
        .accessibilityIdentifier("globalSearch.resultTabs")
    }

    private func groupTab(title: String, group: GlobalSearchGroup?, count: Int) -> some View {
        let active = groupFilter == group
        return Button {
            DS.tick()
            withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { groupFilter = group }
        } label: {
            VStack(spacing: 5) {
                Text(count > 0 ? "\(title) \(count)" : title)
                    .font(.stv(15, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? STVTheme.text : STVTheme.secondary)
                    .lineLimit(1)
                Capsule()
                    .fill(active ? STVTheme.accent : Color.clear)
                    .frame(width: 28, height: 3)
            }
            .frame(height: 36, alignment: .bottom)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("globalSearch.chip.\(title)")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var searchingPlaceholder: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("各平台搜索中，结果会陆续出现…")
                .dsFont(13, relativeTo: .footnote)
                .foregroundStyle(STVTheme.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 48)
    }

    private var landing: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("一次输入，同时搜短剧插件、抖音、红果、人人/TVBox/B站、小说插件与书源、音乐、抖音用户和聚合直播，结果按组呈现、标明出处。")
                .dsFont(13, relativeTo: .footnote)
                .foregroundStyle(STVTheme.secondary)
                .lineSpacing(3)
            if !library.searchHistory.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    DSSectionHeader(title: "最近搜索", inset: 0) {
                        Button("清空") {
                            withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { library.clearSearch() }
                        }
                        .font(.stv(14, weight: .medium))
                        .foregroundStyle(STVTheme.secondary)
                        .buttonStyle(.plain)
                        .accessibilityLabel("清空最近搜索")
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(library.searchHistory.prefix(12), id: \.self) { word in
                                HStack(spacing: 2) {
                                    Button {
                                        query = word
                                        submit()
                                    } label: {
                                        Text(word)
                                            .font(.stv(13.5, weight: .medium))
                                            .foregroundStyle(STVTheme.text)
                                            .lineLimit(1)
                                            .padding(.leading, 13)
                                            .frame(height: 34)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    Button {
                                        withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { library.removeSearch(word) }
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.stv(10, weight: .bold))
                                            .foregroundStyle(STVTheme.tertiary)
                                            .frame(width: 28, height: 34)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("移除搜索记录")
                                }
                                .background(STVTheme.glass, in: Capsule())
                                .overlay(Capsule().strokeBorder(STVTheme.cardBorder, lineWidth: 0.8))
                            }
                        }
                    }
                    .compatScrollBounceBasedOnSize(axes: .horizontal)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                DSSectionHeader(title: "会搜这些", inset: 0)
                ForEach(GlobalSearchGroup.allCases, id: \.self) { group in
                    HStack(spacing: 10) {
                        Image(systemName: group.platform.symbol)
                            .font(.stv(15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(group.platform.tint, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                        Text(group.title)
                            .dsFont(14, .semibold, relativeTo: .subheadline)
                            .foregroundStyle(STVTheme.text)
                        Text(groupSourceNote(group))
                            .dsFont(12, relativeTo: .caption)
                            .foregroundStyle(STVTheme.tertiary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    private func groupSourceNote(_ group: GlobalSearchGroup) -> String {
        switch group {
        case .shortDrama: return "短剧插件 · 红果"
        case .douyin: return "抖音视频与图文"
        case .filmTV: return "影视插件 · 人人 · TVBox · B站"
        case .novel: return "小说插件 · 书源 · 番茄 · 微信读书"
        case .music: return "音乐插件 · NAS"
        case .user: return "抖音创作者等"
        case .live: return "聚合直播 · 抖音直播 · 直播插件"
        }
    }

    // MARK: 分组结果

    @ViewBuilder
    private func groupSection(_ group: GlobalSearchGroup) -> some View {
        let all = model.items[group] ?? []
        let failures = model.failures[group] ?? []
        let expanded = expandedGroups.contains(group)
        let previewCount = group.usesPosterGrid ? max(9, layout.posterCols * 2) : 6
        let shown = expanded ? all : Array(all.prefix(previewCount))
        VStack(alignment: .leading, spacing: 12) {
            DSSectionHeader(title: group.title, note: all.isEmpty ? nil : "\(all.count)", inset: 0) {
                if all.count > previewCount {
                    Button(expanded ? "收起" : "展开全部") {
                        DS.tick()
                        withAnimation(DS.motion(DS.select, reduce: reduceMotion)) {
                            if expanded { expandedGroups.remove(group) }
                            else { expandedGroups.insert(group) }
                        }
                    }
                    .font(.stv(13, weight: .semibold))
                    .foregroundStyle(STVTheme.accent)
                    .buttonStyle(.plain)
                }
            }
            if all.isEmpty, !failures.isEmpty {
                Text("这一组暂时没搜到，下面是原因。")
                    .dsFont(12, relativeTo: .caption)
                    .foregroundStyle(STVTheme.tertiary)
            }
            if group.usesPosterGrid {
                LazyVGrid(columns: layout.posterGridItems(spacing: 10), spacing: 16) {
                    ForEach(shown) { item in posterCell(item) }
                }
            } else if group == .live {
                LazyVGrid(columns: layout.wideGridItems(spacing: 10), spacing: 16) {
                    ForEach(shown) { item in wideCell(item) }
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                        rowCell(item)
                        if index < shown.count - 1 {
                            Hairline().padding(.leading, 72)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                .dsCard(DS.Radius.lg)
            }
            ForEach(failures) { failure in
                StageDFailureRow(
                    failure: failure,
                    onRetry: { model.search(model.term) },
                    onLogin: { openLogin(for: failure) }
                )
            }
        }
        .accessibilityIdentifier("globalSearch.group.\(group.rawValue)")
    }

    @ViewBuilder
    private func posterCell(_ item: GlobalSearchItem) -> some View {
        let card = StageDPosterCard(
            title: item.title, cover: item.cover, platform: item.platform,
            detail: item.detail, meta: item.meta, subtitle: item.subtitle)
        switch item.payload {
        case .series(let series):
            NavigationLink(value: Route.series(series)) { card }
                .buttonStyle(PressScale(scale: 0.97))
        case .douyin(let card2):
            Button {
                DS.tick()
                douyinRequest = DouyinPlayerRequest(
                    items: model.douyinCards(), startID: card2.id, title: "搜索「\(model.term)」")
            } label: { card }
                .buttonStyle(PressScale(scale: 0.97))
        default:
            card
        }
    }

    @ViewBuilder
    private func wideCell(_ item: GlobalSearchItem) -> some View {
        let card = StageDWideCard(
            title: item.title, cover: item.cover, platform: item.platform,
            detail: item.detail, meta: item.meta, subtitle: item.subtitle,
            liveNow: item.meta.contains("直播中"))
        switch item.payload {
        case .series(let series):
            NavigationLink(value: Route.series(series)) { card }
                .buttonStyle(PressScale(scale: 0.97))
        case .douyinLive(let liveCard):
            Button {
                DS.tick()
                douyinLiveCard = liveCard
            } label: { card }
                .buttonStyle(PressScale(scale: 0.97))
        case .liveCore(let liveCard):
            Button {
                DS.tick()
                liveRoomCard = liveCard
            } label: { card }
                .buttonStyle(PressScale(scale: 0.97))
        default:
            card
        }
    }

    @ViewBuilder
    private func rowCell(_ item: GlobalSearchItem) -> some View {
        let row = HStack(spacing: 12) {
            if item.group == .user {
                CoverView(url: item.cover, corner: 23, maxPixelSize: CoverPixels.thumb)
                    .frame(width: 46, height: 46)
                    .clipShape(Circle())
            } else {
                CoverView(url: item.cover, corner: DS.Radius.sm, maxPixelSize: CoverPixels.thumb)
                    .frame(width: DS.Poster.thumb.width, height: item.group == .music ? DS.Poster.thumb.width : DS.Poster.thumb.height)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .dsFont(15, .semibold, relativeTo: .subheadline)
                        .foregroundStyle(STVTheme.text)
                        .lineLimit(1)
                    StageDPlatformBadge(platform: item.platform, detail: item.detail)
                }
                if !item.subtitle.isEmpty {
                    Text(item.subtitle)
                        .dsFont(12, relativeTo: .caption)
                        .foregroundStyle(STVTheme.secondary)
                        .lineLimit(1)
                }
                if !item.meta.isEmpty {
                    Text(item.meta)
                        .dsFont(11, relativeTo: .caption2)
                        .foregroundStyle(STVTheme.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: item.group == .music ? "play.circle.fill" : "chevron.right")
                .font(.stv(item.group == .music ? 22 : 11, weight: .bold))
                .foregroundStyle(item.group == .music ? STVTheme.accent : STVTheme.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())

        switch item.payload {
        case .series(let series):
            NavigationLink(value: Route.series(series)) { row }
                .buttonStyle(DSRowPress())
        case .novelLegado(let list):
            NavigationLink {
                NovelWebDetailView(items: list).pushedPageGround()
            } label: { row }
                .buttonStyle(DSRowPress())
        case .novelPlugin(let pluginID, let novelItem):
            NavigationLink {
                PluginNovelDetailView(pluginID: pluginID, item: novelItem).pushedPageGround()
            } label: { row }
                .buttonStyle(DSRowPress())
        case .music(let track):
            Button {
                DS.tick()
                MusicPlayerEngine.shared.play(track: track, in: model.musicTracks())
            } label: { row }
                .buttonStyle(DSRowPress())
        case .douyinUser(let user):
            Button {
                DS.tick()
                authorTarget = AuthorTarget(
                    authorId: user.authorId ?? String(user.id.dropFirst(5)),
                    name: user.title ?? user.author ?? "抖音创作者",
                    avatar: user.cover
                )
            } label: { row }
                .buttonStyle(DSRowPress())
        default:
            row
        }
    }

    private func openLogin(for failure: StageDSourceFailure) {
        let mode: String?
        switch failure.sourceKey {
        case "core:douyin", "core:douyin:user": mode = "douyin"
        case "core:hongguo": mode = "hongguo"
        case "core:bili": mode = "bili"
        case "core:renren": mode = "renren"
        case "core:fanqie": mode = "fanqie"
        case "core:weread": mode = "weread"
        case "core:ximalaya": mode = "ximalaya"
        default: mode = nil
        }
        if let mode { loginPlatform = DiscoverPlatform.find(mode) }
    }

    private func presentAfterDismiss(_ action: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: action)
    }
}
