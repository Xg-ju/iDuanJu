import SwiftUI

/// 聚合直播首页（发现页「直播」组，阶段 C-2）。
///
/// 频道全部来自内核 live mode 的 channels（开播中 / 全部关注 / 虎牙 / 斗鱼 /
/// B站 / 抖音 / B站热门 / 抖音热门 + 用户分组），不写死：内核增删频道这里自动跟。
/// 虎牙/斗鱼/B站/抖音四平台频道是「我关注的该平台房间」，热门频道才是发现流——
/// 这是内核的既有语义（feedFollowed vs feedRec*），空态里把这件事说清楚，
/// 并给「去看热门 / 粘贴链接加关注」两个出口，不让人对着空网格猜。
struct LiveHubHomeView: View {
    /// 发现页下传的平台胶囊（双层顶栏合并）。
    var discoverSwitcher: AnyView? = nil
    @Environment(\.layoutMetrics) private var layout
    @State private var kernelState: LiveAudioKernelState = .checking
    @State private var channels: [CoreChannelTab] = []
    @State private var selectedChannelId: String?
    @State private var items: [CoreMediaCard] = []
    /// 内核货架（上游 live 编排：货架在前，网格标题「全部直播间」）。
    @State private var shelves: [CoreShelf] = []
    @State private var pager = CursorPager()
    private var loading: Bool { pager.isLoadingFirst || pager.isLoadingMore }
    @State private var loadError: String?
    @State private var didBootstrap = false

    @State private var keyword = ""
    @State private var searchTerm: String?

    @State private var openedRoom: CoreMediaCard?
    @State private var showFollowByLink = false
    @State private var followInput = ""
    @State private var followBusy = false
    @State private var followMessage: String?

    private let mode = "live"

    var body: some View {
        Group {
            switch kernelState {
            case .checking:
                DSSpinner(tint: STVTheme.accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .unavailable(let message):
                LiveAudioKernelGate(modeName: "聚合直播", message: message) {
                    Task { await bootstrap(force: true) }
                }
            case .ready:
                content
            }
        }
        .floatingTopBar(estimatedHeight: 96) { topBar }
        .background(STVTheme.bg.ignoresSafeArea())
        .task {
            guard !didBootstrap else { return }
            didBootstrap = true
            await bootstrap(force: false)
        }
        .fullScreenCover(item: $openedRoom) { card in
            LiveHubRoomView(card: card) {
                openedRoom = nil
                // 在房间里关注/取关后回列表刷新关注频道。
                Task { await reload() }
            }
        }
        .sheet(isPresented: $showFollowByLink) { followByLinkSheet }
        .accessibilityIdentifier("screen.liveHub")
    }

    // MARK: 内容

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                grid
            }
            .padding(.bottom, 120)
        }
        .scrollIndicators(.hidden)
        .refreshable { await reload() }
    }

    /// 顶栏单层（收敛批4）：平台胶囊+搜索+加关注一行、频道行第二行。
    private var topBar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if let discoverSwitcher { discoverSwitcher }
                LiveAudioSearchField(
                    placeholder: "搜直播间 / 主播（粘贴链接点右上角 +）",
                    keyword: $keyword,
                    onSubmit: submitSearch,
                    onClear: { searchTerm = nil; Task { await reload() } }
                )
                Button {
                    DS.tick()
                    followMessage = nil
                    showFollowByLink = true
                } label: {
                    Image(systemName: "plus")
                        .font(.stv(15, weight: .semibold))
                        .foregroundStyle(STVTheme.accent)
                        .frame(width: 40, height: 40)
                        .background(STVTheme.accentSoft, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("粘贴链接加关注")
            }
            .padding(.horizontal, DS.Space.page)
            .padding(.top, 4)

            if searchTerm == nil {
                ModeChannelTabs(channels: channels,
                                selectedId: selectedChannelId ?? "",
                                accent: ModeBrowseKit.accent(mode: mode, fallback: STVTheme.accent)) { channel in
                    guard channel.id != selectedChannelId else { return }
                    selectedChannelId = channel.id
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
    private var grid: some View {
        if let loadError, items.isEmpty {
            DSEmptyState("直播列表加载失败", systemImage: "antenna.radiowaves.left.and.right",
                         message: loadError, actionTitle: "重试") {
                Task { await reload() }
            }
            .padding(.top, 40)
        } else if items.isEmpty && loading {
            DSSpinner(tint: STVTheme.accent)
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
        } else if items.isEmpty {
            emptyState
        } else {
            // 上游 live 编排：货架在前，网格随后（有货架时标题「全部直播间」）；
            // 网格按 直播 > 轮播 > 未开播 稳定排序，2/3 列、间距 8、左右 10。
            ForEach(Array(shelves.enumerated()), id: \.offset) { _, shelf in
                shelfSection(shelf)
            }
            if !shelves.isEmpty {
                ModeSectionHeader(title: "全部直播间")
            }
            LazyVGrid(columns: liveColumns, spacing: 8) {
                ForEach(orderedItems) { card in
                    Button {
                        DS.tick()
                        openedRoom = card
                    } label: {
                        ModeLiveCard(card: card)
                    }
                    .buttonStyle(PressScale(scale: 0.975))
                    .onAppear {
                        if card.id == orderedItems.last?.id { loadMore() }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            if let failure = pager.loadMoreFailure {
                VStack(spacing: 8) {
                    Text("加载更多失败：\(failure)")
                        .font(.stv(12)).foregroundStyle(STVTheme.secondary)
                    Button { retryLoadMore() } label: { MiniButtonLabel(title: "重试") }
                        .buttonStyle(PressScale())
                }
                .frame(maxWidth: .infinity).padding(.vertical, 16)
            } else if loading {
                DSSpinner(tint: STVTheme.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else if !pager.hasMore && !items.isEmpty {
                Text("没有更多了")
                    .font(.stv(12)).foregroundStyle(STVTheme.tertiary)
                    .frame(maxWidth: .infinity).padding(.vertical, 16)
            }
        }
    }

    private var liveColumns: [GridItem] {
        let width = layout.width - (layout.useRail ? layout.railWidth : 0) - 20
        return Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top),
                     count: LayoutMetrics.columns(containerWidth: width,
                                                  target: DS.Poster.Wide.gridTargetWidth,
                                                  spacing: 8, minCols: 2))
    }

    /// orderedLiveCards：状态序稳定排序，不打乱同状态的内核顺序。
    private var orderedItems: [CoreMediaCard] {
        // 顶部重复卡片去掉：网格扣掉上方货架已展示的直播间。
        let shelfIds = Set(shelves.flatMap { ($0.items ?? []).map(\.id) })
        return items.filter { !shelfIds.contains($0.id) }.enumerated()
            .sorted {
                let l = $0.element.modeLiveState.sortRank
                let r = $1.element.modeLiveState.sortRank
                return l != r ? l < r : $0.offset < $1.offset
            }
            .map(\.element)
    }

    private func shelfSection(_ shelf: CoreShelf) -> some View {
        let width = layout.width - (layout.useRail ? layout.railWidth : 0)
        return VStack(alignment: .leading, spacing: 0) {
            ModeSectionHeader(title: shelf.title ?? "")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(shelf.items ?? []) { card in
                        Button {
                            DS.tick()
                            openedRoom = card
                        } label: {
                            ModeLiveCard(card: card)
                        }
                        .buttonStyle(PressScale(scale: 0.975))
                        .frame(width: DS.Poster.Shelf.wideWidth(wide: width >= 600, container: width))
                    }
                }
                .padding(.horizontal, DS.Space.page)
                .padding(.top, 8)
                .padding(.bottom, 20)
            }
            .scrollIndicators(.hidden)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if searchTerm != nil {
            DSEmptyState("没有找到直播间", systemImage: "magnifyingglass",
                         message: "换个主播名试试；也可以直接粘贴直播间链接，点右上角 + 加关注。")
                .padding(.top, 40)
        } else if selectedChannelId == "rec_bili" || selectedChannelId == "rec_dy" {
            DSEmptyState("热门直播暂时拉不到", systemImage: "flame",
                         message: "平台接口没返回，下拉刷新再试。")
                .padding(.top, 40)
        } else {
            VStack(spacing: DS.Space.s14) {
                DSEmptyState("还没有开播的关注主播", systemImage: "person.2",
                             message: "粘贴虎牙、斗鱼、B 站、抖音的直播间链接或房间号来关注，或到「B站热门」「抖音热门」逛逛。")
                ChipFlowLayout(spacing: DS.Space.s10, centered: true) {
                    ForEach(channels.filter { $0.id == "rec_bili" || $0.id == "rec_dy" }, id: \.id) { channel in
                        Button {
                            selectedChannelId = channel.id
                            Task { await reload() }
                        } label: {
                            Text(channel.title)
                                .font(.stv(14, weight: .semibold))
                                .foregroundStyle(STVTheme.onAccent)
                                .padding(.horizontal, 18)
                                .frame(height: 40)
                                .background(STVTheme.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Button {
                        followMessage = nil
                        showFollowByLink = true
                    } label: {
                        Text("粘贴链接添加主播")
                            .font(.stv(14, weight: .semibold))
                            .foregroundStyle(STVTheme.accent)
                            .padding(.horizontal, 18)
                            .frame(height: 40)
                            .background(STVTheme.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 40)
        }
    }

    // MARK: 粘贴链接加关注

    private var followByLinkSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: DS.Space.s14) {
                Text("粘贴虎牙 / 斗鱼 / B站 / 抖音的直播间链接、分享口令或房间号（如 hy:660000），关注后会出现在对应平台频道里。")
                    .font(.stv(13))
                    .foregroundStyle(STVTheme.secondary)
                TextField("链接 / 口令 / 房间号", text: $followInput, axis: .vertical)
                    .lineLimit(2...4)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.stv(15))
                    .padding(12)
                    .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                        .stroke(STVTheme.glassBorder, lineWidth: 0.7))
                if let followMessage {
                    Text(followMessage)
                        .font(.stv(13))
                        .foregroundStyle(STVTheme.accentWarm)
                }
                Button {
                    Task { await submitFollowByLink() }
                } label: {
                    HStack(spacing: 8) {
                        if followBusy { DSSpinner(tint: STVTheme.onAccent) }
                        Text(followBusy ? "正在识别…" : "加关注")
                            .font(.stv(15, weight: .semibold))
                    }
                    .foregroundStyle(STVTheme.onAccent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(STVTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(followBusy || followInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer()
            }
            .padding(16)
            .background(STVTheme.sheet.ignoresSafeArea())
            .navigationTitle("加关注")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showFollowByLink = false }
                }
            }
        }
        .presentationDetents([.fraction(0.64), .large])
    }

    private func submitFollowByLink() async {
        let input = followInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, !followBusy else { return }
        followBusy = true
        followMessage = nil
        do {
            let result = try await CoreModeClient.shared.followLiveByInput(input)
            followBusy = false
            followInput = ""
            showFollowByLink = false
            // 关注成功直接进房间看看（未开播时房间页会显示未开播态 + 已关注）。
            openedRoom = result.card
        } catch {
            followBusy = false
            if !error.isStaleAccount { followMessage = liveAudioErrorText(error) }
        }
    }

    // MARK: 取数

    private func bootstrap(force: Bool) async {
        if force { kernelState = .checking }
        kernelState = await liveAudioCheckKernel(mode: mode, modeName: "聚合直播")
        guard kernelState == .ready else { return }
        if channels.isEmpty {
            // 内核频道拉不到时用与内核一致的兜底清单，页面不至于只剩搜索框。
            channels = (try? await CoreModeClient.shared.channels(mode)) ?? Self.fallbackChannels
            if channels.isEmpty { channels = Self.fallbackChannels }
            selectedChannelId = channels.first?.id
        }
        await reload()
    }

    private static let fallbackChannels: [CoreChannelTab] = [
        CoreChannelTab(id: "live", title: "开播中", kind: "live"),
        CoreChannelTab(id: "all", title: "全部关注", kind: "live"),
        CoreChannelTab(id: "huya", title: "虎牙", kind: "live"),
        CoreChannelTab(id: "douyu", title: "斗鱼", kind: "live"),
        CoreChannelTab(id: "bilibili", title: "B站", kind: "live"),
        CoreChannelTab(id: "douyin", title: "抖音", kind: "live"),
        CoreChannelTab(id: "rec_bili", title: "B站热门", kind: "live"),
        CoreChannelTab(id: "rec_dy", title: "抖音热门", kind: "live")
    ]

    private func submitSearch() {
        let term = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        searchTerm = term.isEmpty ? nil : term
        Task { await reload() }
    }

    private func reload() async {
        // Never swallowed by an in-flight load: a fast channel switch bumps
        // the generation and the older response is discarded on arrival.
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

    private func fetch(cursor startCursor: String, replacing: Bool, generation gen: Int) async {
        if replacing { loadError = nil }
        // Snapshot the request identity so a mid-flight switch can't mix pages.
        let term = searchTerm
        let channel = selectedChannelId ?? "live"
        var cursor = startCursor
        var replacing = replacing
        while true {
            do {
                let pageItems: [CoreMediaCard]
                let pageCursor: String?
                let pageHasMore: Bool
                var pageShelves: [CoreShelf] = []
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
                        mode, channel: channel, cursor: cursor)
                    // 上游把 hero 并入直播网格首位，货架单独成区。
                    var merged = page.items ?? []
                    if let hero = page.hero, !merged.contains(where: { $0.id == hero.id }) {
                        merged.insert(hero, at: 0)
                    }
                    pageItems = merged
                    pageShelves = (page.shelves ?? []).filter { !($0.items ?? []).isEmpty }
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
                        items = freshCards
                        shelves = term == nil ? pageShelves : []
                        if term == nil {
                            pager.noteSeen(pageShelves.flatMap { ($0.items ?? []).map(\.id) })
                        }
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
                    items = []
                    shelves = []
                    loadError = liveAudioErrorText(error)
                }
                return
            }
        }
    }
}
