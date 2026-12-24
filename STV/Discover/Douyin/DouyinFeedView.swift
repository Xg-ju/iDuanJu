import SwiftUI
import UIKit

/// 抖音平台的内容页：默认全屏竖滑流（推荐/App推荐），精选/关注/历史为网格，
/// 点网格/搜索/作者作品进同一套全屏流定位播放。
/// 顶栏媒体变体：平台胶囊 + 频道 tab + 搜索同高 40，超薄材质 + 白描边。
struct DouyinFeedView: View {
    let platform: DiscoverPlatform
    var onSwitchPlatform: (DiscoverPlatform) -> Void
    var onLogin: () -> Void
    /// 登录回来后递增，触发重拉。
    var reloadToken: Int = 0

    @StateObject private var model: DouyinFeedModel
    @StateObject private var store = DouyinInteractionStore()
    /// 阶段 B 登录态/账号（我的频道头部、失效横幅、账号管理共用一份）。
    @StateObject private var authStore = DouyinAuthStore()
    @StateObject private var pool: DouyinPlayerPool
    @State private var index = 0
    @State private var scrollID: String?
    @State private var dragOffset: CGFloat = 0
    @State private var toast: String?
    @State private var showSearch = false
    @State private var showSwitcher = false
    @State private var searchKeyword = ""
    @State private var commentsCard: CoreMediaCard?
    @State private var authorTarget: AuthorTarget?
    @State private var showAccounts = false
    @State private var liveCard: CoreMediaCard?
    /// 切换/删除/退出账号后递增，通知我的/直播页重拉（旧账号数据不能再用）。
    @State private var accountToken = 0
    /// 网格/搜索/作者点入的全屏流覆盖层（nil = 当前频道本身）。
    @State private var override: Override?
    @Environment(\.layoutMetrics) private var layout
    @Environment(\.rootTabActive) private var rootTabActive
    @Environment(\.scenePhase) private var scenePhase

    struct AuthorTarget: Identifiable {
        var authorId: String
        var name: String
        var avatar: String?
        var id: String { authorId }
    }

    struct Override {
        var items: [CoreMediaCard]
        var title: String
    }

    @MainActor
    init(platform: DiscoverPlatform,
         onSwitchPlatform: @escaping (DiscoverPlatform) -> Void,
         onLogin: @escaping () -> Void,
         reloadToken: Int = 0) {
        self.platform = platform
        self.onSwitchPlatform = onSwitchPlatform
        self.onLogin = onLogin
        self.reloadToken = reloadToken
        _model = StateObject(wrappedValue: DouyinFeedModel(mode: platform.mode))
        _pool = StateObject(wrappedValue: DouyinPlayerPool(mode: platform.mode))
    }

    private var visibleItems: [CoreMediaCard] { override?.items ?? model.items }
    private var isGridChannel: Bool { override == nil && model.channel.isGrid }
    private var playbackAllowed: Bool {
        rootTabActive && scenePhase == .active && authorTarget == nil && !showSearch
            && liveCard == nil && !showAccounts
    }

    /// 底部导航仍保留（唯一出口），信息区/行动轨按底栏高度上移。
    private var bottomPad: CGFloat {
        layout.isTabletCanvas ? 122 : 114
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                Color.black
                content(size: geo.size)
                topBar
                    .padding(.top, 8)
                if let toast {
                    Text(toast)
                        .font(.stv(12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(.black.opacity(0.62), in: Capsule())
                        .padding(.bottom, bottomPad + 56)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .sheet(item: $commentsCard) { card in
                DouyinCommentsView(mode: platform.mode, card: card, store: store) {
                    commentsCard = nil
                    onLogin()
                }
            }
            .sheet(item: $authorTarget) { target in
                DouyinAuthorView(
                    mode: platform.mode,
                    authorId: target.authorId,
                    authorName: target.name,
                    authorAvatar: target.avatar,
                    store: store,
                    onPick: { card, items in
                        authorTarget = nil
                        openOverride(items: items, startAt: card, title: target.name)
                    },
                    onLogin: {
                        authorTarget = nil
                        onLogin()
                    }
                )
            }
            .sheet(isPresented: $showAccounts) {
                DouyinAccountsView(
                    mode: platform.mode,
                    onLogin: {
                        showAccounts = false
                        onLogin()
                    },
                    onChanged: {
                        accountToken += 1
                        model.refreshAfterLogin()
                        Task { await authStore.refresh(mode: platform.mode) }
                    }
                )
                .onDisappear {
                    // 账号页里检测出的失效/验证状态同步回频道横幅。
                    Task { await authStore.refresh(mode: platform.mode) }
                }
            }
            .fullScreenCover(item: $liveCard) { card in
                DouyinLiveRoomView(
                    mode: platform.mode,
                    card: card,
                    authStore: authStore,
                    onLogin: {
                        liveCard = nil
                        onLogin()
                    },
                    onClose: { liveCard = nil }
                )
            }
            .sheet(isPresented: $showSearch) {
                DouyinSearchSheet(
                    mode: platform.mode,
                    initialKeyword: searchKeyword,
                    onPickVideo: { card, items in
                        showSearch = false
                        if card.isLiveCard {
                            liveCard = card
                        } else {
                            openOverride(items: items, startAt: card, title: "搜索")
                        }
                    },
                    onPickAuthor: { target in
                        showSearch = false
                        authorTarget = target
                    }
                )
            }
        }
        .ignoresSafeArea(edges: .bottom)
        .background(Color.black.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task {
            pool.onSession = { card, session in
                store.apply(actions: session.actions, card: card)
            }
            pool.onFinished = { card in
                reportHistory(card: card, finished: true)
            }
            model.start()
            await authStore.refresh(mode: platform.mode)
        }
        .onChange(of: reloadToken) { _ in
            model.refreshAfterLogin()
            Task { await authStore.refresh(mode: platform.mode) }
        }
        .onChange(of: model.channel.id) { _ in
            resetPager()
            pool.teardownAll()
        }
        .onChange(of: model.items) { _ in
            syncPlayback()
        }
        .onChange(of: index) { newIndex in
            handleIndexChange(newIndex)
        }
        .onChange(of: playbackAllowed) { allowed in
            if allowed {
                syncPlayback()
            } else {
                pool.pauseAll()
                reportCurrentHistory()
            }
        }
        .onDisappear {
            pool.pauseAll()
            reportCurrentHistory()
        }
        .alert(item: $store.riskPrompt) { prompt in
            riskAlert(prompt)
        }
        .accessibilityIdentifier("screen.douyinFeed")
    }

    // MARK: 内容区

    @ViewBuilder
    private func content(size: CGSize) -> some View {
        if override != nil {
            pager(size: size)
        } else if model.channel.kind == .mine {
            DouyinMineView(
                mode: platform.mode,
                bottomPad: bottomPad,
                reloadToken: reloadToken + accountToken,
                authStore: authStore,
                onPickVideo: { card, items in
                    openOverride(items: items, startAt: card, title: "我的")
                },
                onPickAuthor: { card in openAuthor(card: card) },
                onPickLive: { card in liveCard = card },
                onLogin: onLogin,
                onAccounts: { showAccounts = true }
            )
            .frame(width: size.width, height: size.height)
        } else if model.channel.kind == .live {
            DouyinLiveGridView(
                mode: platform.mode,
                channelId: model.channel.id,
                channelTitle: model.channel.title,
                bottomPad: bottomPad,
                reloadToken: reloadToken + accountToken,
                authStore: authStore,
                onPickLive: { card in liveCard = card },
                onLogin: onLogin,
                onAccounts: { showAccounts = true }
            )
            .frame(width: size.width, height: size.height)
        } else {
            switch model.phase {
            case .loading:
                ProgressView()
                    .tint(.white)
                    .frame(width: size.width, height: size.height)
            case .kernelUnavailable(let message):
                stateView(
                    symbol: "shippingbox",
                    title: "抖音内核不可用",
                    message: message,
                    actionTitle: "重新检查"
                ) { model.retry() }
                .frame(width: size.width, height: size.height)
            case .failed(let message, let needLogin):
                stateView(
                    symbol: needLogin ? "person.crop.circle.badge.exclamationmark" : "wifi.exclamationmark",
                    title: needLogin
                        ? (model.authExpired ? "登录已失效" : "登录后查看\(model.channel.title)")
                        : "加载失败",
                    message: message,
                    actionTitle: needLogin ? "去登录" : "重新加载"
                ) {
                    if needLogin { onLogin() } else { model.retry() }
                }
                .frame(width: size.width, height: size.height)
            case .empty:
                stateView(
                    symbol: "film.stack",
                    title: "这个频道暂时没有内容",
                    message: model.signedIn ? "换个频道看看，或稍后再来。" : "登录抖音后能拿到更多内容。",
                    actionTitle: model.signedIn ? "刷新" : "去登录"
                ) {
                    if model.signedIn { model.retry() } else { onLogin() }
                }
                .frame(width: size.width, height: size.height)
            case .ready:
                if isGridChannel {
                    gridContent
                } else {
                    pager(size: size)
                }
            }
        }
    }

    private func stateView(symbol: String, title: String, message: String,
                           actionTitle: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.stv(32, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
            Text(title)
                .font(.stv(16, weight: .semibold))
                .foregroundStyle(.white)
            Text(message)
                .font(.stv(12.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 44)
            Button {
                DS.tick()
                action()
            } label: {
                Text(actionTitle)
                    .font(.stv(14, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(.white, in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: 网格频道（精选/关注/历史）

    private var gridContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !model.filters.isEmpty {
                    filterBar
                }
                if model.authExpired {
                    expiredBanner
                } else if !model.signedIn {
                    loginBanner
                }
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 10),
                                   count: layout.isTabletCanvas ? 4 : 3),
                    spacing: 14
                ) {
                    ForEach(model.items, id: \.id) { card in
                        Button {
                            DS.tick()
                            if card.isLiveCard {
                                liveCard = card
                            } else {
                                openOverride(items: model.items, startAt: card,
                                             title: model.channel.title)
                            }
                        } label: {
                            DouyinGridCard(card: card)
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            if card.id == model.items.last?.id {
                                model.loadMore()
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                if model.loadingMore {
                    ProgressView()
                        .tint(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
            }
            .padding(.top, 64)
            .padding(.bottom, bottomPad)
        }
        .scrollIndicators(.hidden)
        .refreshable { model.retry() }
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.filters, id: \.value) { option in
                    let active = model.selectedFilter == option.value
                        || (model.selectedFilter.isEmpty && option.value == model.filters.first?.value)
                    Button {
                        DS.tick()
                        model.selectFilter(option.value)
                    } label: {
                        Text(option.label)
                            .font(.stv(13, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? .black : .white.opacity(0.88))
                            .padding(.horizontal, 13)
                            .frame(height: 32)
                            .background(
                                active ? AnyShapeStyle(Color.white)
                                       : AnyShapeStyle(.ultraThinMaterial),
                                in: Capsule()
                            )
                            .overlay(Capsule().stroke(.white.opacity(0.15), lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
        }
    }

    private var loginBanner: some View {
        Button {
            DS.tick()
            onLogin()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "person.crop.circle.badge.exclamationmark")
                    .font(.stv(13, weight: .semibold))
                Text("未登录，内容可能不全 · 去登录")
                    .font(.stv(12.5, weight: .semibold))
                Image(systemName: "chevron.right")
                    .font(.stv(10, weight: .bold))
            }
            .foregroundStyle(.white.opacity(0.92))
            .padding(.horizontal, 13)
            .frame(height: 36)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.15), lineWidth: 0.6))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
    }

    /// Cookie 已被抖音作废：明确说失效并引导重新登录，不假装还登录着。
    private var expiredBanner: some View {
        Button {
            DS.tick()
            onLogin()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "person.crop.circle.badge.exclamationmark")
                    .font(.stv(13, weight: .semibold))
                Text("登录已失效 · 重新登录")
                    .font(.stv(12.5, weight: .semibold))
                Image(systemName: "chevron.right")
                    .font(.stv(10, weight: .bold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 13)
            .frame(height: 36)
            .background(Color(red: 1.0, green: 0.23, blue: 0.36).opacity(0.85), in: Capsule())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
    }

    // MARK: 全屏分页

    @ViewBuilder
    private func pager(size: CGSize) -> some View {
        if visibleItems.isEmpty {
            stateView(symbol: "film.stack", title: "没有内容",
                      message: "这组内容已经看完了。", actionTitle: "返回") {
                closeOverride()
            }
            .frame(width: size.width, height: size.height)
        } else if #available(iOS 17.0, *) {
            nativePager(size: size)
        } else {
            legacyPager(size: size)
        }
    }

    /// iOS 17+ 原生分页；页高用容器自身高度，避免吸附错位（1.0.54 骨架经验）。
    @available(iOS 17.0, *)
    private func nativePager(size: CGSize) -> some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(visibleItems, id: \.id) { card in
                    slideView(card: card)
                        .containerRelativeFrame(.vertical, alignment: .top)
                        .containerRelativeFrame(.horizontal)
                        .id(card.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $scrollID)
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.always)
        .ignoresSafeArea()
        .onChange(of: scrollID) { _, id in
            guard let id, let at = visibleItems.firstIndex(where: { $0.id == id }) else { return }
            if at != index { index = at }
        }
        .onAppear {
            if scrollID == nil { scrollID = visibleItems.first?.id }
            syncPlayback()
        }
    }

    /// iOS 16 兜底：手算 offset 吸附。
    private func legacyPager(size: CGSize) -> some View {
        let height = max(size.height, 1)
        return ZStack {
            ForEach(visibleIndices, id: \.self) { i in
                slideView(card: visibleItems[i])
                    .frame(width: size.width, height: size.height)
                    .offset(y: CGFloat(i - index) * height + dragOffset)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 14)
                .onChanged { value in
                    let dy = value.translation.height
                    if (index == 0 && dy > 0) || (index == visibleItems.count - 1 && dy < 0) {
                        dragOffset = dy * 0.32
                    } else {
                        dragOffset = dy
                    }
                }
                .onEnded { value in
                    let predicted = value.predictedEndTranslation.height
                    var target = index
                    if predicted < -height * 0.22 {
                        target = min(index + 1, visibleItems.count - 1)
                    } else if predicted > height * 0.22 {
                        target = max(index - 1, 0)
                    }
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
                        index = target
                        dragOffset = 0
                    }
                }
        )
        .onAppear { syncPlayback() }
    }

    private var visibleIndices: [Int] {
        let count = visibleItems.count
        guard count > 0 else { return [] }
        let safe = min(max(index, 0), count - 1)
        return Array(max(0, safe - 1)...min(count - 1, safe + 1))
    }

    private func slideView(card: CoreMediaCard) -> some View {
        let isCurrent = visibleItems.indices.contains(index) && visibleItems[index].id == card.id
        return DouyinSlideView(
            card: card,
            mode: platform.mode,
            active: isCurrent && playbackAllowed,
            bottomInset: bottomPad,
            store: store,
            pool: pool,
            onOpenComments: { commentsCard = card },
            onOpenAuthor: { openAuthor(card: card) },
            onSearch: { keyword in
                searchKeyword = keyword
                showSearch = true
            },
            onDislike: { dislike(card: card) },
            onToast: { flash($0) }
        )
    }

    // MARK: 顶栏（媒体变体，同高 40）

    private var topBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if override != nil {
                    Button {
                        DS.tick()
                        closeOverride()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.stv(15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay(Circle().stroke(.white.opacity(0.15), lineWidth: 0.7))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("返回")
                    Text(override?.title ?? "")
                        .font(.stv(15, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.45), radius: 5, y: 1)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                } else {
                    platformMenu
                    channelTabs
                    Spacer(minLength: 0)
                }
                Button {
                    DS.tick()
                    searchKeyword = ""
                    showSearch = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.stv(15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(Circle().stroke(.white.opacity(0.15), lineWidth: 0.7))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("douyin.search")
            }
            .padding(.horizontal, 12)

            if override == nil, model.channel.kind == .feed, model.phase == .ready {
                if model.authExpired {
                    expiredBanner
                } else if !model.signedIn {
                    loginBanner
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 平台胶囊：点开形态分组切换 sheet（与发现页其他平台同一套）。
    private var platformMenu: some View {
        Button {
            DS.tick()
            showSwitcher = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: platform.symbol)
                    .font(.stv(15, weight: .semibold))
                Text(platform.name)
                    .font(.stv(15, weight: .semibold))
                Image(systemName: "chevron.down")
                    .font(.stv(11, weight: .bold))
                    .opacity(0.7)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(height: 40)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.15), lineWidth: 0.7))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityIdentifier("douyin.switchPlatform")
        .sheet(isPresented: $showSwitcher) {
            PlatformSwitcherSheet(currentID: platform.id) { item in
                guard item.id != platform.id else { return }
                onSwitchPlatform(item)
            }
        }
    }

    /// 频道 tab：UnderlineTabs 的媒体变体（高 40、白字、下划线宽 28 线宽 3）。
    private var channelTabs: some View {
        ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 22) {
                ForEach(DouyinChannel.all) { channel in
                    let active = channel.id == model.channel.id
                    Button {
                        DS.tick()
                        model.selectChannel(channel)
                    } label: {
                        VStack(spacing: 4) {
                            Text(channel.title)
                                .font(.stv(active ? 17 : 15.5, weight: active ? .heavy : .medium))
                                .foregroundStyle(active ? .white : .white.opacity(0.66))
                                .shadow(color: .black.opacity(0.45), radius: 5, y: 1)
                            Capsule()
                                .fill(active ? Color.white : Color.clear)
                                .frame(width: 28, height: 3)
                        }
                        .frame(height: 40)
                        .fixedSize()
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .id(channel.id)
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(maxWidth: layout.isTabletCanvas ? CGFloat(560) : nil)
        .onAppear {
            proxy.scrollTo(model.channel.id, anchor: .center)
        }
        .onChange(of: model.channel.id) { id in
            withAnimation(.easeInOut(duration: 0.25)) {
                proxy.scrollTo(id, anchor: .center)
            }
        }
        }
    }

    // MARK: 播放同步 / 预加载 / 历史

    private func syncPlayback() {
        guard !isGridChannel, visibleItems.indices.contains(index) else { return }
        let current = visibleItems[index]
        pool.prepare(card: current)
        // 相邻预取：下一条优先，再下一条与上一条。
        for offset in [1, 2, -1] {
            let at = index + offset
            if visibleItems.indices.contains(at) {
                pool.prepare(card: visibleItems[at])
            }
        }
        let keep = Set((index - 1...index + 2).compactMap {
            visibleItems.indices.contains($0) ? visibleItems[$0].id : nil
        })
        pool.prune(keeping: keep)
        if playbackAllowed {
            pool.activate(id: current.id)
        } else {
            pool.pauseAll()
        }
        if override == nil {
            model.loadMoreIfNeeded(currentIndex: index)
        }
    }

    private func handleIndexChange(_ newIndex: Int) {
        // 离开上一条时回写观看历史。
        reportCurrentHistory(excluding: newIndex)
        syncPlayback()
    }

    private func reportCurrentHistory(excluding newIndex: Int? = nil) {
        // index 已切到新条时，上一条由 pool.activeId 记录。
        guard let activeId = pool.activeId,
              let card = visibleItems.first(where: { $0.id == activeId }) else { return }
        if let newIndex, visibleItems.indices.contains(newIndex),
           visibleItems[newIndex].id == activeId { return }
        reportHistory(card: card, finished: false)
    }

    private func reportHistory(card: CoreMediaCard, finished: Bool) {
        guard !card.isLiveCard else { return }
        let position = pool.position(of: card.id)
        let positionSec = finished ? Int(position.duration) : Int(position.position)
        guard finished || positionSec >= 2 else { return }
        Task {
            await CoreModeClient.shared.reportProgress(
                mode: platform.mode, card: card,
                positionSec: positionSec,
                durationSec: Int(position.duration),
                finished: finished
            )
        }
    }

    // MARK: 导航动作

    private func resetPager() {
        index = 0
        scrollID = nil
        override = nil
    }

    private func openOverride(items: [CoreMediaCard], startAt card: CoreMediaCard, title: String) {
        let usable = items.filter { !$0.id.hasPrefix("user:") && !$0.isLiveCard }
        guard !usable.isEmpty else { return }
        override = Override(items: usable, title: title)
        index = usable.firstIndex(where: { $0.id == card.id }) ?? 0
        scrollID = usable[index].id
        syncPlayback()
    }

    private func closeOverride() {
        reportCurrentHistory()
        override = nil
        resetPager()
        pool.teardownAll()
    }

    private func openAuthor(card: CoreMediaCard) {
        guard let authorId = card.authorId, !authorId.isEmpty else {
            flash("这条没有作者信息")
            return
        }
        authorTarget = AuthorTarget(
            authorId: authorId,
            name: card.author ?? card.title ?? "抖音创作者",
            // 用户卡（关注列表）的头像在 cover 里，视频卡在 extra.authorAvatar。
            avatar: card.authorAvatar ?? (card.id.hasPrefix("user:") ? card.cover : nil)
        )
    }

    private func dislike(card: CoreMediaCard) {
        store.dislike(mode: platform.mode, card: card) { ok in
            guard ok else { return }
            flash("已减少此类推荐")
            if override != nil {
                override?.items.removeAll { $0.id == card.id }
            } else {
                model.remove(id: card.id)
            }
            if index >= visibleItems.count {
                index = max(0, visibleItems.count - 1)
            }
            scrollID = visibleItems.indices.contains(index) ? visibleItems[index].id : nil
            syncPlayback()
        }
    }

    private func flash(_ text: String) {
        withAnimation(.easeOut(duration: 0.18)) { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            withAnimation(.easeIn(duration: 0.2)) { toast = nil }
        }
    }

    private func riskAlert(_ prompt: DouyinRiskPrompt) -> Alert {
        switch prompt.kind {
        case .verify:
            return Alert(
                title: Text(prompt.title), message: Text(prompt.message),
                primaryButton: .default(Text("去网页版抖音")) {
                    if let url = URL(string: "https://www.douyin.com/") {
                        UIApplication.shared.open(url)
                    }
                },
                secondaryButton: .cancel(Text("知道了"))
            )
        case .login:
            return Alert(
                title: Text(prompt.title), message: Text(prompt.message),
                primaryButton: .default(Text("去登录")) { onLogin() },
                secondaryButton: .cancel(Text("知道了"))
            )
        case .failed:
            return Alert(
                title: Text(prompt.title), message: Text(prompt.message),
                dismissButton: .default(Text("知道了"))
            )
        }
    }
}

// MARK: - 搜索

/// 抖音内搜索：建议/热搜/最近 + 分类结果（视频进流、用户进作者页）。
private struct DouyinSearchSheet: View {
    let mode: String
    let initialKeyword: String
    var onPickVideo: (CoreMediaCard, [CoreMediaCard]) -> Void
    var onPickAuthor: (DouyinFeedView.AuthorTarget) -> Void

    @State private var keyword = ""
    @State private var sections: [CoreSearchSection] = []
    @State private var suggestions: [String] = []
    @State private var hot: [String] = []
    @State private var recent: [String] = []
    @State private var loading = false
    @State private var failed: String?
    @State private var searched = false
    @Environment(\.layoutMetrics) private var layout

    var body: some View {
        DSSheet("在抖音里搜", content: {
            VStack(spacing: 12) {
                searchField
                content
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
            .background(Color.black)
        })
        .dsSheetChrome([.large])
        .task {
            if !initialKeyword.isEmpty {
                keyword = initialKeyword
                await search()
            } else {
                await loadSuggest()
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.stv(14, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
            TextField("输入关键词", text: $keyword)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.stv(15))
                .foregroundStyle(.white)
                .submitLabel(.search)
                .onSubmit { Task { await search() } }
                .onChange(of: keyword) { _ in
                    if keyword.isEmpty { searched = false }
                }
            if !keyword.isEmpty {
                Button {
                    keyword = ""
                    sections = []
                    searched = false
                    failed = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.white.opacity(0.55))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.15), lineWidth: 0.7))
    }

    @ViewBuilder
    private var content: some View {
        if loading {
            ProgressView().tint(.white)
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
            Spacer(minLength: 0)
        } else if let failed {
            Text(failed)
                .font(.stv(13))
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
            Spacer(minLength: 0)
        } else if !searched {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !recent.isEmpty {
                        chipSection(title: "最近搜索", words: recent)
                    }
                    if !hot.isEmpty {
                        chipSection(title: "热搜", words: hot)
                    }
                    if !suggestions.isEmpty {
                        chipSection(title: "猜你想搜", words: suggestions)
                    }
                    if recent.isEmpty, hot.isEmpty, suggestions.isEmpty {
                        Text("搜视频、作者、话题")
                            .font(.stv(13))
                            .foregroundStyle(.white.opacity(0.55))
                            .frame(maxWidth: .infinity)
                            .padding(.top, 32)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
        } else if sections.allSatisfy({ ($0.items ?? []).isEmpty }) {
            Text("没有搜到相关结果")
                .font(.stv(13))
                .foregroundStyle(.white.opacity(0.6))
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
            Spacer(minLength: 0)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(Array(sections.enumerated()), id: \.offset) { pair in
                        sectionView(pair.element)
                    }
                }
                .padding(.bottom, 12)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func chipSection(title: String, words: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.stv(13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
            FlowChips(words: words) { word in
                keyword = word
                Task { await search() }
            }
        }
    }

    @ViewBuilder
    private func sectionView(_ section: CoreSearchSection) -> some View {
        let items = section.items ?? []
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if let label = section.label, !label.isEmpty {
                    Text(label)
                        .font(.stv(14, weight: .bold))
                        .foregroundStyle(.white)
                }
                let users = items.filter { $0.id.hasPrefix("user:") }
                let videos = items.filter { !$0.id.hasPrefix("user:") }
                ForEach(users, id: \.id) { user in
                    Button {
                        DS.tick()
                        onPickAuthor(DouyinFeedView.AuthorTarget(
                            authorId: user.authorId ?? String(user.id.dropFirst(5)),
                            name: user.title ?? user.author ?? "抖音创作者",
                            avatar: user.cover
                        ))
                    } label: {
                        HStack(spacing: 12) {
                            AsyncImage(url: URL(string: user.cover ?? "")) { phase in
                                switch phase {
                                case .success(let image):
                                    image.resizable().scaledToFill()
                                default:
                                    Circle().fill(Color(white: 0.2))
                                }
                            }
                            .frame(width: 46, height: 46)
                            .clipShape(Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(user.title ?? "抖音创作者")
                                    .font(.stv(14, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                if let subtitle = user.subtitle, !subtitle.isEmpty {
                                    Text(subtitle)
                                        .font(.stv(12))
                                        .foregroundStyle(.white.opacity(0.55))
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.stv(11, weight: .bold))
                                .foregroundStyle(.white.opacity(0.4))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if !videos.isEmpty {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 10),
                                       count: layout.isTabletCanvas ? 4 : 3),
                        spacing: 14
                    ) {
                        ForEach(videos, id: \.id) { card in
                            Button {
                                DS.tick()
                                onPickVideo(card, videos)
                            } label: {
                                DouyinGridCard(card: card)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func loadSuggest() async {
        if let result = try? await CoreModeClient.shared.searchSuggest(mode, keyword: "") {
            suggestions = result.suggestions
            hot = result.hot
            recent = result.recent
        }
    }

    private func search() async {
        let term = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        loading = true
        failed = nil
        defer { loading = false }
        do {
            sections = try await CoreModeClient.shared.searchSections(
                mode, keyword: term, cursor: ""
            )
            searched = true
        } catch {
            failed = error.localizedDescription
            searched = true
        }
    }
}

/// 简单流式 chip 排布（搜索建议/热搜）。
private struct FlowChips: View {
    let words: [String]
    var onPick: (String) -> Void

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 92), spacing: 8, alignment: .leading)],
            alignment: .leading, spacing: 8
        ) {
            ForEach(words, id: \.self) { word in
                Button {
                    DS.tick()
                    onPick(word)
                } label: {
                    Text(word)
                        .font(.stv(13))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().stroke(.white.opacity(0.15), lineWidth: 0.6))
                }
                .buttonStyle(.plain)
            }
        }
    }
}
