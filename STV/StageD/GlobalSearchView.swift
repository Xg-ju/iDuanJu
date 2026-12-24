import SwiftUI

// MARK: - 全局搜索聚合（阶段 D）
//
// 唯一搜索页：一次输入，并发搜现有全部数据源，按 短剧 / 抖音 / 影视 / 小说 /
// 漫画 / 音乐 / 用户 / 直播 / 本地 分组呈现。片源搜索的热搜 / 历史 / 联想 /
// 同名聚合 / 范围筛选（全站 / 文件夹 / 单源）都在本页；每一路都是现有搜索接口，
// 失败只降级该路并在组内显形，不造假结果。

enum GlobalSearchGroup: String, CaseIterable, Hashable {
    case shortDrama
    case douyin
    case filmTV
    case novel
    case manga
    case music
    case user
    case live
    case local

    var title: String {
        switch self {
        case .shortDrama: return "短剧"
        case .douyin: return "抖音"
        case .filmTV: return "影视"
        case .novel: return "小说"
        case .manga: return "漫画"
        case .music: return "音乐"
        case .user: return "用户"
        case .live: return "直播"
        case .local: return "本地"
        }
    }

    var platform: StageDPlatform {
        switch self {
        case .shortDrama: return .shortDrama
        case .douyin: return .douyin
        case .filmTV: return .filmTV
        case .novel: return .novel
        case .manga: return .manga
        case .music: return .music
        case .user: return .user
        case .live: return .live
        case .local: return .local
        }
    }

    /// 海报网格组（其余走行列表；直播走横封面网格）。
    var usesPosterGrid: Bool {
        switch self {
        case .shortDrama, .douyin, .filmTV, .manga: return true
        case .novel, .music, .user, .live, .local: return false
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
        case manga(MangaItem)
        case localBook(NovelBook)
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

    func search(_ raw: String, scope: SearchScopeMode = .all) {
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
        searchTask = Task { await run(query: query, scope: scope, generation: gen) }
    }

    private struct GroupFailure: Sendable {
        var group: GlobalSearchGroup
        var failure: StageDSourceFailure
    }

    private struct ProviderResult: Sendable {
        var items: [GlobalSearchItem] = []
        var failures: [GroupFailure] = []
    }

    private func run(query: String, scope: SearchScopeMode, generation gen: Int) async {
        let providers = Self.providers(query: query, scope: scope)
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
    private static func providers(query: String, scope: SearchScopeMode) -> [Provider] {
        var providers: [Provider] = []
        let gate = SourceGate.shared
        let kernelLinked = StageDCoreFeed.kernelLinked

        // 范围筛选（原片源搜索）：单源 / 文件夹只搜范围内片源，不混其他平台结果。
        switch scope {
        case .single(let source):
            return [scopedProvider(source: source, query: query, kernelLinked: kernelLinked)]
        case .folder(let fid):
            let folder = gate.homeFolders.first { $0.id == fid }
            let keys = Set(folder?.sourceKeys ?? [])
            let targets = gate.searchSources.filter { keys.contains("site:" + $0.rawValue) }
            if targets.isEmpty {
                return [{ ProviderResult(failures: [GroupFailure(
                    group: .filmTV,
                    failure: StageDSourceFailure(
                        sourceKey: "folder:\(fid)", sourceLabel: folder?.name ?? "文件夹",
                        message: "所选文件夹已不存在或组内没有可用片源，请切换搜索范围后重试"))]) }]
            }
            return targets.map { scopedProvider(source: $0, query: query, kernelLinked: kernelLinked) }
        case .all:
            break
        }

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
                                      ("tvbox", "TVBox", DramaSource.tvbox),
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

        // 漫画：已启用漫画插件逐源搜（成人源跟随成人漫画开关）。
        for source in MangaSourceID.allCases where !source.isAdult || gate.showAdultManga {
            providers.append { await mangaSearch(source: source, query: query) }
        }

        // 本地：收藏 / 观看历史 / 小说书架按标题（+作者）匹配，离线可用。
        let localFavorites = LibraryStore.shared.favorites
        let localHistory = LibraryStore.shared.continueWatching
        let localBooks = NovelStore.shared.books
        providers.append {
            localSearch(query: query, favorites: localFavorites,
                        history: localHistory, books: localBooks)
        }

        return providers
    }

    /// 范围内单源搜索：按插件类型落组；内置源走各自 provider / 红果内核。
    @MainActor
    private static func scopedProvider(source: DramaSource, query: String,
                                       kernelLinked: Bool) -> Provider {
        if source.pluginID != nil {
            let type = source.pluginID.flatMap { PluginStore.snapshot($0)?.manifest.type }
            let group: GlobalSearchGroup = type == .shortdrama ? .shortDrama
                : (type == .live ? .live : .filmTV)
            let platform: StageDPlatform = group == .shortDrama ? .shortDrama
                : (group == .live ? .live : .filmTV)
            return { await pluginSearch(source: source, query: query, group: group, platform: platform) }
        }
        if source == .hongguo {
            return {
                await coreSearch(mode: "hongguo", label: "红果", source: .hongguo,
                                 query: query, group: .shortDrama, platform: .hongguo,
                                 detail: nil, kernelLinked: kernelLinked)
            }
        }
        return {
            do {
                guard let provider = Sites.provider(source) else {
                    return ProviderResult(failures: [GroupFailure(
                        group: .filmTV,
                        failure: StageDSourceFailure(
                            sourceKey: "site:\(source.rawValue)", sourceLabel: source.label,
                            message: "该片源暂不支持搜索"))])
                }
                let page = try await StageDTimeout.run(seconds: 20) {
                    try await provider.search(query, page: 1)
                }
                let items = page.items.prefix(30).map { series in
                    GlobalSearchItem(
                        id: "series:\(series.id)", group: .filmTV, platform: .filmTV,
                        detail: source.label, title: series.title, cover: series.cover,
                        meta: Fmt.meta(series), subtitle: series.author ?? series.subtitle ?? "",
                        payload: .series(series))
                }
                return ProviderResult(items: Array(items))
            } catch {
                return ProviderResult(failures: [
                    failure(.filmTV, key: "site:\(source.rawValue)", label: source.label, error: error)
                ])
            }
        }
    }

    private static func mangaSearch(source: MangaSourceID, query: String) async -> ProviderResult {
        do {
            let page = try await StageDTimeout.run(seconds: 20) {
                try await source.provider.search(query, page: 1)
            }
            let items = page.items.prefix(30).map { item in
                GlobalSearchItem(
                    id: "manga:\(item.id)", group: .manga, platform: .manga,
                    detail: source.label, title: item.title, cover: item.cover,
                    meta: item.latest,
                    subtitle: [item.author, item.tags.prefix(2).joined(separator: " · ")]
                        .filter { !$0.isEmpty }.joined(separator: " · "),
                    payload: .manga(item))
            }
            return ProviderResult(items: Array(items))
        } catch {
            return ProviderResult(failures: [
                failure(.manga, key: "manga:\(source.rawValue)", label: source.label, error: error)
            ])
        }
    }

    nonisolated private static func localSearch(query: String, favorites: [HGSeries],
                                    history: [WatchProgress], books: [NovelBook]) -> ProviderResult {
        func matches(_ title: String, _ author: String?) -> Bool {
            title.localizedCaseInsensitiveContains(query)
                || (author?.localizedCaseInsensitiveContains(query) ?? false)
        }
        var items: [GlobalSearchItem] = []
        var seenSeries = Set<String>()
        for series in favorites where matches(series.title, series.author) {
            guard seenSeries.insert(series.id).inserted else { continue }
            items.append(GlobalSearchItem(
                id: "localFav:\(series.id)", group: .local, platform: .local,
                detail: "收藏", title: series.title, cover: series.cover,
                meta: Fmt.meta(series), subtitle: series.source.label,
                payload: .series(series)))
        }
        for progress in history where matches(progress.series.title, progress.series.author) {
            guard seenSeries.insert(progress.series.id).inserted else { continue }
            items.append(GlobalSearchItem(
                id: "localHist:\(progress.series.id)", group: .local, platform: .local,
                detail: "观看历史", title: progress.series.title, cover: progress.series.cover,
                meta: progress.resumeLabel, subtitle: progress.series.source.label,
                payload: .series(progress.series)))
        }
        for book in books where matches(book.title, book.author) {
            items.append(GlobalSearchItem(
                id: "localBook:\(book.id)", group: .local, platform: .local,
                detail: "书架", title: book.title, cover: book.coverURL ?? "",
                meta: book.chapters.isEmpty ? "" : "\(book.chapters.count) 章",
                subtitle: book.author ?? "", payload: .localBook(book)))
        }
        return ProviderResult(items: Array(items.prefix(30)))
    }

    nonisolated private static func failure(_ group: GlobalSearchGroup, key: String,
                                label: String, error: Error) -> GroupFailure {
        let described = StageDErrorText.describe(error)
        return GroupFailure(group: group, failure: StageDSourceFailure(
            sourceKey: key, sourceLabel: label,
            message: described.message, needLogin: described.needLogin))
    }

    nonisolated private static func kernelFailure(_ group: GlobalSearchGroup, key: String,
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
    var initialSource: DramaSource? = nil
    var initialFolderID: String? = nil
    @StateObject private var model = GlobalSearchModel()
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var gate = SourceGate.shared
    @State private var query = ""
    @State private var scopeMode: SearchScopeMode
    @State private var showSourcePicker = false
    @AppStorage("stv.search.groupSameTitle") private var groupSameTitle = true
    @State private var pickedGroup: SearchResultGroup?
    @State private var suggestions: [HGSeries] = []
    @State private var suggestionTask: Task<Void, Never>?
    @State private var hot: [HGSeries] = []
    @State private var hotError: Error?
    @State private var hotLoaded = false
    @State private var hotGeneration = 0
    @State private var hotExpanded = false
    @State private var discoverSeed = 0
    @State private var discover: [String] = []
    @State private var readingBook: NovelBook?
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
    @Environment(\.dismiss) private var dismiss
    @State private var dismissChain = DismissChain()
    @Environment(\.layoutMetrics) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @MainActor
    init(initialQuery: String? = nil, initialSource: DramaSource? = nil,
         initialFolderID: String? = nil) {
        self.initialQuery = initialQuery
        self.initialSource = initialSource
        self.initialFolderID = initialFolderID
        if let initialFolderID,
           SourceGate.shared.homeFolders.contains(where: { $0.id == initialFolderID }) {
            _scopeMode = State(initialValue: .folder(initialFolderID))
        } else if let initialSource,
                  SourceGate.shared.searchSources.contains(initialSource) {
            _scopeMode = State(initialValue: .single(initialSource))
        } else {
            _scopeMode = State(initialValue: .all)
        }
    }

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
            HStack(spacing: 8) {
                // push 形态标准返回钮（收敛批6）：与搜索胶囊同一行，
                // 不再叠 dsNavigation 的第二层顶栏。sheet 根形态点它关 sheet。
                DSBackButton { dismiss() }
                if gate.searchSources.count > 1 { scopeButton }
                searchField
            }
            .padding(.horizontal, layout.pagePadding)
            .padding(.top, DS.Space.pageTop)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !atMentionCandidates.isEmpty {
                atMentionRow
                    .padding(.horizontal, layout.pagePadding)
                    .padding(.bottom, 8)
            }
            if model.hasSearched && !isTyping {
                groupTabs
                    .padding(.horizontal, layout.pagePadding)
            }
            Hairline()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if isTyping {
                        suggestionList
                    } else if model.hasSearched {
                        statusLine
                        if visibleGroups.isEmpty {
                            if model.searching {
                                searchingPlaceholder
                            } else {
                                DSEmptyState(
                                    "没有找到相关结果",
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
                .padding(.bottom, DS.Space.pageBottom)
            }
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .background(STVTheme.bg.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task {
            if let initialQuery, !initialQuery.isEmpty, !model.hasSearched {
                query = initialQuery
                model.search(initialQuery, scope: scopeMode)
            } else if !model.hasSearched {
                focused = true
            }
            if !hotLoaded { await loadHot() }
        }
        .onDisappear { model.cancel(); suggestionTask?.cancel() }
        .compatOnChange(of: query) { updateSuggestions($0) }
        .compatOnChange(of: hot.count) { _ in reshuffle() }
        .compatOnChange(of: discoverSeed) { _ in reshuffle() }
        .sheet(isPresented: $showSourcePicker) {
            SearchSourcePickerSheet(
                sources: gate.searchSources,
                folders: gate.homeFolders,
                activeScope: scopeMode,
                displayName: displayName(for:),
                onSelectScope: { next in
                    scopeMode = next
                    suggestionTask?.cancel()
                    suggestions = []
                    if model.hasSearched { model.search(model.term, scope: next) }
                }
            )
        }
        .sheet(item: $pickedGroup) { group in
            SearchGroupSourcesSheet(
                group: group,
                displayName: displayName(for:),
                onSelect: { selected in
                    pickedGroup = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        Router.push(.series(selected))
                    }
                }
            )
        }
        .fullScreenCover(item: $readingBook) { book in
            NovelReaderView(book: NovelStore.shared.book(book.id) ?? book)
        }
        .fullScreenCover(item: $douyinRequest) { request in
            DouyinPlayerSheet(request: request)
        }
        .fullScreenCover(item: $douyinLiveCard, onDismiss: { dismissChain.runPending() }) { card in
            DouyinLiveRoomView(
                mode: "douyin",
                card: card,
                authStore: douyinAuth,
                onLogin: {
                    dismissChain.schedule { loginPlatform = DiscoverPlatform.find("douyin") }
                    douyinLiveCard = nil
                },
                onClose: { douyinLiveCard = nil }
            )
        }
        .fullScreenCover(item: $liveRoomCard) { card in
            LiveHubRoomView(card: card) { liveRoomCard = nil }
        }
        .sheet(item: $authorTarget, onDismiss: { dismissChain.runPending() }) { target in
            DouyinAuthorView(
                mode: "douyin",
                authorId: target.authorId,
                authorName: target.name,
                authorAvatar: target.avatar,
                store: douyinStore,
                onPick: { card, works in
                    dismissChain.schedule {
                        if card.isLiveCard {
                            douyinLiveCard = card
                        } else {
                            douyinRequest = DouyinPlayerRequest(
                                items: works, startID: card.id, title: target.name)
                        }
                    }
                    authorTarget = nil
                },
                onLogin: {
                    dismissChain.schedule { loginPlatform = DiscoverPlatform.find("douyin") }
                    authorTarget = nil
                }
            )
        }
        .sheet(item: $loginPlatform) { platform in
            CoreLoginSheet(platform: platform)
                .onDisappear {
                    if model.hasSearched { model.search(model.term, scope: scopeMode) }
                }
        }
        .accessibilityIdentifier("screen.globalSearch")
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.stv(15, weight: .semibold))
                .foregroundStyle(STVTheme.tertiary)
            TextField("搜短剧、抖音、影视、小说、漫画、音乐、直播", text: $query)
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
        .padding(.horizontal, DS.Space.page)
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
        var term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        // `@片源名 剧名` 内联锁定单源（原片源搜索语法）。
        if term.hasPrefix("@"), let spaceIdx = term.firstIndex(of: " ") {
            let token = String(term[term.index(after: term.startIndex)..<spaceIdx])
            let rest = String(term[term.index(after: spaceIdx)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !token.isEmpty, !rest.isEmpty,
               let matched = gate.searchSources.first(where: {
                   PinyinMatcher.matches(displayName(for: $0), rawId: $0.rawValue, query: token)
               }) {
                scopeMode = .single(matched)
                term = rest
                query = rest
            }
        }
        focused = false
        groupFilter = nil
        expandedGroups = []
        suggestionTask?.cancel()
        suggestions = []
        model.search(term, scope: scopeMode)
    }

    private func displayName(for source: DramaSource) -> String {
        SourceGate.shared.displayLabel(for: "site:" + source.rawValue, fallback: source.label)
    }

    private var scopeTitle: String {
        switch scopeMode {
        case .all: return "全部"
        case .folder(let fid):
            return gate.homeFolders.first { $0.id == fid }?.name ?? "文件夹"
        case .single(let source): return displayName(for: source)
        }
    }

    private var scopeButton: some View {
        Button {
            DS.tick()
            showSourcePicker = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: scopeMode == .all ? "globe" : "scope")
                    .font(.stv(12, weight: .semibold))
                    .foregroundStyle(STVTheme.accent)
                Text(scopeTitle)
                    .font(.stv(DS.FontSize.chipSmall, weight: .semibold))
                    .foregroundStyle(STVTheme.text)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.stv(10, weight: .bold))
                    .foregroundStyle(STVTheme.secondary)
            }
            .padding(.horizontal, DS.Space.md)
            .frame(height: 42)
            .contentShape(Capsule())
            .ymControlSurface(Capsule(style: .continuous), floating: true)
        }
        .buttonStyle(GlassPress())
        .accessibilityLabel("搜索范围，当前\(scopeTitle)")
        .accessibilityIdentifier("globalSearch.scope")
    }

    private var atMentionCandidates: [DramaSource] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("@"), !trimmed.contains(" ") else { return [] }
        let keyword = String(trimmed.dropFirst())
        return gate.searchSources.filter {
            PinyinMatcher.matches(displayName(for: $0), rawId: $0.rawValue, query: keyword)
        }.prefix(6).map { $0 }
    }

    private var atMentionRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                Text("@锁定片源:")
                    .font(.stv(DS.FontSize.footnote, weight: .semibold))
                    .foregroundStyle(STVTheme.secondary)
                ForEach(atMentionCandidates, id: \.self) { candidate in
                    Button {
                        DS.tick()
                        scopeMode = .single(candidate)
                        query = ""
                        focused = true
                    } label: {
                        Text(displayName(for: candidate))
                            .font(.stv(DS.FontSize.chipSmall, weight: .semibold))
                            .foregroundStyle(STVTheme.accent)
                            .padding(.horizontal, DS.Space.md).frame(height: 28)
                            .background(STVTheme.accentSoft, in: Capsule())
                    }
                    .buttonStyle(PressScale())
                }
            }
        }
        .compatScrollBounceBasedOnSize(axes: .horizontal)
    }

    /// 输入中（未提交当前词）：联想列表，所输词置顶 + 历史命中 + 单源插件联想。
    private var isTyping: Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return !term.isEmpty && term != model.term && !term.hasPrefix("@")
    }

    private var suggestionList: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let historyHits = library.searchHistory
            .filter { !term.isEmpty && $0 != term && $0.localizedCaseInsensitiveContains(term) }
            .prefix(5)
        let pluginHits = suggestions.filter { $0.title != term }
        return VStack(alignment: .leading, spacing: 0) {
            if !term.isEmpty {
                Button { submit() } label: {
                    suggestionRow(icon: "magnifyingglass", title: term, trailing: "搜索")
                }
                .buttonStyle(DSRowPress())
                .accessibilityIdentifier("globalSearch.suggestion.typed")
                if !historyHits.isEmpty || !pluginHits.isEmpty {
                    Hairline().padding(.leading, 42)
                }
            }
            ForEach(Array(historyHits.enumerated()), id: \.element) { index, word in
                Button { query = word; submit() } label: {
                    suggestionRow(icon: "clock.arrow.circlepath", title: word, trailing: nil)
                }
                .buttonStyle(DSRowPress())
                if index < historyHits.count - 1 || !pluginHits.isEmpty {
                    Hairline().padding(.leading, 42)
                }
            }
            ForEach(Array(pluginHits.enumerated()), id: \.element.id) { index, item in
                NavigationLink(value: Route.series(item)) {
                    suggestionRow(icon: "magnifyingglass", title: item.title, trailing: nil)
                }
                .buttonStyle(DSRowPress())
                if index < pluginHits.count - 1 { Hairline().padding(.leading, 42) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .dsCard(DS.Radius.lg)
        .padding(.vertical, 8)
    }

    private func suggestionRow(icon: String, title: String, trailing: String?) -> some View {
        HStack(spacing: DS.Space.s10) {
            Image(systemName: icon).font(.stv(12)).foregroundStyle(STVTheme.tertiary)
            Text(title).dsFont(15, relativeTo: .subheadline)
                .foregroundStyle(STVTheme.text).lineLimit(1)
            Spacer(minLength: 0)
            if let trailing {
                Text(trailing).font(.stv(13, weight: .semibold))
                    .foregroundStyle(STVTheme.accent)
            } else {
                Image(systemName: "arrow.up.left").font(.stv(11))
                    .foregroundStyle(STVTheme.tertiary)
            }
        }
        .padding(.horizontal, DS.Space.page).frame(minHeight: 48)
        .contentShape(Rectangle())
    }

    private func updateSuggestions(_ value: String) {
        suggestionTask?.cancel()
        suggestions = []
        let keyword = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard case .single(let source) = scopeMode,
              keyword != model.term, !keyword.isEmpty, !keyword.hasPrefix("@"),
              let pid = source.pluginID,
              PluginRuntime.supportsCapability(pid, "suggestions") else { return }
        suggestionTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            let result = try? await JSVideoProvider(source: source).suggestions(keyword)
            guard !Task.isCancelled,
                  query.trimmingCharacters(in: .whitespacesAndNewlines) == keyword,
                  scopeMode == .single(source) else { return }
            suggestions = result ?? []
        }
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
            Button {
                DS.tick()
                withAnimation(DS.select) { groupSameTitle.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: groupSameTitle ? "square.stack.3d.up.fill" : "square.grid.2x2")
                        .font(.stv(11, weight: .semibold))
                    Text(groupSameTitle ? "同名聚合" : "平铺显示")
                        .font(.stv(12, weight: .semibold))
                }
                .foregroundStyle(groupSameTitle ? STVTheme.accent : STVTheme.secondary)
                .padding(.horizontal, 10).frame(height: 28)
                .background(groupSameTitle ? STVTheme.accentSoft : STVTheme.glass, in: Capsule())
            }
            .buttonStyle(PressScale())
            .accessibilityIdentifier("globalSearch.groupToggle")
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
            Text("一次输入，同时搜短剧插件、抖音、红果、人人/TVBox/B站、小说与书源、漫画、音乐、抖音用户、聚合直播和本地收藏/历史/书架，结果按组呈现、标明出处。左上角可限定片源范围。")
                .dsFont(13, relativeTo: .footnote)
                .foregroundStyle(STVTheme.secondary)
                .lineSpacing(3)
            if !library.searchHistory.isEmpty {
                VStack(alignment: .leading, spacing: DS.Space.s10) {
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
                                            .font(.stv(13, weight: .medium))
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
            if !discover.isEmpty {
                VStack(alignment: .leading, spacing: DS.Space.s10) {
                    DSSectionHeader(title: "搜索发现", inset: 0) {
                        Button { discoverSeed += 1 } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.stv(15, weight: .medium))
                                .foregroundStyle(STVTheme.secondary)
                                .contentShape(Rectangle().inset(by: -12))
                        }
                        .buttonStyle(PressScale()).accessibilityLabel("换一批")
                    }
                    ChipFlow(items: discover, accent: { t in
                        t == discover.first ? "热" : (discover.count > 1 && t == discover[1] ? "荐" : nil)
                    }) { word in
                        query = word
                        submit()
                    }
                }
            }
            hotSection
            VStack(alignment: .leading, spacing: DS.Space.s10) {
                DSSectionHeader(title: "会搜这些", inset: 0)
                ForEach(GlobalSearchGroup.allCases, id: \.self) { group in
                    HStack(spacing: DS.Space.s10) {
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

    // MARK: 热搜 / 搜索发现（原片源搜索落地页迁入）

    private func reshuffle() {
        guard hot.count > 3 else { discover = []; return }
        var rng = SeededRNG(seed: UInt64(discoverSeed + 1))
        withAnimation(DS.motion(DS.select, reduce: reduceMotion)) {
            discover = Array(hot.dropFirst(3).map(\.title).shuffled(using: &rng).prefix(8))
        }
    }

    @ViewBuilder private var hotSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            DSSectionHeader(title: "热搜榜", inset: 0) {
                if hot.count > 10 {
                    Button(hotExpanded ? "收起" : "展开全部") {
                        DS.tick()
                        withAnimation(DS.motion(DS.select, reduce: reduceMotion)) {
                            hotExpanded.toggle()
                        }
                    }
                    .font(.stv(13, weight: .semibold))
                    .foregroundStyle(STVTheme.accent)
                    .buttonStyle(.plain)
                }
            }
            if let hotError, hot.isEmpty {
                ErrorStateView(error: hotError) { Task { await loadHot() } }
            } else if hot.isEmpty && hotLoaded {
                HStack(spacing: 10) {
                    Text("还没有热搜（装一个短剧/影视插件后这里会显示）")
                        .dsFont(12, relativeTo: .caption)
                        .foregroundStyle(STVTheme.tertiary)
                    Button("重试") {
                        hotLoaded = false
                        Task { await loadHot() }
                    }
                    .font(.stv(12, weight: .semibold))
                    .foregroundStyle(STVTheme.accent)
                    .buttonStyle(.plain)
                }
            } else if hot.isEmpty {
                VStack(spacing: 0) {
                    ForEach(0..<5, id: \.self) { _ in
                        HStack(spacing: 12) {
                            ShimmerBlock(corner: DS.Radius.xs).frame(width: 18, height: 15)
                            ShimmerBlock(corner: DS.Radius.xs).frame(height: 15).frame(maxWidth: 200)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, DS.Space.page).padding(.vertical, 17)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                .dsCard(DS.Radius.lg)
            } else {
                let shown = hotExpanded ? hot : Array(hot.prefix(10))
                VStack(spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                        hotRow(item, rank: index + 1)
                        if index < shown.count - 1 { Hairline().padding(.leading, 48) }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                .dsCard(DS.Radius.lg)
            }
        }
    }

    private func hotRow(_ item: HGSeries, rank: Int) -> some View {
        let meta = Fmt.meta(item)
        return NavigationLink(value: Route.series(item)) {
            HStack(spacing: DS.Space.s10) {
                Text("\(rank)")
                    .font(.stv(rank <= 3 ? 16 : 14,
                               weight: rank <= 3 ? .bold : .semibold, design: .rounded))
                    .foregroundStyle(rank <= 3 ? STVTheme.accentWarm : STVTheme.tertiary)
                    .frame(width: 24)
                Text(item.title)
                    .dsFont(15, .medium, relativeTo: .subheadline)
                    .foregroundStyle(STVTheme.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if !meta.isEmpty {
                    Text(meta)
                        .font(.stv(11, weight: .medium))
                        .foregroundStyle(STVTheme.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(STVTheme.glass, in: Capsule())
                }
                Image(systemName: "arrow.up.right")
                    .font(.stv(11, weight: .semibold))
                    .foregroundStyle(STVTheme.tertiary)
            }
            .padding(.horizontal, DS.Space.page)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(DSRowPress())
        .accessibilityIdentifier("globalSearch.hot.\(rank)")
    }

    private func loadHot() async {
        hotGeneration += 1
        let generation = hotGeneration
        let work = Task { await loadHotWork(generation: generation) }
        for _ in 0..<100 {
            if hotLoaded && generation == hotGeneration { return }
            if work.isCancelled { return }
            try? await Task.sleep(nanoseconds: 200_000_000)
            if generation != hotGeneration { return }
        }
        // 插件请求挂死：转超时错误给重试，不永久骨架；迟到结果被 generation 丢弃。
        if generation == hotGeneration, !hotLoaded {
            hotError = URLError(.timedOut)
            hotLoaded = true
        }
        work.cancel()
    }

    private func loadHotWork(generation: Int) async {
        defer { if generation == hotGeneration { hotLoaded = true } }
        let vodCandidates = PluginStore.shared.visiblePlugins.filter {
            $0.enabled && [.video, .shortdrama].contains($0.manifest.type)
        }
        let candidates = !vodCandidates.isEmpty ? vodCandidates
            : PluginStore.shared.visiblePlugins.filter {
                $0.enabled && $0.manifest.type == .live
                    && (PluginRuntime.supportsCapability($0.id, "home")
                        || PluginRuntime.supportsCapability($0.id, "category"))
            }
        let chosen = candidates.first(where: {
            !$0.manifest.adult
                && ($0.cachedCategories.contains(where: { $0.id.contains("hot_search") || $0.isRank })
                    || PluginRuntime.supportsCapability($0.id, "peopleRank"))
        }) ?? candidates.first(where: { !$0.manifest.adult }) ?? candidates.first
        guard let firstPlugin = chosen else {
            if generation == hotGeneration { hot = []; hotError = nil }; return
        }
        let provider = JSVideoProvider(source: .plugin(firstPlugin.id))
        do {
            var cats = PluginStore.shared.plugin(firstPlugin.id)?.cachedCategories ?? []
            var homePage: HGPage?
            if cats.isEmpty {
                homePage = try? await provider.list(
                    SiteCategory(id: JSVideoProvider.homeID, title: "推荐",
                                 path: JSVideoProvider.homeID), page: 1)
                cats = PluginStore.shared.plugin(firstPlugin.id)?.cachedCategories ?? []
            }
            let hotCat = cats.first(where: { $0.id.contains("hot_search") })
                ?? cats.first(where: \.isRank)
            if let hotCat {
                let category = SiteCategory(id: hotCat.id, title: hotCat.name,
                                            path: hotCat.id, isRank: hotCat.isRank,
                                            group: hotCat.group)
                let first = try await provider.listBoard(
                    category, prev: HGPage(items: [], hasMore: true, nextOffset: 0), seenIds: [])
                var all = first.items
                if all.count < 23 && first.hasMore {
                    if let second = try? await provider.listBoard(
                        category, prev: first, seenIds: all.map(\.seriesId)) {
                        var seen = Set(all.map(\.id))
                        all += second.items.filter { seen.insert($0.id).inserted }
                    }
                }
                if generation == hotGeneration { hot = Array(all.prefix(23)); hotError = nil }
            } else {
                let page = if let homePage, !homePage.items.isEmpty { homePage }
                    else {
                        try await provider.list(
                            SiteCategory(id: JSVideoProvider.homeID, title: "推荐",
                                         path: JSVideoProvider.homeID), page: 1)
                    }
                if generation == hotGeneration { hot = Array(page.items.prefix(23)); hotError = nil }
            }
        } catch { if generation == hotGeneration { hotError = error } }
    }

    private func groupSourceNote(_ group: GlobalSearchGroup) -> String {
        switch group {
        case .shortDrama: return "短剧插件 · 红果"
        case .douyin: return "抖音视频与图文"
        case .filmTV: return "影视插件 · 人人 · TVBox · B站"
        case .novel: return "小说插件 · 书源 · 番茄 · 微信读书"
        case .manga: return "漫画插件"
        case .music: return "音乐插件 · NAS"
        case .user: return "抖音创作者等"
        case .live: return "聚合直播 · 抖音直播 · 直播插件"
        case .local: return "收藏 · 观看历史 · 书架"
        }
    }

    // MARK: 分组结果

    @ViewBuilder
    private func groupSection(_ group: GlobalSearchGroup) -> some View {
        let all = model.items[group] ?? []
        let failures = model.failures[group] ?? []
        let expanded = expandedGroups.contains(group)
        let previewCount = group.usesPosterGrid ? max(9, layout.posterCols * 2) : 6
        // 同名聚合（原片源搜索）：短剧/影视组内同名多源合成一张卡，点开选源。
        let entries = displayEntries(group: group, all: all)
        let shownEntries = expanded ? entries : Array(entries.prefix(previewCount))
        let shown = expanded ? all : Array(all.prefix(previewCount))
        VStack(alignment: .leading, spacing: 12) {
            DSSectionHeader(title: group.title, note: all.isEmpty ? nil : "\(all.count)", inset: 0) {
                if entries.count > previewCount {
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
                Text("这一组暂时没有找到，下面是原因。")
                    .dsFont(12, relativeTo: .caption)
                    .foregroundStyle(STVTheme.tertiary)
            }
            if group.usesPosterGrid {
                LazyVGrid(columns: layout.posterGridItems(spacing: DS.Space.s10), spacing: 16) {
                    ForEach(shownEntries, id: \.item.id) { entry in
                        posterCell(entry.item, sameTitleGroup: entry.group)
                    }
                }
            } else if group == .live {
                LazyVGrid(columns: layout.wideGridItems(spacing: DS.Space.s10), spacing: 16) {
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
                    onRetry: { model.search(model.term, scope: scopeMode) },
                    onLogin: { openLogin(for: failure) }
                )
            }
        }
        .accessibilityIdentifier("globalSearch.group.\(group.rawValue)")
    }

    private struct DisplayEntry {
        var item: GlobalSearchItem
        var group: SearchResultGroup?
    }

    private func displayEntries(group: GlobalSearchGroup,
                                all: [GlobalSearchItem]) -> [DisplayEntry] {
        guard groupSameTitle, group == .shortDrama || group == .filmTV else {
            return all.map { DisplayEntry(item: $0, group: nil) }
        }
        var seriesByID: [String: GlobalSearchItem] = [:]
        var seriesList: [HGSeries] = []
        var others: [DisplayEntry] = []
        for item in all {
            if case .series(let series) = item.payload {
                seriesByID[series.id] = item
                seriesList.append(series)
            } else {
                others.append(DisplayEntry(item: item, group: nil))
            }
        }
        let grouped = SearchResultGrouper.group(
            seriesList, pinnedSourceRawValues: Set(gate.pinnedSearchSources))
        var entries = grouped.compactMap { sameTitle -> DisplayEntry? in
            guard let item = seriesByID[sameTitle.primary.id] else { return nil }
            return DisplayEntry(item: item,
                                group: sameTitle.sourceCount > 1 ? sameTitle : nil)
        }
        entries.append(contentsOf: others)
        return entries
    }

    @ViewBuilder
    private func posterCell(_ item: GlobalSearchItem,
                            sameTitleGroup: SearchResultGroup? = nil) -> some View {
        let card = StageDPosterCard(
            title: item.title, cover: item.cover, platform: item.platform,
            detail: sameTitleGroup.map { "\($0.sourceCount) 源" } ?? item.detail,
            meta: item.meta, subtitle: item.subtitle)
        switch item.payload {
        case .series(let series):
            if let sameTitleGroup {
                Button {
                    DS.tick()
                    pickedGroup = sameTitleGroup
                } label: { card }
                .buttonStyle(PressScale(scale: 0.97))
            } else {
                NavigationLink(value: Route.series(series)) { card }
                    .buttonStyle(PressScale(scale: 0.97))
            }
        case .manga(let manga):
            NavigationLink(value: Route.manga(manga)) { card }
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
                    .dsPosterFrame(item.group == .music ? DS.Poster.Square.thumb : DS.Poster.thumb)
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
        .padding(.horizontal, DS.Space.page)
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
        case .localBook(let book):
            Button {
                DS.tick()
                readingBook = book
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

}
