import Foundation

/// 通用模式浏览器的状态：频道（内核 channels 全量，含 mine/live/short_feed，
/// 全量保留，不再过滤）+ feed 返回的 filters 筛选组 +
/// items 网格 / shelves 分区 + 游标分页 + 平台内搜索。
///
/// 无内核优雅降级：`coreState` 区分未内置/启动失败/可用，页面据此显示
/// 降级卡而不是白屏；频道条用规格里的兜底频道先撑起来。
@MainActor
final class ModeBrowserModel: ObservableObject {
    enum CoreState: Equatable {
        case checking
        case ready
        case notLinked
        case failed(String)
    }

    let platform: DiscoverPlatform
    let spec: ModeSpec

    @Published private(set) var coreState: CoreState = .checking
    @Published private(set) var channels: [CoreChannelTab]
    @Published var channelId: String
    @Published private(set) var filters: [CoreFilterGroup] = []
    /// 当前筛选选择：filterGroup.key → option.value。编码成内核的
    /// `filter=k=v&k2=v2`（url.Values，server.go feed handler）。
    @Published private(set) var filterSelection: [String: String] = [:]
    @Published private(set) var items: [CoreMediaCard] = []
    @Published private(set) var shelves: [CoreShelf] = []
    @Published private(set) var hero: CoreMediaCard?
    /// 搜索结果按内核分区保留（label/kind 不拍平，照上游 Search 的分区呈现）；
    /// 非搜索态为空。`items` 仍是全量合并，供空态/分页判断。
    @Published private(set) var searchSections: [CoreSearchSection] = []
    /// 首屏 items 条数：Top 10 只在首屏扣掉 hero 后仍剩 >10 时出现，
    /// 且只排首屏（上游 appendTop10），翻页不重排。
    @Published private(set) var firstPageCount = 0
    /// 分页状态机（收敛批6 CursorPager）：generation/cursor/去重/重复页续拉/
    /// 分页失败保留 cursor 统一在这里，feed 与 search 共用一份（同一时刻只一种）。
    @Published private(set) var pager = CursorPager()
    var loading: Bool { pager.isLoadingFirst }
    var loadingMore: Bool { pager.isLoadingMore }
    var hasMore: Bool { pager.hasMore }
    var loadMoreFailure: String? { pager.loadMoreFailure }
    @Published private(set) var error: Error?
    /// 内核明确要求登录（need_login）：页面显示登录引导而不是普通错误。
    @Published private(set) var needsLogin = false
    @Published private(set) var auth: CoreAuthState?
    /// 本地已确认的收藏状态（interact 返回后回填，长按菜单文案用）。
    @Published private(set) var collectedIds: Set<String> = []
    /// 收藏请求进行中的卡片 id：按钮禁用 + 模型层连点守卫共用一份。
    @Published private(set) var collectBusyIds: Set<String> = []
    /// 当前收藏种子所属账号标识（见 `accountKey`）；切账号时整份换种子，不串号。
    private var collectedAccountKey = "guest"
    @Published var toast: String?

    private var bootstrapped = false
    /// 搜索词（nil = 频道浏览）。由页面把 PlatformSearchModel.term 同步进来。
    private(set) var searchTerm: String?

    init(platform: DiscoverPlatform, spec: ModeSpec) {
        self.platform = platform
        self.spec = spec
        self.channels = spec.fallbackChannels
        self.channelId = spec.defaultChannel
        self.filterSelection = spec.defaultFilters[spec.defaultChannel] ?? [:]
        // Seed from the last known state so cards show 已收藏/已追剧 on entry,
        // not only after toggling in this session. Feed data re-seeds below.
        // 登录态还没回来，先按 guest 桶种；refreshAuth 拿到账号后整份换成该账号的。
        self.collectedIds = Self.loadCollectedIds(mode: spec.mode, accountKey: collectedAccountKey)
    }

    /// 收藏种子 key 必须含账号：此前只按 mode 存，A 账号收藏的卡切到 B 账号
    /// （或退出登录）仍显示已收藏。未登录/免登录（红果本机追剧）归 guest 桶。
    private var accountKey: String {
        guard let auth, auth.signedIn == true else { return "guest" }
        let name = (auth.account ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // 已登录但内核没给账号名：单独一桶，也不能和 guest/具名账号混。
        return name.isEmpty ? "signed-in" : "account:\(name)"
    }

    private static func collectedDefaultsKey(mode: String, accountKey: String) -> String {
        "stv.mode.collected.\(mode).\(accountKey)"
    }

    private static func loadCollectedIds(mode: String, accountKey: String) -> Set<String> {
        let defaults = UserDefaults.standard
        let key = collectedDefaultsKey(mode: mode, accountKey: accountKey)
        if let saved = defaults.stringArray(forKey: key) { return Set(saved) }
        // 旧版无账号 key：只迁进 guest 桶（红果免登录追剧即 guest），
        // 绝不迁给某个登录账号——那正是串号来源；登录账号靠 feed 重新种。
        let legacyKey = "stv.mode.collected.\(mode)"
        guard accountKey == "guest", let legacy = defaults.stringArray(forKey: legacyKey) else { return [] }
        defaults.set(legacy, forKey: key)
        defaults.removeObject(forKey: legacyKey)
        return Set(legacy)
    }

    private func persistCollectedIds() {
        UserDefaults.standard.set(Array(collectedIds).sorted(),
                                  forKey: Self.collectedDefaultsKey(mode: spec.mode, accountKey: collectedAccountKey))
    }

    /// 登录态变化后把种子换成当前账号的那份（整份替换，不合并上一账号的）。
    /// 例外：免登录平台从 guest 登录进来时做双向合并——本机 guest 收藏
    /// 并入账号种子并一次性上推云端（见 mergeGuestCollections），
    /// 云端收藏则由内核 track/mine 频道与 feed 种子带回本机。
    private func syncCollectedAccount() {
        let key = accountKey
        guard key != collectedAccountKey else { return }
        let wasGuest = collectedAccountKey == "guest"
        collectedAccountKey = key
        collectedIds = Self.loadCollectedIds(mode: spec.mode, accountKey: key)
        if wasGuest, key != "guest", spec.loginOptional {
            Task { await mergeGuestCollections(into: key) }
        }
    }

    /// 双向同步的本地→云端一半：guest 期收藏（红果本机追剧 / 人人本地
    /// 收藏）合并进账号种子，并逐个 interact collect 上推（登录态下内核
    /// 写云端：红果 SetCloudFavorite、人人 SetFavorite；已在云端的重复
    /// 上推幂等）。每个账号只合并一次（标记持久化），避免之后在其他
    /// 设备取消的收藏被本机旧 guest 种子反复复活；上推失败的 id 不写
    /// 标记，下次登录重试。合并后 guest 桶同步为并集，退出登录仍可用。
    private func mergeGuestCollections(into accountKey: String) async {
        let guestIds = Self.loadCollectedIds(mode: spec.mode, accountKey: "guest")
        guard !guestIds.isEmpty else { return }
        let mergedKey = "stv.mode.collectedMerged.\(spec.mode).\(accountKey)"
        let defaults = UserDefaults.standard
        let alreadyMerged = Set(defaults.stringArray(forKey: mergedKey) ?? [])
        let pending = guestIds.subtracting(alreadyMerged)
        // 先并种子：即使上推失败，本机也立刻显示已收藏（不丢记录）。
        if collectedAccountKey == accountKey {
            collectedIds.formUnion(guestIds)
            persistCollectedIds()
        }
        defaults.set(Array(guestIds.union(collectedIds)).sorted(),
                     forKey: Self.collectedDefaultsKey(mode: spec.mode, accountKey: "guest"))
        guard !pending.isEmpty else { return }
        var pushed = alreadyMerged
        for id in pending.sorted() {
            // 合并途中切了账号/退出：停推，剩余下次登录再合并。
            guard collectedAccountKey == accountKey, signedIn else { break }
            do {
                _ = try await CoreModeClient.shared.interact(
                    mode: spec.mode, id: id, authorId: "",
                    action: "collect", on: true)
                pushed.insert(id)
            } catch {
                if error.isStaleAccount { break }
                // 单个失败（下架/网络）不挡其余；失败 id 不标记，下次重试。
            }
        }
        defaults.set(Array(pushed).sorted(), forKey: mergedKey)
        if pushed.count > alreadyMerged.count {
            toast = "已把本机\(spec.collectLabel)同步到\(platform.name)账号"
        }
    }

    /// Merge kernel-reported collect state from a batch of cards. Cards in
    /// the collect channel / collect shelves are collected by definition.
    private func seedCollected(from cards: [CoreMediaCard], assumeCollected: Bool = false) {
        var changed = false
        for card in cards {
            if assumeCollected || card.seededCollected == true {
                if collectedIds.insert(card.id).inserted { changed = true }
            } else if card.seededCollected == false, collectedIds.contains(card.id) {
                // Kernel explicitly says not collected: trust it over local seed.
                collectedIds.remove(card.id)
                changed = true
            }
        }
        if changed { persistCollectedIds() }
    }

    var signedIn: Bool { auth?.signedIn ?? false }
    var isEmpty: Bool { items.isEmpty && shelves.allSatisfy { ($0.items ?? []).isEmpty } && hero == nil }

    // MARK: 生命周期

    func bootstrap() async {
        guard !bootstrapped else { return }
        await runBootstrap()
    }

    /// 启动失败后的真重试（收敛批6 修假重试：此前 bootstrapped 已置位，
    /// 再 bootstrap 直接 return，失败卡没有任何能恢复的入口）。
    func retryBootstrap() async {
        guard coreState != .ready else { return }
        bootstrapped = false
        coreState = .checking
        await runBootstrap()
    }

    private func runBootstrap() async {
        bootstrapped = true
        guard MyDouyinCoreBuiltin.isLinked else {
            coreState = .notLinked
            return
        }
        do {
            _ = try await MyDouyinCoreRuntime.shared.info()
            coreState = .ready
        } catch {
            coreState = .failed(userMessage(error))
            return
        }
        await refreshAuth()
        if let live = try? await CoreModeClient.shared.channels(spec.mode), !live.isEmpty {
            // 内核频道全量保留；落地频道若不在内核列表里（旧内核），回落到第一个网格频道。
            channels = live
            if !live.contains(where: { $0.id == channelId }) {
                channelId = live.first(where: { ($0.kind ?? "grid") == "grid" })?.id ?? live[0].id
            }
            CoreChannelCache.shared.store(spec.mode, channels: live)
        }
        reload()
    }

    func refreshAuth() async {
        guard coreState == .ready || coreState == .checking else { return }
        if let state = try? await CoreModeClient.shared.authState(spec.mode) {
            auth = state
            syncCollectedAccount()
        }
    }

    /// 登录/切账号后：刷新登录态并重拉当前频道（动态/我的/追剧内容随账号变）。
    /// 此前启动失败时也走这里恢复（装插件/登录回来不再卡在失败卡）。
    func authChanged() async {
        if isFailed {
            await retryBootstrap()
            return
        }
        await refreshAuth()
        if coreState == .ready { reload() }
    }

    private var isFailed: Bool {
        if case .failed = coreState { return true }
        return false
    }

    // MARK: 频道 / 筛选 / 搜索

    func selectChannel(_ id: String) {
        guard id != channelId || searchTerm != nil else { return }
        channelId = id
        searchTerm = nil
        filterSelection = spec.defaultFilters[id] ?? [:]
        filters = []
        reload()
    }

    func selectFilter(group: CoreFilterGroup, value: String) {
        guard filterSelection[group.key] != value else { return }
        filterSelection[group.key] = value
        reload(keepFilters: true)
    }

    func setSearchTerm(_ term: String?) {
        let trimmed = term?.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = (trimmed?.isEmpty == false) ? trimmed : nil
        guard next != searchTerm else { return }
        searchTerm = next
        if next != nil { filters = [] }
        reload()
    }

    func reload(keepFilters: Bool = false) {
        guard coreState == .ready else { return }
        let gen = pager.reset()
        items = []
        shelves = []
        hero = nil
        searchSections = []
        firstPageCount = 0
        error = nil
        needsLogin = false
        // 切频道/搜索时筛选组由新 feed 决定（调用方已清）；同频道内改筛选
        // keepFilters=true，保留 chip 行不闪烁。
        _ = keepFilters
        Task { await fetchFirst(generation: gen) }
    }

    /// 下拉刷新：失败态先真重试启动；就绪态重拉首屏并等它结束
    /// （.refreshable 等待首屏，菊花跟着真实请求走）。
    func reloadAndWait() async {
        if isFailed {
            await retryBootstrap()
        }
        guard coreState == .ready else { return }
        await refreshAuth()
        reload()
        await waitUntilIdle()
    }

    private func waitUntilIdle() async {
        for _ in 0..<150 {
            if !pager.isLoadingFirst && !pager.isLoadingMore { return }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    func loadMore() {
        guard coreState == .ready, let start = pager.beginLoadMore() else { return }
        Task { await fetchMore(generation: start.generation, cursor: start.cursor) }
    }

    /// 分页失败 footer 重试：保留 cursor 原地续拉，不重拉首屏。
    func retryLoadMore() {
        guard coreState == .ready, let start = pager.beginRetryLoadMore() else { return }
        Task { await fetchMore(generation: start.generation, cursor: start.cursor) }
    }

    // MARK: 取数

    private var filterQuery: String {
        filterSelection
            .filter { !$0.value.isEmpty }
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\(Self.queryEscaped($0.value))" }
            .joined(separator: "&")
    }

    private func fetchFirst(generation gen: Int) async {
        var cursor = ""
        var replacing = true
        while true {
            do {
                if let term = searchTerm {
                    let sections = try await CoreModeClient.shared.searchSections(
                        spec.mode, keyword: term, cursor: cursor)
                    guard gen == pager.generation else { return }
                    let outcome = applySearch(sections, append: !replacing, generation: gen)
                    if outcome == .continueLoading { cursor = pager.cursor; replacing = false; continue }
                    return
                } else {
                    let page = try await CoreModeClient.shared.feed(
                        spec.mode, channel: channelId, cursor: cursor, filter: filterQuery)
                    guard gen == pager.generation else { return }
                    let outcome = applyFeed(page, append: !replacing, generation: gen)
                    if outcome == .continueLoading { cursor = pager.cursor; replacing = false; continue }
                    return
                }
            } catch {
                guard gen == pager.generation else { return }
                _ = pager.fail(error, generation: gen, replacing: replacing)
                // 旧账号在途失败不写新账号的错误态（切账号后 authChanged 会重拉）。
                if replacing, !error.isStaleAccount { applyError(error) }
                return
            }
        }
    }

    private func fetchMore(generation gen: Int, cursor startCursor: String) async {
        var cursor = startCursor
        while true {
            do {
                if let term = searchTerm {
                    let sections = try await CoreModeClient.shared.searchSections(
                        spec.mode, keyword: term, cursor: cursor)
                    guard gen == pager.generation else { return }
                    let outcome = applySearch(sections, append: true, generation: gen)
                    if outcome == .continueLoading { cursor = pager.cursor; continue }
                    return
                } else {
                    let page = try await CoreModeClient.shared.feed(
                        spec.mode, channel: channelId, cursor: cursor, filter: filterQuery)
                    guard gen == pager.generation else { return }
                    let outcome = applyFeed(page, append: true, generation: gen)
                    if outcome == .continueLoading { cursor = pager.cursor; continue }
                    return
                }
            } catch {
                guard gen == pager.generation, !error.isStaleAccount else {
                    _ = pager.fail(error, generation: gen, replacing: false)
                    return
                }
                // 翻页失败不清空已加载内容，footer 重试保留 cursor。
                _ = pager.fail(error, generation: gen, replacing: false)
                return
            }
        }
    }

    private func applyFeed(_ page: CoreFeedPage, append: Bool, generation gen: Int) -> CursorPager.Outcome {
        error = nil
        needsLogin = false
        if !append {
            hero = page.hero
            shelves = (page.shelves ?? []).filter { !($0.items ?? []).isEmpty }
            // 筛选组以最新一页为准；已选值不在新组里时清掉，避免带着失效筛选翻页。
            if let groups = page.filters, !groups.isEmpty {
                filters = groups
                // 已选值不在新组选项里（如榜单切了内容分类、旧 board 失效）就清掉。
                filterSelection = filterSelection.filter { key, value in
                    guard let group = groups.first(where: { $0.key == key }) else { return false }
                    let options = group.options ?? []
                    return options.isEmpty || options.contains { $0.value == value }
                }
            } else if filterSelection.isEmpty {
                filters = page.filters ?? []
            }
        }
        let incoming = page.items ?? []
        // 红果「追剧」channel items are collected by definition; shelves
        // named 收藏/追剧 likewise. Everything else seeds from card state.
        seedCollected(from: incoming, assumeCollected: channelId == "track")
        if !append {
            if let hero { seedCollected(from: [hero]) }
            for shelf in shelves {
                let title = shelf.title ?? ""
                seedCollected(from: shelf.items ?? [],
                              assumeCollected: title.contains("收藏") || title.contains("追剧"))
            }
        }
        let outcome = pager.apply(ids: incoming.map(\.id),
                                  nextCursor: page.nextCursor,
                                  pageHasMore: (page.hasMore ?? false) && !incoming.isEmpty,
                                  generation: gen, replacing: !append)
        if case .applied(let fresh) = outcome {
            let freshSet = Set(fresh)
            let freshCards = Self.deduped(incoming.filter { freshSet.contains($0.id) })
            items = append ? items + freshCards : freshCards
            if !append { firstPageCount = items.count }
        }
        return outcome
    }

    private func applySearch(_ sections: [CoreSearchSection], append: Bool, generation gen: Int) -> CursorPager.Outcome {
        error = nil
        needsLogin = false
        shelves = []
        hero = nil
        filters = []
        let incoming = sections.flatMap { $0.items ?? [] }
        seedCollected(from: incoming)
        let searchCursor = sections.compactMap { $0.nextCursor }.first { !$0.isEmpty }
        let outcome = pager.apply(ids: incoming.map(\.id),
                                  nextCursor: searchCursor,
                                  pageHasMore: !incoming.isEmpty,
                                  generation: gen, replacing: !append)
        guard case .applied(let fresh) = outcome else { return outcome }
        let freshSet = Set(fresh)
        let freshCards = Self.deduped(incoming.filter { freshSet.contains($0.id) })
        items = append ? items + freshCards : freshCards
        // 分区原样保留给呈现层（label/kind）；翻页的新分区按 label 合并追加，
        // 分区内同样去重并过滤图文死胡同卡（与 deduped 同规则）。
        let cleaned = sections.map { section -> CoreSearchSection in
            var copy = section
            copy.items = Self.deduped((section.items ?? []).filter { freshSet.contains($0.id) })
            return copy
        }.filter { !($0.items ?? []).isEmpty }
        if append {
            for section in cleaned {
                if let index = searchSections.firstIndex(where: { $0.label == section.label && $0.kind == section.kind }) {
                    var merged = searchSections[index]
                    merged.items = Self.deduped((merged.items ?? []) + (section.items ?? []))
                    merged.nextCursor = section.nextCursor
                    searchSections[index] = merged
                } else {
                    searchSections.append(section)
                }
            }
        } else {
            searchSections = cleaned
        }
        if items.isEmpty, let failure = sections.first(where: { !($0.error ?? "").isEmpty }) {
            error = ProviderError.upstream(failure.error ?? "搜索失败")
        }
        return outcome
    }

    private func applyError(_ error: Error) {
        if let core = error as? CoreAPIError, core.isNeedLogin {
            needsLogin = true
            self.error = nil
        } else {
            self.error = error
        }
    }

    private static func deduped(_ cards: [CoreMediaCard]) -> [CoreMediaCard] {
        var seen = Set<String>()
        // B站动态图文（dyn:/opus:）详情是 postBody，现有详情页接不住，
        // 先过滤避免点进去是死胡同；动态视频（BV）不受影响。
        return cards.filter {
            !$0.id.hasPrefix("dyn:") && !$0.id.hasPrefix("opus:")
                && seen.insert($0.id).inserted
        }
    }

    private static func queryEscaped(_ raw: String) -> String {
        // filter 值里有中文/冒号（红果 theme=category_dim_theme:都市），
        // 按 url.Values 语义百分号编码，内核 ParseQuery 还原。
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }

    // MARK: 收藏（追剧 / 收藏夹）

    /// 长按卡片的收藏开关。红果免登录走本机追剧；B站未登录时内核回
    /// need_login，页面据此引导登录，绝不假装成功。
    func toggleCollect(_ card: CoreMediaCard) async {
        // 连点守卫：同一张卡请求中再点直接忽略，避免收藏/取消来回翻。
        guard collectBusyIds.insert(card.id).inserted else { return }
        defer { collectBusyIds.remove(card.id) }
        let account = collectedAccountKey
        let on = !collectedIds.contains(card.id)
        do {
            let actions = try await CoreModeClient.shared.interact(
                mode: spec.mode, id: card.id, authorId: card.authorId ?? "",
                action: "collect", on: on)
            // 请求期间切了账号：结果属于旧账号，不写进新账号的种子。
            guard account == collectedAccountKey else { return }
            if actions.collected ?? on {
                collectedIds.insert(card.id)
                toast = "已\(spec.collectLabel)「\(card.title ?? "")」"
            } else {
                collectedIds.remove(card.id)
                toast = "已取消\(spec.collectLabel)"
            }
            persistCollectedIds()
        } catch {
            // 免登录平台未登录时内核可能拒绝收藏（人人 need_login）：
            // 本地先收下（guest 种子），登录后由 mergeGuestCollections
            // 上推云端双向合并；不假装已同步到账号。
            if spec.loginOptional, !signedIn,
               let core = error as? CoreAPIError, core.isNeedLogin,
               account == collectedAccountKey {
                if on { collectedIds.insert(card.id) } else { collectedIds.remove(card.id) }
                persistCollectedIds()
                toast = on
                    ? "已\(spec.collectLabel)「\(card.title ?? "")」（本机，登录后同步）"
                    : "已取消\(spec.collectLabel)（本机）"
            } else if !error.isStaleAccount {
                toast = Self.interactMessage(error, platform: platform)
            }
        }
    }

    /// 收藏到指定收藏夹（内核支持 folders 的模式）；unsupported 时回落默认夹。
    func collect(_ card: CoreMediaCard, folder: CoreCollectFolder, on: Bool) async {
        guard collectBusyIds.insert(card.id).inserted else { return }
        defer { collectBusyIds.remove(card.id) }
        let account = collectedAccountKey
        do {
            _ = try await CoreModeClient.shared.interact(
                mode: spec.mode, id: card.id, authorId: card.authorId ?? "",
                action: "collect", on: on, folderId: folder.id)
            guard account == collectedAccountKey else { return }
            if on { collectedIds.insert(card.id) } else { collectedIds.remove(card.id) }
            persistCollectedIds()
            toast = on ? "已收藏到「\(folder.title ?? "收藏夹")」" : "已移出「\(folder.title ?? "收藏夹")」"
        } catch {
            if !error.isStaleAccount {
                toast = Self.interactMessage(error, platform: platform)
            }
        }
    }

    /// 新建收藏夹且内核已收录时的本地状态回填。
    func noteCollected(_ card: CoreMediaCard, folderTitle: String?) {
        collectedIds.insert(card.id)
        persistCollectedIds()
        toast = "已收藏到「\(folderTitle ?? "收藏夹")」"
    }

    /// 长按卡片入队离线下载（内核 downloads，进度在下载管理页）。
    func enqueueDownload(_ card: CoreMediaCard) async {
        do {
            let item = try await CoreDownloadsStore.shared.enqueue(mode: spec.mode, card: card)
            toast = CoreDownloadsStore.enqueueNotice(for: item)
        } catch {
            if !error.isStaleAccount {
                toast = "下载没能开始：\(CoreDownloadsStore.message(for: error))"
            }
        }
    }

    static func interactMessage(_ error: Error, platform: DiscoverPlatform) -> String {
        if let core = error as? CoreAPIError {
            if core.isNeedLogin { return "登录\(platform.name)后才能收藏" }
            if core.isNeedVerify { return "需要在\(platform.name)官方渠道完成验证后再试" }
            return core.message
        }
        return userMessage(error)
    }
}
