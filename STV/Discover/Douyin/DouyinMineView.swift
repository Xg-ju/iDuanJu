import SwiftUI

/// 抖音「我的」频道（阶段 B）：内核 `mine` 频道的 filter tab——
/// 关注的人（用户卡）/ 喜欢 / 收藏 / 合集 / 稍后再看 / 公开作品 / 我的作品。
/// tab 列表优先用内核 feed 返回的 filters（dyMineFilter），拿不到时用同构兜底，
/// 内核增删分组时 UI 自动跟随。喜欢/收藏等视频网格点入全屏流并定位到该条；
/// 关注的人点入作者页，正在直播的另给「直播中」入口进直播间；
/// 合集点入先拉 `mix:{id}` 伪频道再进流。
struct DouyinMineView: View {
    let mode: String
    let bottomPad: CGFloat
    var topPad: CGFloat = 64
    /// 登录/切换账号回来后递增，触发重拉。
    var reloadToken: Int = 0
    @ObservedObject var authStore: DouyinAuthStore
    var onPickVideo: (CoreMediaCard, [CoreMediaCard]) -> Void
    var onPickAuthor: (CoreMediaCard) -> Void
    var onPickLive: (CoreMediaCard) -> Void
    var onLogin: () -> Void
    var onAccounts: () -> Void

    @State private var tabs: [CoreFilterOption] = DouyinMineView.fallbackTabs
    @State private var selectedTab = ""
    @State private var items: [CoreMediaCard] = []
    @State private var cursor = ""
    @State private var hasMore = true
    @State private var loading = true
    @State private var loadingMore = false
    @State private var failure: Failure?
    @State private var openingMixId: String?
    @State private var generation = 0
    /// 合集打开失败单独显形（横幅），不占用 failure、不堵分页。
    @State private var mixFailure: String?
    @State private var loadMoreFailure: String?
    /// 各 tab 内容缓存：切回已看过的 tab 即显，不空白不延迟重拉。
    /// key 含账号（代次+账号 id，见 cacheKey）：旧账号的缓存永远读不到，
    /// 切账号时整表失效——常驻层不销毁也不能串数据。
    @State private var tabCache: [String: TabCache] = [:]
    /// 账号代次观察：任何入口（账号页/登录页/「我的」页/伴侣同步）切账号
    /// 都能让常驻的本页失效重拉，不只靠父级 reloadToken。
    @ObservedObject private var accountSession = CoreAccountSession.shared
    /// 上次已知的当前账号 id：已知 id 变成另一个已知 id 时同样失效
    /// （代次没变但账号变了的兜底，如内核侧自动切换后刷新到新 id）。
    @State private var lastKnownAccountId: String?
    /// 同账号同 tab 的 reset 加载合并：代次观察与 reloadToken 可能同轮触发，
    /// 只发一份请求，后到的一次不把先到的作废。
    @State private var inFlightResetKey: String?

    private struct TabCache {
        var items: [CoreMediaCard]
        var cursor: String
        var hasMore: Bool
    }
    @Environment(\.layoutMetrics) private var layout

    /// 与内核 dyMineFilter 同构的兜底（内核 filters 回来后覆盖）。
    private static let fallbackTabs: [CoreFilterOption] = [
        CoreFilterOption(value: "", label: "关注的人"),
        CoreFilterOption(value: "likes", label: "喜欢"),
        CoreFilterOption(value: "collect", label: "收藏"),
        CoreFilterOption(value: "mix", label: "合集"),
        CoreFilterOption(value: "watch_later", label: "稍后再看"),
        CoreFilterOption(value: "public_posts", label: "公开作品"),
        CoreFilterOption(value: "posts", label: "我的作品")
    ]

    private struct Failure {
        var message: String
        var needLogin: Bool
        var needVerify: Bool
    }

    private var isFollowingTab: Bool { selectedTab.isEmpty || selectedTab == "following" }
    private var isMixTab: Bool { selectedTab == "mix" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if case .expired = authStore.health {
                    expiredBanner
                }
                tabBar
                if let mixFailure {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.stv(12, weight: .semibold))
                        Text(mixFailure)
                            .font(.stv(12.5, weight: .medium))
                            .lineLimit(2)
                        Spacer(minLength: 0)
                        Button {
                            self.mixFailure = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("关闭提示")
                    }
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 13)
                    .padding(.vertical, 10)
                    .background(Color(red: 1.0, green: 0.23, blue: 0.36).opacity(0.82),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, 16)
                }
                content
            }
            .padding(.top, topPad)
            .padding(.bottom, bottomPad)
        }
        .scrollIndicators(.hidden)
        .refreshable { await load(reset: true) }
        .task {
            lastKnownAccountId = authStore.activeAccount?.id
            await load(reset: true)
        }
        .onChange(of: reloadToken) { _ in
            invalidateForAccountChange()
        }
        .onChange(of: accountSession.generation(for: mode)) { _ in
            invalidateForAccountChange()
        }
        .onChange(of: authStore.activeAccount?.id) { newId in
            defer { if let newId { lastKnownAccountId = newId } }
            guard let newId, let oldId = lastKnownAccountId, newId != oldId else { return }
            invalidateForAccountChange()
        }
        .accessibilityIdentifier("douyin.mine")
    }

    // MARK: 头部（当前账号 + 账号管理入口）

    private var header: some View {
        HStack(spacing: 12) {
            DouyinRemoteImage(rawURL: authStore.activeAccount?.avatar, contentMode: .fill,
                              maxPixelSize: CoverPixels.thumb) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.stv(40))
                    .foregroundStyle(.white.opacity(0.45))
            }
            .frame(width: 52, height: 52)
            .clipShape(Circle())
            .overlay(Circle().stroke(.white.opacity(0.2), lineWidth: 0.7))

            VStack(alignment: .leading, spacing: 3) {
                Text(headerTitle)
                    .font(.stv(17, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(headerSubtitle)
                    .font(.stv(12))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Button {
                DS.tick()
                onAccounts()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "person.2")
                        .font(.stv(12, weight: .semibold))
                    Text("账号")
                        .font(.stv(13, weight: .semibold))
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
                .frame(height: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("douyin.mine.accounts")
        }
        .padding(.horizontal, 16)
    }

    private var headerTitle: String {
        switch authStore.health {
        case .signedIn(let account, _), .expired(let account):
            return account
        case .signedOut(let saved):
            return saved > 0 ? "未启用登录" : "未登录"
        case .needsVerify:
            return authStore.activeAccount?.displayName ?? "抖音账号"
        case .unknown:
            return "我的"
        case .kernelUnavailable:
            return "抖音内核不可用"
        }
    }

    private var headerSubtitle: String {
        switch authStore.health {
        case .signedIn(_, let verified):
            return verified ? "登录有效 · 喜欢/收藏/关注都在这里" : "本地已登录 · 点「账号」可检测是否还有效"
        case .expired:
            return "登录已失效，请重新登录"
        case .signedOut(let saved):
            return saved > 0 ? "本机保存了 \(saved) 个账号，点「账号」切换" : "登录后查看喜欢、收藏与关注"
        case .needsVerify:
            return "抖音要求完成验证后才能继续"
        case .unknown:
            return "正在确认登录状态…"
        case .kernelUnavailable(let message):
            return message
        }
    }

    private var expiredBanner: some View {
        Button {
            DS.tick()
            onLogin()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "person.crop.circle.badge.exclamationmark")
                    .font(.stv(13, weight: .semibold))
                Text("登录已失效（Cookie 被抖音作废）· 重新登录")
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
        .padding(.horizontal, 16)
    }

    // MARK: 分组 tab

    private var tabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(tabs, id: \.value) { tab in
                    let active = selectedTab == tab.value
                    Button {
                        guard tab.value != selectedTab else { return }
                        DS.tick()
                        // 先存当前 tab，再恢复目标 tab 缓存即显；无缓存才清列表转圈，
                        // 不把旧 tab 内容顶在新 tab 标题下，也不空白干等。
                        tabCache[cacheKey(selectedTab)] = TabCache(items: items, cursor: cursor, hasMore: hasMore)
                        // 作废旧 tab 在途加载：回来时不许把旧 tab 数据写进新 tab/新缓存键。
                        generation += 1
                        loadingMore = false
                        selectedTab = tab.value
                        failure = nil
                        loadMoreFailure = nil
                        if let cached = tabCache[cacheKey(tab.value)], !cached.items.isEmpty {
                            items = cached.items
                            cursor = cached.cursor
                            hasMore = cached.hasMore
                            loading = false
                        } else {
                            items = []
                            loading = true
                            Task { await load(reset: true) }
                        }
                    } label: {
                        Text(tab.label)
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
            .padding(.horizontal, 16)
        }
    }

    // MARK: 内容

    @ViewBuilder
    private var content: some View {
        if let failure, items.isEmpty {
            failureView(failure)
        } else if loading, items.isEmpty {
            ProgressView()
                .tint(.white)
                .frame(maxWidth: .infinity)
                .padding(.top, 48)
        } else if items.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: emptySymbol)
                    .font(.stv(30, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
                Text(emptyTitle)
                    .font(.stv(14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Text("下拉可以刷新。")
                    .font(.stv(12))
                    .foregroundStyle(.white.opacity(0.55))
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 48)
        } else if isFollowingTab {
            followingList
        } else {
            videoGrid
        }
    }

    private var emptySymbol: String {
        switch selectedTab {
        case "", "following": return "person.2"
        case "likes": return "heart"
        case "collect": return "bookmark"
        case "mix": return "square.stack.3d.up"
        case "watch_later": return "clock"
        default: return "film.stack"
        }
    }

    private var emptyTitle: String {
        let label = tabs.first(where: { $0.value == selectedTab })?.label ?? "这里"
        return "「\(label)」暂时没有内容"
    }

    private func failureView(_ failure: Failure) -> some View {
        VStack(spacing: 12) {
            Image(systemName: failure.needLogin
                  ? "person.crop.circle.badge.exclamationmark"
                  : "wifi.exclamationmark")
                .font(.stv(32, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
            Text(failure.needVerify ? "抖音要求先完成验证"
                 : failure.needLogin ? "登录后查看我的" : "加载失败")
                .font(.stv(16, weight: .semibold))
                .foregroundStyle(.white)
            Text(failure.message)
                .font(.stv(12.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 44)
            HStack(spacing: 10) {
                if failure.needLogin {
                    Button {
                        DS.tick()
                        onLogin()
                    } label: {
                        Text("去登录")
                            .font(.stv(14, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                            .background(.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    Button {
                        DS.tick()
                        onAccounts()
                    } label: {
                        Text("切换账号")
                            .font(.stv(14, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().stroke(.white.opacity(0.15), lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        DS.tick()
                        Task { await load(reset: true) }
                    } label: {
                        Text("重新加载")
                            .font(.stv(14, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                            .background(.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 48)
    }

    /// 关注的人：用户卡列表（id=user:{secUID}），直播中的带入口。
    private var followingList: some View {
        LazyVStack(spacing: 4) {
            ForEach(items, id: \.id) { card in
                HStack(spacing: 12) {
                    Button {
                        DS.tick()
                        onPickAuthor(card)
                    } label: {
                        HStack(spacing: 12) {
                            DouyinRemoteImage(rawURL: card.cover, contentMode: .fill,
                                              maxPixelSize: CoverPixels.thumb) {
                                Circle().fill(Color(white: 0.2))
                            }
                            .frame(width: 48, height: 48)
                            .clipShape(Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(card.title ?? card.author ?? "抖音创作者")
                                    .font(.stv(14.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                if let subtitle = card.subtitle, !subtitle.isEmpty {
                                    Text(subtitle)
                                        .font(.stv(12))
                                        .foregroundStyle(.white.opacity(0.55))
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if let liveId = card.extra?["liveId"]?.stringValue, !liveId.isEmpty {
                        Button {
                            DS.tick()
                            onPickLive(CoreMediaCard(
                                source: mode, id: liveId,
                                title: "\(card.title ?? card.author ?? "主播")的直播",
                                author: card.title ?? card.author,
                                authorId: card.authorId,
                                cover: card.cover,
                                badge: "直播中", isLive: true
                            ))
                        } label: {
                            Text("直播中")
                                .font(.stv(11.5, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .frame(height: 28)
                                .background(Color(red: 1.0, green: 0.23, blue: 0.36),
                                            in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .onAppear {
                    if card.id == items.suffix(8).first?.id { loadMore() }
                }
            }
            loadMoreFooter
        }
    }

    /// 喜欢/收藏/合集/稍后再看/作品：视频网格，点入全屏流定位。
    private var videoGrid: some View {
        VStack(spacing: 12) {
            LazyVGrid(columns: layout.posterGridItems(spacing: 10), spacing: 14) {
                ForEach(items, id: \.id) { card in
                    Button {
                        DS.tick()
                        pick(card)
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            DouyinGridCard(card: card, showsAuthor: !isMixTab)
                            if openingMixId == card.id {
                                ProgressView()
                                    .tint(.white)
                                    .padding(8)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .onAppear {
                        if card.id == items.suffix(8).first?.id { loadMore() }
                    }
                }
            }
            .padding(.horizontal, layout.pagePadding)
            loadMoreFooter
        }
    }

    @ViewBuilder
    private var loadMoreFooter: some View {
        if loadingMore {
            ProgressView().tint(.white).padding(.vertical, 10)
        } else if let loadMoreFailure {
            VStack(spacing: 8) {
                Text("加载更多失败：\(loadMoreFailure)")
                    .font(.stv(12.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                Button {
                    DS.tick()
                    self.loadMoreFailure = nil
                    loadMore()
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

    private func pick(_ card: CoreMediaCard) {
        if card.isLiveCard {
            onPickLive(card)
            return
        }
        if card.id.hasPrefix("mix:") {
            openMix(card)
            return
        }
        // 进流定位：整组列表带进去，父级 override 定位到这一条，上下滑继续看同组。
        onPickVideo(card, items.filter { !$0.id.hasPrefix("user:") && !$0.id.hasPrefix("mix:") })
    }

    /// 合集卡先拉 `mix:{id}` 伪频道拿到分集，再进流从第一集播。
    private func openMix(_ card: CoreMediaCard) {
        guard openingMixId == nil else { return }
        openingMixId = card.id
        Task {
            defer { openingMixId = nil }
            do {
                let page = try await CoreModeClient.shared.feed(
                    mode, channel: card.id, cursor: "", photos: true)
                let episodes = (page.items ?? []).filter { !$0.id.hasPrefix("user:") }
                if let first = episodes.first {
                    authStore.noteSuccess()
                    onPickVideo(first, episodes)
                } else {
                    mixFailure = "这个合集暂时没有可播放的作品。"
                }
            } catch {
                if error.isStaleAccount { return }
                authStore.note(error: error)
                // 合集失败显形为横幅，不写 failure（旧版既看不见又堵死分页）。
                mixFailure = "合集打开失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: 加载

    private func loadMore() {
        guard hasMore, !loading, !loadingMore else { return }
        Task { await load(reset: false) }
    }

    /// 当前账号的缓存标识：模式 + 账号代次 + 账号 id（id 未知时靠代次区分）。
    private var accountKey: String {
        accountSession.accountKey(mode: mode, accountId: authStore.activeAccount?.id)
    }

    private func cacheKey(_ tab: String) -> String { "\(accountKey)|\(tab)" }

    /// 切账号失效：缓存整表清掉、旧列表立刻下屏，再按新账号重拉当前 tab。
    /// 旧账号在途请求回来时会被传输层代次守卫 + 本地 generation 双重丢弃。
    private func invalidateForAccountChange() {
        tabCache = [:]
        mixFailure = nil
        failure = nil
        loadMoreFailure = nil
        items = []
        cursor = ""
        hasMore = true
        loading = true
        openingMixId = nil
        Task { await load(reset: true) }
    }

    private func load(reset: Bool) async {
        let resetKey = reset ? cacheKey(selectedTab) : nil
        if let resetKey {
            // 同账号同 tab 已有 reset 在途：合并，不重复发请求也不作废先到的一份。
            guard inFlightResetKey != resetKey else { return }
            inFlightResetKey = resetKey
        }
        generation += 1
        let gen = generation
        let accountGen = accountSession.generation(for: mode)
        if reset {
            cursor = ""
            hasMore = true
            loading = true
            failure = nil
            loadMoreFailure = nil
        } else {
            guard hasMore, !loadingMore else { return }
            loadingMore = true
            loadMoreFailure = nil
        }
        defer {
            if let resetKey, inFlightResetKey == resetKey {
                inFlightResetKey = nil
            }
            if gen == generation {
                loading = false
                loadingMore = false
            }
        }
        do {
            // filter 串与内核 FeedQuery.Filter 对齐：tab=<分组>，空分组即关注的人。
            let filter = selectedTab.isEmpty ? "" : "tab=\(selectedTab)"
            let page = try await CoreModeClient.shared.feed(
                mode, channel: "mine", cursor: reset ? "" : cursor,
                filter: filter, photos: true)
            guard gen == generation,
                  accountGen == accountSession.generation(for: mode) else { return }
            if let group = page.filters?.first(where: { $0.key == "tab" }),
               let options = group.options, !options.isEmpty {
                tabs = options
            }
            let fresh = page.items ?? []
            if reset {
                items = fresh
            } else {
                let known = Set(items.map(\.id))
                items += fresh.filter { !known.contains($0.id) }
            }
            cursor = page.nextCursor ?? ""
            hasMore = (page.hasMore ?? !cursor.isEmpty) && !fresh.isEmpty
            failure = nil
            loadMoreFailure = nil
            // 写入时用当前账号 key：加载期间账号 id 刚解析出来也落到正确的键上。
            tabCache[cacheKey(selectedTab)] = TabCache(items: items, cursor: cursor, hasMore: hasMore)
            authStore.noteSuccess()
        } catch {
            guard gen == generation, !error.isStaleAccount,
                  accountGen == accountSession.generation(for: mode) else { return }
            authStore.note(error: error)
            if reset || items.isEmpty {
                failure = makeFailure(error)
                items = reset ? [] : items
                hasMore = false
            } else {
                loadMoreFailure = error.localizedDescription // 保留游标可重试
            }
        }
    }

    private func makeFailure(_ error: Error) -> Failure {
        if error is CoreRuntimeError {
            return Failure(
                message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription,
                needLogin: false, needVerify: false)
        }
        let api = error as? CoreAPIError
        return Failure(
            message: error.localizedDescription,
            needLogin: api?.isNeedLogin ?? false,
            needVerify: api?.isNeedVerify ?? false)
    }
}
