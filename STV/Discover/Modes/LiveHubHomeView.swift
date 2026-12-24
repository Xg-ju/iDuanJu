import SwiftUI

/// 聚合直播首页（发现页「直播」组，阶段 C-2）。
///
/// 频道全部来自内核 live mode 的 channels（开播中 / 全部关注 / 虎牙 / 斗鱼 /
/// B站 / 抖音 / B站热门 / 抖音热门 + 用户分组），不写死：内核增删频道这里自动跟。
/// 虎牙/斗鱼/B站/抖音四平台频道是「我关注的该平台房间」，热门频道才是发现流——
/// 这是内核的既有语义（feedFollowed vs feedRec*），空态里把这件事说清楚，
/// 并给「去看热门 / 粘贴链接加关注」两个出口，不让人对着空网格猜。
struct LiveHubHomeView: View {
    @Environment(\.layoutMetrics) private var layout
    @State private var kernelState: LiveAudioKernelState = .checking
    @State private var channels: [CoreChannelTab] = []
    @State private var selectedChannelId: String?
    @State private var items: [CoreMediaCard] = []
    @State private var nextCursor = ""
    @State private var hasMore = false
    @State private var loading = false
    @State private var loadError: String?
    @State private var didBootstrap = false
    /// Bumped on every reload; stale responses never overwrite a newer channel/search.
    @State private var generation = 0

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
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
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
                .padding(.horizontal, 16)
                .padding(.top, 4)

                if searchTerm == nil {
                    LiveAudioChannelBar(channels: channels, selectedId: selectedChannelId) { channel in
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
                    .padding(.horizontal, 16)
                }

                grid
            }
            .padding(.bottom, 120)
        }
        .scrollIndicators(.hidden)
        .refreshable { await reload() }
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
            LazyVGrid(columns: layout.wideGridItems(spacing: 12), spacing: 16) {
                ForEach(items) { card in
                    Button {
                        DS.tick()
                        openedRoom = card
                    } label: {
                        LiveHubRoomCard(card: card)
                    }
                    .buttonStyle(.plain)
                    .onAppear {
                        if card.id == items.last?.id { loadMore() }
                    }
                }
            }
            .padding(.horizontal, layout.pagePadding)
            if loading {
                DSSpinner(tint: STVTheme.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if searchTerm != nil {
            DSEmptyState("没搜到直播间", systemImage: "magnifyingglass",
                         message: "换个主播名试试；也可以直接粘贴直播间链接，点右上角 + 加关注。")
                .padding(.top, 40)
        } else if selectedChannelId == "rec_bili" || selectedChannelId == "rec_dy" {
            DSEmptyState("热门直播暂时拉不到", systemImage: "flame",
                         message: "平台接口没返回，下拉刷新再试。")
                .padding(.top, 40)
        } else {
            VStack(spacing: 14) {
                DSEmptyState("这里还没有关注的直播间", systemImage: "person.2",
                             message: "开播中 / 全部关注 / 四个平台频道显示的是你关注的房间。先去热门里逛逛，或粘贴房间链接加关注。")
                ChipFlowLayout(spacing: 10, centered: true) {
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
                        Text("粘贴链接加关注")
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
            VStack(alignment: .leading, spacing: 14) {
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
                            .font(.stv(16, weight: .semibold))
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
        .presentationDetents([.medium])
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

    private func fetch(cursor: String, replacing: Bool, generation gen: Int) async {
        if !replacing, loading { return }
        loading = true
        if replacing { loadError = nil }
        // Snapshot the request identity so a mid-flight switch can't mix pages.
        let term = searchTerm
        let channel = selectedChannelId ?? "live"
        do {
            let pageItems: [CoreMediaCard]
            let pageCursor: String
            let pageHasMore: Bool
            if let term {
                let sections = try await CoreModeClient.shared.searchSections(
                    mode, keyword: term, cursor: cursor)
                if let sectionError = sections.first(where: { !($0.error ?? "").isEmpty })?.error,
                   sections.allSatisfy({ ($0.items ?? []).isEmpty }) {
                    throw ProviderError.upstream(sectionError)
                }
                pageItems = sections.flatMap { $0.items ?? [] }
                pageCursor = sections.compactMap { $0.nextCursor }.first { !$0.isEmpty } ?? ""
                pageHasMore = !pageCursor.isEmpty
            } else {
                let page = try await CoreModeClient.shared.feed(
                    mode, channel: channel, cursor: cursor)
                pageItems = page.items ?? []
                pageCursor = page.nextCursor ?? ""
                pageHasMore = (page.hasMore ?? false) && !pageCursor.isEmpty
            }
            guard gen == generation else { return }
            if replacing {
                items = pageItems
            } else {
                let known = Set(items.map(\.id))
                items += pageItems.filter { !known.contains($0.id) }
            }
            nextCursor = pageCursor
            hasMore = pageHasMore && !pageItems.isEmpty
            loadError = nil
        } catch {
            guard gen == generation, !error.isStaleAccount else { return }
            if replacing {
                items = []
                loadError = liveAudioErrorText(error)
            }
            hasMore = false
        }
        if gen == generation { loading = false }
    }
}

/// 直播间网格卡：16:9 封面 + 平台角标 + 在播状态 + 标题/主播。
struct LiveHubRoomCard: View {
    let card: CoreMediaCard

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .topLeading) {
                LiveAudioCover(url: card.cover, symbol: "antenna.radiowaves.left.and.right")
                    .aspectRatio(DS.Poster.wideAspect, contentMode: .fit)
                HStack(spacing: 5) {
                    if let label = card.livePlatformLabel {
                        Text(label)
                            .font(.stv(11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .frame(height: 20)
                            .background(Color.black.opacity(0.55), in: Capsule())
                    }
                    if card.isRoomOnline {
                        HStack(spacing: 4) {
                            Circle().fill(Color.red).frame(width: 6, height: 6)
                            Text("直播中")
                                .font(.stv(11, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(Color.black.opacity(0.55), in: Capsule())
                    }
                }
                .padding(7)
            }
            Text(card.title ?? card.author ?? "直播间")
                .font(.stv(14, weight: .semibold))
                .foregroundStyle(card.isRoomOnline ? STVTheme.text : STVTheme.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            HStack(spacing: 5) {
                if let author = card.author, !author.isEmpty {
                    Text(author).lineLimit(1)
                }
                if let subtitle = card.subtitle, !subtitle.isEmpty {
                    if !(card.author ?? "").isEmpty { Text("·") }
                    Text(subtitle).lineLimit(1)
                }
                if !card.isRoomOnline {
                    Text(card.liveState == "replay" ? "回放" : "未开播")
                        .foregroundStyle(STVTheme.tertiary)
                }
            }
            .font(.stv(12))
            .foregroundStyle(STVTheme.secondary)
        }
        .contentShape(Rectangle())
    }
}
