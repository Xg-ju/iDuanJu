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
    /// 是否当前可见平台：发现页常驻预加载时抖音层隐藏挂载，
    /// 隐藏时只预加载数据/缓冲，绝不出声；切回可见即恢复播放。
    var isVisible: Bool = true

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
    /// 账号代次观察：从任何入口（账号页/登录页/「我的」页/伴侣同步）切账号，
    /// 本页都清互动/播放池并重拉，不只靠账号页的 onChanged 回调。
    @ObservedObject private var accountSession = CoreAccountSession.shared
    /// 已处理过的账号代次：代次观察与账号页 onChanged 同轮触发时只处理一次。
    @State private var handledAccountGeneration = 0
    /// 网格/搜索/作者点入的全屏流覆盖层（nil = 当前频道本身）。
    @State private var override: Override?
    @Environment(\.layoutMetrics) private var layout
    @Environment(\.rootTabActive) private var rootTabActive
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.usesNativeLiquidTabBar) private var usesNativeLiquidTabBar
    /// 「我的」/直播页访问过后常驻挂载，切频道不销毁重建（旧版每次切回都空白重拉）。
    @State private var visitedMine = false
    @State private var visitedLive = false
    @State private var lastLiveChannelId = "live"
    @State private var lastLiveChannelTitle = "直播"
    /// 各分类各自的滚动位置/当前视频：横滑或点按切分类后切回，
    /// 恢复到离开时的那一条，不回顶、不重拉（列表快照在 model 层）。
    struct ChannelPosition {
        var index: Int = 0
        var scrollID: String?
        var gridScrollID: String?
    }
    @State private var channelPositions: [String: ChannelPosition] = [:]
    /// 当前图文帖页码（slide 上报）：横滑切分类的边缘判定。
    @State private var currentPhotoIndex = 0
    @State private var currentPhotoCount = 0
    /// 横滑起手时的图文页码快照：翻图后页码已变，边缘判定必须用起手值，
    /// 否则「翻到末图」那一滑会顺带把分类也切掉。
    @State private var swipePhotoCapture: (index: Int, count: Int)?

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
         reloadToken: Int = 0,
         isVisible: Bool = true) {
        self.platform = platform
        self.onSwitchPlatform = onSwitchPlatform
        self.onLogin = onLogin
        self.reloadToken = reloadToken
        self.isVisible = isVisible
        _model = StateObject(wrappedValue: DouyinFeedModel(mode: platform.mode))
        _pool = StateObject(wrappedValue: DouyinPlayerPool(mode: platform.mode))
    }

    private var visibleItems: [CoreMediaCard] { override?.items ?? model.items }
    private var isGridChannel: Bool { override == nil && model.channel.isGrid }
    private var playbackAllowed: Bool {
        // 切到其他页/其他平台/后台/作者页/搜索/直播间/账号页：停声。
        // 评论区打开不静音（官方半屏评论视频继续播），故不含 commentsCard；
        // 转发面板同理不暂停。平台切换弹窗打开时暂停防串声。
        isVisible && rootTabActive && scenePhase == .active && authorTarget == nil && !showSearch
            && liveCard == nil && !showAccounts && !showSwitcher
    }

    /// 宽屏主导航已改侧边栏（内容区由根视图 leading inset 避让），顶栏不再给顶部胶囊留位；
    /// 仅平板窄窗仍走系统顶部胶囊时才留位，不与频道行重叠。
    private var topNavReserve: CGFloat {
        (usesNativeLiquidTabBar && layout.isTabletCanvas && !layout.useRail) ? 54 : 0
    }

    /// 顶栏可用宽：扣掉侧边导航占位，频道行居中宽随展开/收起收缩，不被侧边栏顶出屏外。
    private var topBarContentWidth: CGFloat {
        layout.width - (layout.useRail ? layout.railWidth : 0)
    }

    /// 弹幕轨道起点（屏幕绝对坐标，slide 层忽略安全区）：
    /// 真实顶部安全区 + 主导航留位 + 顶栏上边距 8 + 顶栏高 40 + 间距 12；
    /// 未登录/失效横幅在场时再下移横幅高（36+间距 8），弹幕不飘进顶栏区。
    /// 旧版写死 56，没算状态栏安全区，首轨直接压在频道 tab 上。
    private func danmakuTopInset(safeTop: CGFloat) -> CGFloat {
        var inset = safeTop + topNavReserve + 60
        if override == nil, model.channel.kind == .feed, model.phase == .ready,
           model.authExpired || !model.signedIn {
            inset += 44
        }
        return inset
    }

    var body: some View {
        GeometryReader { geo in
            // 底部 inset 读真实 safeArea（含主导航 Dock/指示条/rail 模式），不写死：
            // Dock 收缩展开、iPad rail 无底栏时信息区都跟随真实高度。
            let bottomPad = geo.safeAreaInsets.bottom
            let fullSize = CGSize(width: geo.size.width,
                                  height: geo.size.height + geo.safeAreaInsets.bottom)
            ZStack(alignment: .top) {
                Color.black
                content(size: fullSize, bottomPad: bottomPad, safeTop: geo.safeAreaInsets.top)
                    .simultaneousGesture(channelSwipeGesture)
                topBar
                    .padding(.top, 8 + topNavReserve)
                if model.loadMoreFailure != nil, override == nil,
                   model.channel.kind == .feed {
                    Button {
                        DS.tick()
                        model.retryLoadMore()
                    } label: {
                        Text("加载更多失败 · 点按重试")
                            .font(.stv(12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(.black.opacity(0.68), in: Capsule())
                            .overlay(Capsule().stroke(.white.opacity(0.25), lineWidth: 0.7))
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, bottomPad + 128)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                }
                if let toast {
                    Text(toast)
                        .font(.stv(12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(.black.opacity(0.62), in: Capsule())
                        .padding(.bottom, bottomPad + 72)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            // 只让内容层忽略底部安全区：GeometryReader 本身仍读得到真实 bottom inset。
            .ignoresSafeArea(edges: .bottom)
            .sheet(item: $commentsCard) { card in
                DouyinCommentsView(mode: platform.mode, card: card, store: store) {
                    commentsCard = nil
                    presentAfterDismiss { onLogin() }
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
                        if card.isLiveCard {
                            presentAfterDismiss { liveCard = card }
                        } else {
                            openOverride(items: items, startAt: card, title: target.name)
                        }
                    },
                    onLogin: {
                        authorTarget = nil
                        presentAfterDismiss { onLogin() }
                    }
                )
            }
            .sheet(isPresented: $showAccounts) {
                DouyinAccountsView(
                    mode: platform.mode,
                    onLogin: {
                        showAccounts = false
                        presentAfterDismiss { onLogin() }
                    },
                    onChanged: {
                        handleAccountChange()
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
                        presentAfterDismiss { onLogin() }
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
                            presentAfterDismiss { liveCard = card }
                        } else {
                            openOverride(items: items, startAt: card, title: "搜索")
                        }
                    },
                    onPickAuthor: { target in
                        showSearch = false
                        presentAfterDismiss { authorTarget = target }
                    }
                )
            }
        }
        .background(Color.black.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task {
            pool.onSession = { card, session in
                store.apply(actions: session.actions, card: card)
            }
            pool.onFinished = { card in
                reportHistory(card: card, finished: true)
            }
            if model.channel.kind == .mine { visitedMine = true }
            if model.channel.kind == .live {
                visitedLive = true
                lastLiveChannelId = model.channel.id
                lastLiveChannelTitle = model.channel.title
            }
            PlatformSwitcherCache.shared.warm()
            model.start()
            await authStore.refresh(mode: platform.mode)
        }
        .onChange(of: accountSession.generation(for: platform.mode)) { _ in
            handleAccountChange()
        }
        .onChange(of: reloadToken) { _ in
            // 登录页关闭：若期间换了账号，代次观察已处理，这里只处理
            // 没换账号的关闭（保持原有刷新行为）；换了账号则走统一入口去重。
            if accountSession.generation(for: platform.mode) != handledAccountGeneration {
                handleAccountChange()
            } else {
                store.resetForAccountChange()
                pool.teardownAll()
                model.refreshAfterLogin()
                Task { await authStore.refresh(mode: platform.mode) }
            }
        }
        .onChange(of: model.channel.id) { _ in
            if model.channel.kind == .mine { visitedMine = true }
            if model.channel.kind == .live {
                visitedLive = true
                lastLiveChannelId = model.channel.id
                lastLiveChannelTitle = model.channel.title
            }
            // 切分类：先停声（旧分类视频绝不串到新分类出声），再恢复
            // 该分类离开时的位置/当前视频；播放池不拆，切回即播不重拉。
            pool.pauseAll()
            pool.holdRate = nil
            override = nil
            restoreChannelPosition()
            syncPlayback()
        }
        .onChange(of: store.transientNotice) { notice in
            if let notice { flash(notice.text) }
        }
        .onChange(of: model.items) { _ in
            syncPlayback()
        }
        .onChange(of: index) { newIndex in
            saveChannelPosition()
            handleIndexChange(newIndex)
        }
        .onChange(of: scrollID) { _ in
            saveChannelPosition()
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
    private func content(size: CGSize, bottomPad: CGFloat, safeTop: CGFloat) -> some View {
        ZStack {
            // 「我的」/直播常驻层：访问过就挂着，切走只隐藏，切回即显不空白不重拉。
            if visitedMine {
                DouyinMineView(
                    mode: platform.mode,
                    bottomPad: bottomPad + 16,
                    topPad: 64 + topNavReserve,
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
                .opacity(model.channel.kind == .mine && override == nil ? 1 : 0)
                .allowsHitTesting(model.channel.kind == .mine && override == nil)
                .accessibilityHidden(!(model.channel.kind == .mine && override == nil))
            }
            if visitedLive {
                DouyinLiveGridView(
                    mode: platform.mode,
                    channelId: lastLiveChannelId,
                    channelTitle: lastLiveChannelTitle,
                    bottomPad: bottomPad + 16,
                    topPad: 64 + topNavReserve,
                    reloadToken: reloadToken + accountToken,
                    authStore: authStore,
                    onPickLive: { card in liveCard = card },
                    onLogin: onLogin,
                    onAccounts: { showAccounts = true }
                )
                .frame(width: size.width, height: size.height)
                .opacity(model.channel.kind == .live && override == nil ? 1 : 0)
                .allowsHitTesting(model.channel.kind == .live && override == nil)
                .accessibilityHidden(!(model.channel.kind == .live && override == nil))
            }
            mainContent(size: size, bottomPad: bottomPad, safeTop: safeTop)
        }
    }

    @ViewBuilder
    private func mainContent(size: CGSize, bottomPad: CGFloat, safeTop: CGFloat) -> some View {
        if override != nil {
            pager(size: size, bottomPad: bottomPad, safeTop: safeTop)
        } else if model.channel.kind == .mine || model.channel.kind == .live {
            // 常驻层在下层显示，这里不盖黑块。
            Color.clear.frame(width: size.width, height: size.height)
                .allowsHitTesting(false)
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
                    gridContent(bottomPad: bottomPad)
                } else {
                    pager(size: size, bottomPad: bottomPad, safeTop: safeTop)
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

    private func gridContent(bottomPad: CGFloat) -> some View {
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
                LazyVGrid(columns: layout.posterGridItems(spacing: 10), spacing: 14) {
                    ForEach(Array(model.items.enumerated()), id: \.element.id) { pair in
                        Button {
                            DS.tick()
                            if pair.element.isLiveCard {
                                liveCard = pair.element
                            } else {
                                openOverride(items: model.items, startAt: pair.element,
                                             title: model.channel.title)
                            }
                        } label: {
                            DouyinGridCard(card: pair.element)
                        }
                        .buttonStyle(.plain)
                        .id(pair.element.id)
                        .onAppear {
                            if pair.offset >= model.items.count - 8 {
                                model.loadMore()
                            }
                        }
                    }
                }
                .padding(.horizontal, layout.pagePadding)
                loadMoreFooter
            }
            .padding(.top, 64 + topNavReserve)
            .padding(.bottom, bottomPad + 16)
        }
        .scrollIndicators(.hidden)
        .modifier(GridScrollRestore(
            position: Binding(
                get: { channelPositions[model.channel.id]?.gridScrollID },
                set: { channelPositions[model.channel.id, default: ChannelPosition()].gridScrollID = $0 }
            )))
        .refreshable { model.retry() }
    }

    /// 分页失败显形重试（网格底部 / 全屏流浮层共用文案）。
    @ViewBuilder
    private var loadMoreFooter: some View {
        if model.loadingMore {
            ProgressView()
                .tint(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
        } else if let failure = model.loadMoreFailure {
            VStack(spacing: 8) {
                Text("加载更多失败：\(failure)")
                    .font(.stv(12.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                Button {
                    DS.tick()
                    model.retryLoadMore()
                } label: {
                    Text("重试加载")
                        .font(.stv(13, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(.white, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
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
                            .foregroundStyle(.white.opacity(active ? 1 : 0.72))
                            .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
                            .padding(.horizontal, 8)
                            .frame(height: 32)
                            .contentShape(Rectangle())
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
            .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
            .frame(height: 36)
            .contentShape(Rectangle())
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
    private func pager(size: CGSize, bottomPad: CGFloat, safeTop: CGFloat) -> some View {
        if visibleItems.isEmpty {
            stateView(symbol: "film.stack", title: "没有内容",
                      message: "这组内容已经看完了。", actionTitle: "返回") {
                closeOverride()
            }
            .frame(width: size.width, height: size.height)
        } else if #available(iOS 17.0, *) {
            nativePager(size: size, bottomPad: bottomPad, safeTop: safeTop)
        } else {
            legacyPager(size: size, bottomPad: bottomPad, safeTop: safeTop)
        }
    }

    /// iOS 17+ 原生分页；页高用容器自身高度，避免吸附错位（1.0.54 骨架经验）。
    @available(iOS 17.0, *)
    private func nativePager(size: CGSize, bottomPad: CGFloat, safeTop: CGFloat) -> some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(visibleItems, id: \.id) { card in
                    slideView(card: card, bottomPad: bottomPad, safeTop: safeTop)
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
            if scrollID == nil || !visibleItems.contains(where: { $0.id == scrollID }) {
                let at = min(max(index, 0), visibleItems.count - 1)
                if visibleItems.indices.contains(at) { scrollID = visibleItems[at].id }
            }
            syncPlayback()
        }
    }

    /// iOS 16 兜底：手算 offset 吸附。
    private func legacyPager(size: CGSize, bottomPad: CGFloat, safeTop: CGFloat) -> some View {
        let height = max(size.height, 1)
        return ZStack {
            ForEach(visibleIndices, id: \.self) { i in
                slideView(card: visibleItems[i], bottomPad: bottomPad, safeTop: safeTop)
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

    private func slideView(card: CoreMediaCard, bottomPad: CGFloat, safeTop: CGFloat) -> some View {
        let isCurrent = visibleItems.indices.contains(index) && visibleItems[index].id == card.id
        return DouyinSlideView(
            card: card,
            mode: platform.mode,
            active: isCurrent && playbackAllowed,
            bottomInset: bottomPad,
            topInset: danmakuTopInset(safeTop: safeTop),
            store: store,
            pool: pool,
            onOpenComments: { commentsCard = card },
            onOpenAuthor: { openAuthor(card: card) },
            onOpenLive: { liveCard = card },
            onSearch: { keyword in
                searchKeyword = keyword
                showSearch = true
            },
            onDislike: { dislike(card: card) },
            onToast: { flash($0) },
            onLogin: onLogin,
            onPhotoIndexChange: { photoIndex, photoCount in
                currentPhotoIndex = photoIndex
                currentPhotoCount = photoCount
            }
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
                            .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
                            .frame(width: 40, height: 40)
                            .contentShape(Rectangle())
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
                        .frame(maxWidth: .infinity)
                }
                Button {
                    DS.tick()
                    searchKeyword = ""
                    showSearch = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.stv(15, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
                        .frame(width: 40, height: 32)
                        .frame(height: 40, alignment: .top)
                        .contentShape(Rectangle())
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
    /// 胶囊高 32 贴顶栏行顶（frame 40 顶对齐），胶囊中心与频道 tab
    /// 文字中心同高——旧版裸文字在 40 高里居中、tab 文字在下划线上方，
    /// 两边基线差一截看起来怪；现在胶囊/tab/搜索三者文字同线。
    private var platformMenu: some View {
        Button {
            DS.tick()
            showSwitcher = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: platform.symbol)
                    .font(.stv(14, weight: .semibold))
                Text(platform.name)
                    .font(.stv(14.5, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.stv(10, weight: .bold))
                    .opacity(0.7)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .frame(height: 32)
            .background(.black.opacity(0.38), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.22), lineWidth: 0.7))
            .frame(height: 40, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onAppear { PlatformSwitcherCache.shared.warm() }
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
            .frame(minWidth: layout.isTabletCanvas ? min(560, max(0, topBarContentWidth - 188)) : max(0, layout.width - 188),
                   alignment: .center)
        }
        .frame(maxWidth: layout.isTabletCanvas ? min(640, max(0, topBarContentWidth - 140)) : nil)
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

    /// 切账号统一处理（代次观察/账号页回调/登录页关闭共用，按代次去重）：
    /// 互动状态清零防串号，播放池拆掉旧会话，我的/直播常驻层失效，列表重拉。
    private func handleAccountChange() {
        let generation = accountSession.generation(for: platform.mode)
        guard generation != handledAccountGeneration else { return }
        handledAccountGeneration = generation
        store.resetForAccountChange()
        pool.teardownAll()
        accountToken += 1
        model.refreshAfterLogin()
        Task { await authStore.refresh(mode: platform.mode) }
    }

    // MARK: 播放同步 / 预加载 / 历史

    private func syncPlayback() {
        // 网格/我的/直播分类没有全屏流在播：明确停声，不靠拆池。
        if override == nil, model.channel.kind != .feed {
            pool.pauseAll()
            return
        }
        guard !isGridChannel, visibleItems.indices.contains(index) else {
            if isGridChannel { pool.pauseAll() }
            return
        }
        let current = visibleItems[index]
        pool.prepare(card: current, level: .full)
        // 预取分级：下一条全缓冲，再下一条只取会话不拉流，上一条全缓冲（回滑即播）。
        if visibleItems.indices.contains(index + 1) {
            pool.prepare(card: visibleItems[index + 1], level: .full)
        }
        if visibleItems.indices.contains(index + 2) {
            pool.prepare(card: visibleItems[index + 2], level: .sessionOnly)
        }
        if visibleItems.indices.contains(index - 1) {
            pool.prepare(card: visibleItems[index - 1], level: .full)
        }
        // 相邻封面预取进共享缓存，滑到新条不现拉（走统一 prefetch API）。
        let neighborCovers = [1, 2, -1].compactMap { offset -> String? in
            let at = index + offset
            guard visibleItems.indices.contains(at) else { return nil }
            return DouyinRemoteImage<EmptyView>.normalize(visibleItems[at].cover)
        }
        CoverStore.shared.prefetch(urls: neighborCovers, maxPixelSize: CoverPixels.hero)
        var keep = Set((index - 1...index + 2).compactMap {
            visibleItems.indices.contains($0) ? visibleItems[$0].id : nil
        })
        // 各分类当前视频的播放器保留（暂停态）：切回即播、不重拉会话。
        for position in channelPositions.values {
            if let id = position.scrollID { keep.insert(id) }
        }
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

    private func saveChannelPosition() {
        guard override == nil else { return }
        var position = channelPositions[model.channel.id] ?? ChannelPosition()
        position.index = index
        if visibleItems.indices.contains(index) {
            position.scrollID = visibleItems[index].id
        }
        channelPositions[model.channel.id] = position
    }

    /// 恢复某分类离开时的位置：index/scrollID 对齐到恢复的列表，
    /// 列表还没回来时先记 index，items 到达后由 syncPlayback/pager 对齐。
    private func restoreChannelPosition() {
        let position = channelPositions[model.channel.id] ?? ChannelPosition()
        if visibleItems.isEmpty {
            index = max(0, position.index)
            scrollID = position.scrollID
        } else {
            let byId = position.scrollID.flatMap { id in
                visibleItems.firstIndex(where: { $0.id == id })
            }
            index = min(max(byId ?? position.index, 0), visibleItems.count - 1)
            scrollID = visibleItems[index].id
        }
        currentPhotoIndex = 0
        currentPhotoCount = 0
    }

    /// 横滑切分类：非图文直接切相邻分类；图文帖内横滑先翻图，
    /// 翻到边缘（首图右滑/末图左滑）再切分类，与图文横滑不冲突。
    /// 纵向为主的滑动不触发（竖滑分页优先）；覆盖层（网格点入）不切。
    private var channelSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 28)
            .onChanged { _ in
                if swipePhotoCapture == nil {
                    swipePhotoCapture = (currentPhotoIndex, currentPhotoCount)
                }
            }
            .onEnded { value in
                let capture = swipePhotoCapture
                swipePhotoCapture = nil
                // 「我的」页内有横滚 tab 行，不抢它的横滑；其余分类可横滑切。
                guard override == nil, model.channel.kind != .mine else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                guard abs(dx) > 72, abs(dx) > abs(dy) * 1.6 else { return }
                // 顶栏/筛选行、底部进度条热区的横滑归它们自己，不切分类。
                guard value.startLocation.y > 120,
                      value.startLocation.y < layout.height - 100 else { return }
                let forward = dx < 0 // 左滑进下一个分类
                if let capture, capture.count > 1 {
                    if forward, capture.index < capture.count - 1 { return }
                    if !forward, capture.index > 0 { return }
                }
                let channels = DouyinChannel.all
                guard let at = channels.firstIndex(where: { $0.id == model.channel.id })
                else { return }
                let next = at + (forward ? 1 : -1)
                guard channels.indices.contains(next) else { return }
                DS.tick()
                saveChannelPosition()
                model.selectChannel(channels[next])
            }
    }

    private func openOverride(items: [CoreMediaCard], startAt card: CoreMediaCard, title: String) {
        let usable = items.filter { !$0.id.hasPrefix("user:") && !$0.isLiveCard }
        guard !usable.isEmpty else { return }
        saveChannelPosition()
        override = Override(items: usable, title: title)
        index = usable.firstIndex(where: { $0.id == card.id }) ?? 0
        scrollID = usable[index].id
        syncPlayback()
    }

    private func closeOverride() {
        reportCurrentHistory()
        override = nil
        pool.pauseAll()
        // 回到分类时恢复离开时的位置/当前视频，不回顶、不拆池重拉。
        restoreChannelPosition()
        syncPlayback()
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

    @State private var toastToken = 0

    private func flash(_ text: String) {
        toastToken += 1
        let token = toastToken
        withAnimation(.easeOut(duration: 0.18)) { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            guard toastToken == token else { return } // 旧定时器不清新 toast
            withAnimation(.easeIn(duration: 0.2)) { toast = nil }
        }
    }

    /// 链式 sheet：先关当前、等退场后再开下一个，同 tick 关开会被系统吞掉。
    private func presentAfterDismiss(_ action: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.38, execute: action)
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
        .searchBarWidth()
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
                        chipSection(title: "最近搜索", words: recent, onClear: {
                            Task { await clearRecent() }
                        })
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

    private func chipSection(title: String, words: [String],
                             onClear: (() -> Void)? = nil) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.stv(13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                Spacer(minLength: 0)
                if let onClear {
                    Button {
                        DS.tick()
                        onClear()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "trash")
                                .font(.stv(10, weight: .semibold))
                            Text("清空")
                                .font(.stv(12, weight: .medium))
                        }
                        .foregroundStyle(.white.opacity(0.55))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空最近搜索")
                }
            }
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
                            DouyinRemoteImage(rawURL: user.cover, contentMode: .fill,
                                              maxPixelSize: CoverPixels.thumb) {
                                Circle().fill(Color(white: 0.2))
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
                    LazyVGrid(columns: layout.posterGridItems(spacing: 10), spacing: 14) {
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

    /// 清空最近搜索（内核 DELETE /search/recent，此前前端没接）：
    /// 内核确认后才清本地列表，失败保留并显形，不假装清掉。
    private func clearRecent() async {
        do {
            try await CoreModeClient.shared.deleteRecentSearch()
            recent = []
        } catch {
            if !error.isStaleAccount {
                failed = "清空最近搜索失败：\(error.localizedDescription)"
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
            if error.isStaleAccount { return }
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
        ChipFlowLayout {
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


/// 网格频道滚动位置恢复：iOS 17+ 用 scrollPosition(id:) 按卡片 id 定位，
/// 切分类回来停在离开处；iOS 16 无此 API，网格回顶（全屏流位置照常恢复）。
private struct GridScrollRestore: ViewModifier {
    @Binding var position: String?

    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.scrollPosition(id: $position, anchor: .top)
        } else {
            content
        }
    }
}
