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
    @ObservedObject private var player = XimalayaPlayerEngine.shared
    @ObservedObject private var musicPlayer = MusicPlayerEngine.shared

    private let mode = "ximalaya"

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
            VStack(alignment: .leading, spacing: 12) {
                if showsOwnSearch {
                    LiveAudioSearchField(
                        placeholder: "搜专辑 / 有声书 / 播客",
                        keyword: $keyword,
                        onSubmit: submitSearch,
                        onClear: { searchTerm = nil; Task { await reload() } }
                    )
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                }

                if searchTerm == nil {
                    LiveAudioChannelBar(channels: channels, selectedId: selectedChannelId) { channel in
                        guard channel.id != selectedChannelId else { return }
                        selectedChannelId = channel.id
                        filterSelection = [:]
                        Task { await reload() }
                    }
                    if !filters.isEmpty {
                        LiveAudioFilterBar(groups: filters, selection: filterSelection) { key, value in
                            filterSelection[key] = value
                            Task { await reload() }
                        }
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
                    .padding(.horizontal, 16)
                }

                feedContent
            }
            .padding(.bottom, player.hasSession ? 170 : 110)
        }
        .scrollIndicators(.hidden)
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
            ForEach(shelves, id: \.shelfKey) { shelf in
                if let shelfItems = shelf.items, !shelfItems.isEmpty {
                    shelfSection(shelf, items: shelfItems)
                }
            }
            if !items.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)],
                          spacing: 16) {
                    ForEach(items) { card in
                        Button {
                            DS.tick()
                            openedAlbum = card
                        } label: {
                            XimalayaAlbumCard(card: card)
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            if card.id == items.last?.id { loadMore() }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            if loading {
                DSSpinner(tint: STVTheme.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            }
        }
    }

    private func shelfSection(_ shelf: CoreShelf, items: [CoreMediaCard]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(shelf.title ?? "")
                .font(.stv(16, weight: .semibold))
                .foregroundStyle(STVTheme.text)
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(items) { card in
                        Button {
                            DS.tick()
                            openedAlbum = card
                        } label: {
                            XimalayaAlbumCard(card: card)
                                .frame(width: 104)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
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
        filterSelection
            .filter { !$0.value.isEmpty }
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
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
            guard gen == generation, !error.isStaleAccount else { return }
            if replacing {
                shelves = []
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

/// 专辑卡：3:4 封面 + 角标（VIP/付费/已完结/榜单名次）+ 标题/主播/副标题。
struct XimalayaAlbumCard: View {
    let card: CoreMediaCard

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                LiveAudioCover(url: card.cover, symbol: "headphones")
                    .aspectRatio(3 / 4, contentMode: .fit)
                if let badge = card.badge, !badge.isEmpty {
                    Text(badge)
                        .font(.stv(10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .frame(height: 18)
                        .background(badgeColor, in: Capsule())
                        .padding(6)
                }
            }
            Text(card.title ?? "专辑")
                .font(.stv(13, weight: .semibold))
                .foregroundStyle(STVTheme.text)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if let author = card.author, !author.isEmpty {
                Text(author)
                    .font(.stv(11))
                    .foregroundStyle(STVTheme.secondary)
                    .lineLimit(1)
            }
            if let subtitle = card.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.stv(11))
                    .foregroundStyle(STVTheme.tertiary)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }

    private var badgeColor: Color {
        switch card.badge {
        case "VIP", "付费": return STVTheme.accentWarm
        default: return Color.black.opacity(0.55)
        }
    }
}
