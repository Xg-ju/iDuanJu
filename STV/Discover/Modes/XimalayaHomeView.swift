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
    /// 发现页下传的平台胶囊（双层顶栏合并）。
    var discoverSwitcher: AnyView? = nil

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
    @State private var pager = CursorPager()
    private var hasMore: Bool { pager.hasMore }
    private var loading: Bool { pager.isLoadingFirst || pager.isLoadingMore }
    @State private var loadError: String?
    @State private var didBootstrap = false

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

    /// 单榜/单货架内按 id 去重（跨榜不管），保留首个。
    private func deduped(_ cards: [CoreMediaCard]) -> [CoreMediaCard] {
        var seen = Set<String>()
        return cards.filter { seen.insert($0.id).inserted }
    }

    /// 货架实际展示的卡（扣 hero、货架内去重），音频行与货架共用这一口径。
    private func shelfCards(_ shelf: CoreShelf) -> [CoreMediaCard] {
        let shown = Set(heroItems.map(\.id))
        return deduped((shelf.items ?? []).filter { !shown.contains($0.id) })
    }

    /// 音频行：items 扣掉 hero 与全部货架已展示的，自身按 id 去重。
    private var rowItems: [CoreMediaCard] {
        var shown = Set(heroItems.map(\.id))
        for shelf in shelves {
            for card in shelfCards(shelf) { shown.insert(card.id) }
        }
        return deduped(items.filter { !shown.contains($0.id) })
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
        .floatingTopBar(estimatedHeight: showsOwnSearch ? 96 : 52) { topBar }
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
        .refreshable { await reload() }
    }

    /// 顶栏单层（收敛批4）：平台胶囊+搜索一行、频道行第二行。
    /// checking/unavailable 态也挂同一栏，平台切换不消失。
    private var topBar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DS.Space.sm) {
                if let discoverSwitcher { discoverSwitcher }
                if showsOwnSearch {
                    LiveAudioSearchField(
                        placeholder: "搜专辑 / 有声书 / 播客",
                        keyword: $keyword,
                        onSubmit: submitSearch,
                        onClear: { searchTerm = nil; Task { await reload() } }
                    )
                }
            }
            .padding(.horizontal, DS.Space.page)
            .padding(.top, 4)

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
                .frame(height: 44)
            }
        }
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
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
            // 骨架镜像音频行：64 方封面 + 三行文字 + 播放圆，按行画满一屏。
            VStack(spacing: DS.Space.s10) {
                ForEach(0..<6, id: \.self) { _ in
                    HStack(spacing: 12) {
                        ShimmerBlock(corner: 12).frame(width: 64, height: 64)
                        VStack(alignment: .leading, spacing: 6) {
                            ShimmerBlock(corner: DS.Radius.xs).frame(height: 14).frame(maxWidth: 180)
                            ShimmerBlock(corner: DS.Radius.xs).frame(width: 120, height: 11)
                            ShimmerBlock(corner: DS.Radius.xs).frame(width: 88, height: 11)
                        }
                        Spacer(minLength: 0)
                        ShimmerBlock(corner: 18).frame(width: 36, height: 36)
                    }
                    .padding(12)
                    .dsCard(14)
                }
            }
            .padding(.horizontal, DS.Space.page)
            .padding(.top, 8)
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
                // 顶部重复卡片去掉：货架扣掉 hero 已展示的（见 shelfCards）。
                let shelfItems = shelfCards(shelf)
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
                LazyVGrid(columns: rowColumns, spacing: DS.Space.s10) {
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
            if let failure = pager.loadMoreFailure {
                VStack(spacing: 8) {
                    Text("加载更多失败：\(failure)")
                        .font(.stv(12)).foregroundStyle(STVTheme.secondary)
                    Button { retryLoadMore() } label: { MiniButtonLabel(title: "重试") }
                        .buttonStyle(PressScale())
                }
                .frame(maxWidth: .infinity).padding(.vertical, 16)
            } else if loading {
                DSSpinner(tint: accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else if hasMore && rowItems.isEmpty && !items.isEmpty {
                // 去重后音频行为空时没有触发行，给手动加载更多，别把分页堵死。
                Button { loadMore() } label: { MiniButtonLabel(title: "加载更多") }
                    .buttonStyle(PressScale())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            }
        }
    }

    private var rowColumns: [GridItem] {
        let width = layout.width - (layout.useRail ? layout.railWidth : 0) - DS.Space.page * 2
        return Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top),
                     count: LayoutMetrics.columns(containerWidth: width, target: 420,
                                                  spacing: 12, minCols: 1, maxCols: 3))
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

    /// Hero 轮播同 ModeBrowserView（inset 16/圆角 16/高上限 240·320），点按开专辑页。
    private var heroCarousel: some View {
        let width = layout.width - (layout.useRail ? layout.railWidth : 0)
        let height: CGFloat = width >= 700 ? 320 : 240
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
                                    .font(.stv(12, weight: .medium).monospacedDigit())
                                    .foregroundStyle(Color.white.opacity(0.84))
                                    .lineLimit(1)
                                    .shadow(color: .black.opacity(0.36), radius: 3, y: 1)
                                Text(card.title ?? "")
                                    .font(.stv(20, weight: .bold))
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
                                .font(.stv(15, weight: .semibold))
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
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .padding(.horizontal, DS.Space.page)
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
            DSEmptyState("没有找到专辑", systemImage: "magnifyingglass",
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
        let gen = pager.reset()
        await fetch(cursor: "", replacing: true, generation: gen)
    }

    private func loadMore() {
        guard let start = pager.beginLoadMore() else { return }
        Task { await fetch(cursor: start.cursor, replacing: false, generation: start.generation) }
    }

    private func retryLoadMore() {
        guard let start = pager.beginRetryLoadMore() else { return }
        Task { await fetch(cursor: start.cursor, replacing: false, generation: start.generation) }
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

    private func fetch(cursor startCursor: String, replacing: Bool, generation gen: Int) async {
        if replacing { loadError = nil }
        let term = searchTerm
        let channel = selectedChannelId ?? "home"
        let filter = filterQuery
        var cursor = startCursor
        var replacing = replacing
        while true {
            do {
                let pageItems: [CoreMediaCard]
                let pageCursor: String?
                let pageHasMore: Bool
                if let term {
                    let sections = try await CoreModeClient.shared.searchSections(
                        mode, keyword: term, cursor: cursor)
                    if let sectionError = sections.first(where: { !($0.error ?? "").isEmpty })?.error,
                       sections.allSatisfy({ ($0.items ?? []).isEmpty }) {
                        throw ProviderError.upstream(sectionError)
                    }
                    pageItems = sections.flatMap { $0.items ?? [] }
                    pageCursor = sections.compactMap { $0.nextCursor }.first { !$0.isEmpty }
                    pageHasMore = pageCursor != nil
                } else {
                    let page = try await CoreModeClient.shared.feed(
                        mode, channel: channel, cursor: cursor, filter: filter)
                    guard gen == pager.generation else { return }
                    if replacing {
                        shelves = page.shelves ?? []
                        hero = page.hero
                        if let pageFilters = page.filters, !pageFilters.isEmpty {
                            filters = pageFilters
                        } else if cursor.isEmpty {
                            filters = []
                        }
                    }
                    pageItems = page.items ?? []
                    pageCursor = page.nextCursor
                    pageHasMore = page.hasMore ?? false
                }
                guard gen == pager.generation else { return }
                let outcome = pager.apply(ids: pageItems.map(\.id), nextCursor: pageCursor,
                                          pageHasMore: pageHasMore && !pageItems.isEmpty,
                                          generation: gen, replacing: replacing)
                switch outcome {
                case .stale: return
                case .continueLoading:
                    cursor = pager.cursor; replacing = false; continue
                case .duplicateLimit: return
                case .applied(let fresh):
                    let freshSet = Set(fresh)
                    let freshCards = pageItems.filter { freshSet.contains($0.id) }
                    if replacing {
                        if term != nil { shelves = []; hero = nil }
                        items = freshCards
                    } else {
                        items += freshCards
                    }
                    loadError = nil
                    return
                }
            } catch {
                guard gen == pager.generation else { return }
                _ = pager.fail(error, generation: gen, replacing: replacing)
                if error.isStaleAccount { return }
                if replacing {
                    shelves = []
                    hero = nil
                    items = []
                    loadError = liveAudioErrorText(error)
                }
                return
            }
        }
    }
}

private extension CoreShelf {
    var shelfKey: String { (id ?? "") + "|" + (title ?? "") }
}
