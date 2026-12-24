import SwiftUI

/// 喜马拉雅首页：发现页「听」组与音乐页「听书」频道共用同一页面（双入口，
/// 布局设计 2.4/3.4）。`embeddedInMusic` 只影响底部留白（音乐页已有迷你条
/// 占位逻辑），内容与状态完全一致，不复制实现。
///
/// 频道来自内核 ximalaya mode：推荐/各首页频道（shelves 货架）、分类库
/// （grid + category/sort 筛选）、榜单（grid + board 筛选）、订阅（mine，
/// 我的订阅 + 收听历史货架）。筛选组由内核 feed.filters 下发，这里只渲染。
struct XimalayaHomeView: View {
    var embeddedInMusic: Bool = false
    /// 发现页顶栏对喜马拉雅不画搜索时为 true（页面自带搜索框）；
    /// 音乐页顶栏是歌曲搜索，听书频道也必须自带。恒为 true，保留参数备查。
    var showsOwnSearch: Bool = true

    @State private var kernelState: LiveAudioKernelState = .checking
    @State private var channels: [CoreChannelTab] = []
    @State private var selectedChannelId: String?
    @State private var shelves: [CoreShelf] = []
    @State private var hero: CoreMediaCard?
    @State private var heroPage = 0
    @State private var playBusyId: String?
    @State private var items: [CoreMediaCard] = []
    @State private var filters: [CoreFilterGroup] = []
    @State private var filterSelection: [String: String] = [:]
    @State private var nextCursor = ""
    @State private var hasMore = false
    @State private var loading = false
    @State private var loadError: String?
    @State private var didBootstrap = false
    /// Bumped on every reload; stale responses never overwrite a newer channel/search.
    @State private var generation = 0

    @State private var keyword = ""
    @State private var searchTerm: String?
    @State private var openedAlbum: CoreMediaCard?
    @Environment(\.layoutMetrics) private var layout
    @ObservedObject private var player = XimalayaPlayerEngine.shared
    @ObservedObject private var musicPlayer = MusicPlayerEngine.shared

    private let mode = "ximalaya"

    private var accent: Color {
        ModeBrowseKit.accent(mode: mode, fallback: STVTheme.accent)
    }

    /// 上游 audio 编排同其他模式：首频道 hero 轮播（≤4）→ 筛选 → 货架 → 音频行。
    private var heroItems: [CoreMediaCard] {
        guard searchTerm == nil, selectedChannelId == channels.first?.id else { return [] }
        var result: [CoreMediaCard] = []
        var seen = Set<String>()
        if let hero {
            seen.insert(hero.id)
            result.append(hero)
        }
        for card in items {
            if seen.insert(card.id).inserted { result.append(card) }
            if result.count >= 4 { break }
        }
        return result
    }

    private var rowItems: [CoreMediaCard] {
        let shown = Set(heroItems.map(\.id))
        return items.filter { !shown.contains($0.id) }
    }

    var body: some View {
        Group {
            switch kernelState {
            case .checking:
                DSSpinner(tint: STVTheme.accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .unavailable(let message):
                LiveAudioKernelGate(modeName: "喜马拉雅", message: message) {
                    Task { await bootstrap(force: true) }
                }
            case .ready:
                content
            }
        }
        .background {
            if !embeddedInMusic {
                STVTheme.bg.ignoresSafeArea()
            }
        }
        .overlay(alignment: .bottom) {
            if kernelState == .ready {
                // 避开 Tab 栏与音乐全局迷你条（暂停的歌曲队列还在时它会显示）。
                XimalayaMiniBar()
                    .padding(.bottom, musicPlayer.shouldShowGlobalMiniBar ? 140 : 76)
            }
        }
        .task {
            guard !didBootstrap else { return }
            didBootstrap = true
            await bootstrap(force: false)
        }
        .sheet(item: $openedAlbum) { card in
            XimalayaAlbumView(card: card)
        }
        .accessibilityIdentifier("screen.ximalaya")
    }

    // MARK: 内容

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                feedContent
            }
            .padding(.bottom, player.hasSession ? 170 : 110)
        }
        .scrollIndicators(.hidden)
        // 悬浮顶栏：搜索胶囊 + 频道 tab 浮在内容之上，内容从渐变遮罩下穿过
        // （嵌入音乐页时叠在音乐顶栏之下）。
        .floatingTopBar(estimatedHeight: showsOwnSearch ? 96 : 52) {
            VStack(alignment: .leading, spacing: 0) {
                if showsOwnSearch {
                    LiveAudioSearchField(
                        placeholder: "搜专辑 / 有声书 / 播客",
                        keyword: $keyword,
                        onSubmit: submitSearch,
                        onClear: { searchTerm = nil; Task { await reload() } }
                    )
                    .padding(.horizontal, DS.Space.page)
                    .padding(.top, 4)
                }

                if searchTerm == nil {
                    ModeChannelTabs(channels: channels,
                                    selectedId: selectedChannelId ?? "",
                                    accent: accent) { channel in
                        guard channel.id != selectedChannelId else { return }
                        selectedChannelId = channel.id
                        filterSelection = [:]
                        heroPage = 0
                        Task { await reload() }
                    }
                } else {
                    HStack(spacing: 6) {
                        Text("搜索「\(searchTerm ?? "")」")
                            .font(.stv(14, weight: .semibold))
                            .foregroundStyle(STVTheme.text)
                        Button("清除") {
                            keyword = ""
                            searchTerm = nil
                            Task { await reload() }
                        }
                        .font(.stv(13, weight: .semibold))
                        .foregroundStyle(STVTheme.accent)
                    }
                    .padding(.horizontal, DS.Space.page)
                }
            }
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .refreshable { await reload() }
    }

    @ViewBuilder
    private var feedContent: some View {
        if let loadError, items.isEmpty, shelves.isEmpty {
            DSEmptyState("喜马拉雅加载失败", systemImage: "headphones",
                         message: loadError, actionTitle: "重试") {
                Task { await reload() }
            }
            .padding(.top, 40)
        } else if loading && items.isEmpty && shelves.isEmpty {
            DSSpinner(tint: STVTheme.accent)
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
        } else if items.isEmpty && shelves.allSatisfy({ ($0.items ?? []).isEmpty }) {
            emptyState
        } else {
            if !heroItems.isEmpty { heroCarousel }
            if searchTerm == nil, !filters.isEmpty {
                ModeFilterBar(groups: filters, selection: filterSelection,
                              accent: accent) { group, value in
                    filterSelection[group.key] = value
                    Task { await reload() }
                }
                .padding(.bottom, 12)
            }
            ForEach(shelves, id: \.shelfKey) { shelf in
                // 顶部重复卡片去掉：货架扣掉 hero 已展示的。
                let shelfItems = (shelf.items ?? []).filter { !Set(heroItems.map(\.id)).contains($0.id) }
                if !shelfItems.isEmpty {
                    shelfSection(shelf, items: shelfItems)
                }
            }
            if !rowItems.isEmpty {
                // 上游 audioRows：分区标题 = 频道名，行卡列表（宽屏两列）。
                if searchTerm == nil,
                   let title = channels.first(where: { $0.id == selectedChannelId })?.title {
                    ModeSectionHeader(title: title)
                }
                LazyVGrid(columns: rowColumns, spacing: 10) {
                    ForEach(rowItems) { card in
                        Button {
                            DS.tick()
                            openedAlbum = card
                        } label: {
                            ModeAudioRow(
                                card: card, accent: accent,
                                isPlaying: player.album?.id == card.id && player.isPlaying,
                                onPlayTap: { playFromRow(card) })
                        }
                        .buttonStyle(PressScale(scale: 0.985))
                        .onAppear {
                            if card.id == rowItems.last?.id { loadMore() }
                        }
                    }
                }
                .padding(.horizontal, DS.Space.page)
                .padding(.top, 8)
            }
            if loading {
                DSSpinner(tint: accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            }
        }
    }

    private var rowColumns: [GridItem] {
        let width = layout.width - (layout.useRail ? layout.railWidth : 0)
        return Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top),
                     count: width >= 760 ? 2 : 1)
    }

    /// 货架照上游 shelf layout：方封面卡宽 138/156、间距 12、左右 16。
    private func shelfSection(_ shelf: CoreShelf, items: [CoreMediaCard]) -> some View {
        let width = layout.width - (layout.useRail ? layout.railWidth : 0)
        return VStack(alignment: .leading, spacing: 0) {
            ModeSectionHeader(title: shelf.title ?? "")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(items) { card in
                        Button {
                            DS.tick()
                            openedAlbum = card
                        } label: {
                            ModePosterCard(card: card, aspect: 1, accent: accent)
                        }
                        .buttonStyle(PressScale(scale: 0.975))
                        .frame(width: width >= 600 ? 156 : 138)
                    }
                }
                .padding(.horizontal, DS.Space.page)
                .padding(.top, 8)
                .padding(.bottom, 20)
            }
            .scrollIndicators(.hidden)
        }
    }

    /// Hero 轮播同 ModeBrowserView（CinematicHeroCell 规格），点按开专辑页。
    private var heroCarousel: some View {
        let width = layout.width - (layout.useRail ? layout.railWidth : 0)
        let height: CGFloat = width >= 700 ? 420 : min(360, max(300, width * 0.84))
        return TabView(selection: $heroPage) {
            ForEach(Array(heroItems.enumerated()), id: \.element.id) { index, card in
                Button {
                    DS.tick()
                    openedAlbum = card
                } label: {
                    ZStack(alignment: .bottomLeading) {
                        CoverView(url: CoreModeProvider.coverURL(card.cover) ?? "",
                                  corner: 0, maxPixelSize: CoverPixels.hero)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                        LinearGradient(colors: [.clear, .black.opacity(0.55)],
                                       startPoint: .center, endPoint: .bottom)
                        HStack(alignment: .bottom, spacing: 16) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(heroEyebrow(card))
                                    .font(.stv(11.5, weight: .medium).monospacedDigit())
                                    .foregroundStyle(Color.white.opacity(0.84))
                                    .lineLimit(1)
                                    .shadow(color: .black.opacity(0.36), radius: 3, y: 1)
                                Text(card.title ?? "")
                                    .font(.stv(22, weight: .bold))
                                    .foregroundStyle(.white)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                    .shadow(color: .black.opacity(0.42), radius: 3, y: 1)
                                if heroItems.count > 1 {
                                    HStack(spacing: 4) {
                                        ForEach(heroItems.indices, id: \.self) { dot in
                                            Capsule()
                                                .fill(Color.white.opacity(dot == heroPage ? 0.92 : 0.36))
                                                .frame(width: dot == heroPage ? 14 : 3.5, height: 3.5)
                                        }
                                    }
                                    .padding(.top, 4)
                                }
                            }
                            .frame(maxWidth: 480, alignment: .leading)
                            Spacer(minLength: 0)
                            Image(systemName: "headphones")
                                .font(.stv(16, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .background(Color.white.opacity(0.12), in: Circle())
                                .overlay(Circle().stroke(Color.white.opacity(0.28), lineWidth: 0.5))
                                .accessibilityLabel("立即收听")
                        }
                        .padding(.horizontal, DS.Space.page)
                        .padding(.bottom, 22)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .tag(index)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .frame(height: height)
        .padding(.bottom, 12)
    }

    private func heroEyebrow(_ card: CoreMediaCard) -> String {
        var parts: [String] = []
        if !card.modeCategoryTag.isEmpty {
            parts.append(card.modeCategoryTag)
        } else if let badge = card.badge, !badge.isEmpty {
            parts.append(badge)
        } else {
            parts.append("喜马拉雅")
        }
        if let score = card.score, !score.isEmpty {
            parts.append("★ \(score)")
        }
        return parts.joined(separator: " · ")
    }

    /// 行内播放钮（上游 AudioRowCell.onPlayTap）：当前专辑切换暂停/继续，
    /// 其他专辑先拉 detail 选集再从续听位播，不进专辑页。
    private func playFromRow(_ card: CoreMediaCard) {
        if player.album?.id == card.id {
            player.togglePlayPause()
            return
        }
        guard playBusyId == nil else { return }
        playBusyId = card.id
        Task {
            defer { playBusyId = nil }
            do {
                let detail = try await CoreModeClient.shared.liveAudioDetail(mode, id: card.id)
                let episodes = detail.allEpisodes
                guard !episodes.isEmpty else { openedAlbum = card; return }
                let start = detail.resumeEpisodeIndex
                    ?? card.episode.map { max(0, $0 - 1) } ?? 0
                player.play(album: detail.card, episodes: episodes, startIndex: start)
            } catch {
                if !error.isStaleAccount { openedAlbum = card }
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if searchTerm != nil {
            DSEmptyState("没搜到专辑", systemImage: "magnifyingglass",
                         message: "换个书名或主播名试试。")
                .padding(.top, 40)
        } else if selectedChannelId == "mine" {
            DSEmptyState("还没有订阅和收听记录", systemImage: "person.crop.circle",
                         message: "登录喜马拉雅后，订阅的专辑和收听历史会出现在这里；不登录也能在推荐里直接听免费内容。")
                .padding(.top, 40)
        } else {
            DSEmptyState("这个频道还没有内容", systemImage: "headphones",
                         message: "下拉刷新，或换一个频道。")
                .padding(.top, 40)
        }
    }

    // MARK: 取数

    private func bootstrap(force: Bool) async {
        if force { kernelState = .checking }
        kernelState = await liveAudioCheckKernel(mode: mode, modeName: "喜马拉雅")
        guard kernelState == .ready else { return }
        if channels.isEmpty {
            channels = (try? await CoreModeClient.shared.channels(mode)) ?? Self.fallbackChannels
            if channels.isEmpty { channels = Self.fallbackChannels }
            selectedChannelId = channels.first?.id
        }
        await reload()
    }

    private static let fallbackChannels: [CoreChannelTab] = [
        CoreChannelTab(id: "home", title: "推荐", kind: "shelves"),
        CoreChannelTab(id: "filter", title: "分类库", kind: "grid"),
        CoreChannelTab(id: "rank", title: "榜单", kind: "grid"),
        CoreChannelTab(id: "mine", title: "订阅", kind: "mine")
    ]

    private func submitSearch() {
        let term = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        searchTerm = term.isEmpty ? nil : term
        Task { await reload() }
    }

    private func reload() async {
        // Never swallowed by an in-flight load: a fast channel switch bumps
        // the generation and the older response is discarded on arrival.
        generation += 1
        let gen = generation
        nextCursor = ""
        hasMore = false
        await fetch(cursor: "", replacing: true, generation: gen)
    }

    private func loadMore() {
        guard hasMore, !loading, !nextCursor.isEmpty else { return }
        let cursor = nextCursor
        let gen = generation
        Task { await fetch(cursor: cursor, replacing: false, generation: gen) }
    }

    private var filterQuery: String {
        // 与 ModeBrowserModel 同：值按 url.Values 百分号编码，内核 ParseQuery 还原。
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+")
        return filterSelection
            .filter { !$0.value.isEmpty }
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.value)" }
            .joined(separator: "&")
    }

    private func fetch(cursor: String, replacing: Bool, generation gen: Int) async {
        if !replacing, loading { return }
        loading = true
        if replacing { loadError = nil }
        // Snapshot the request identity so a mid-flight switch can't mix pages.
        let term = searchTerm
        let channel = selectedChannelId ?? "home"
        let filter = filterQuery
        do {
            if let term {
                let sections = try await CoreModeClient.shared.searchSections(
                    mode, keyword: term, cursor: cursor)
                if let sectionError = sections.first(where: { !($0.error ?? "").isEmpty })?.error,
                   sections.allSatisfy({ ($0.items ?? []).isEmpty }) {
                    throw ProviderError.upstream(sectionError)
                }
                guard gen == generation else { return }
                let pageItems = sections.flatMap { $0.items ?? [] }
                let pageCursor = sections.compactMap { $0.nextCursor }.first { !$0.isEmpty } ?? ""
                if replacing {
                    shelves = []
                    hero = nil
                    items = pageItems
                } else {
                    let known = Set(items.map(\.id))
                    items += pageItems.filter { !known.contains($0.id) }
                }
                nextCursor = pageCursor
                hasMore = !pageCursor.isEmpty && !pageItems.isEmpty
            } else {
                let page = try await CoreModeClient.shared.feed(
                    mode, channel: channel,
                    cursor: cursor, filter: filter)
                guard gen == generation else { return }
                if replacing {
                    shelves = page.shelves ?? []
                    hero = page.hero
                    items = page.items ?? []
                    if let pageFilters = page.filters, !pageFilters.isEmpty {
                        filters = pageFilters
                    } else if cursor.isEmpty {
                        filters = []
                    }
                } else {
                    let known = Set(items.map(\.id))
                    items += (page.items ?? []).filter { !known.contains($0.id) }
                }
                nextCursor = page.nextCursor ?? ""
                hasMore = (page.hasMore ?? false) && !nextCursor.isEmpty
                    && !(page.items ?? []).isEmpty
            }
            loadError = nil
        } catch {
            // stale-account 失败不写错误态，但本地 loading 必须清，否则永久转圈堵分页。
            if gen == generation, error.isStaleAccount { loading = false; return }
            guard gen == generation else { return }
            if replacing {
                shelves = []
                hero = nil
                items = []
                loadError = liveAudioErrorText(error)
            }
            hasMore = false
        }
        if gen == generation { loading = false }
    }
}

private extension CoreShelf {
    var shelfKey: String { (id ?? "") + "|" + (title ?? "") }
}
