import SwiftUI

/// 通用模式浏览器（红果 / B站 / 人人 / YouTube）：呈现照 MyDouyin
/// `BrowseViewController` 的 editorial 编排——首频道 hero 轮播（≤4，扣出网格）
/// → 筛选条 → Top 10（仅海报类模式）→ 内核货架 → 网格；频道 tab、筛选 chip、
/// 分区头与卡片都在 `ModeBrowseKit` 里按上游规格画。点卡仍进现有详情/播放器
/// 管线（`Route.series`），收藏照上游只走长按菜单（bookmark），卡面不挂按钮。
/// 无内核时显示降级卡（频道条仍在），不白屏、不假装有内容。
struct ModeBrowserView: View {
    @Environment(\.stvCardOpacity) private var cardOpacity
    let platform: DiscoverPlatform
    @ObservedObject private var search: PlatformSearchModel
    private let showsOwnSearch: Bool
    private let reloadToken: Int
    /// 发现页下传的平台胶囊（双层顶栏合并）：与搜索/登录拼一行。
    private let discoverSwitcher: AnyView?
    /// 顶栏附加行（TVBox 管理条等，收敛批6 并入 ModeBrowser 后保留）。
    private let topExtraRow: AnyView?

    @StateObject private var model: ModeBrowserModel
    @State private var showAccount = false
    @State private var showLogin = false
    @State private var folderCard: CoreMediaCard?
    @State private var heroPage = 0
    @Environment(\.layoutMetrics) private var layout

    init(platform: DiscoverPlatform,
         search: PlatformSearchModel = PlatformSearchModel(),
         showsOwnSearch: Bool = true,
         reloadToken: Int = 0,
         discoverSwitcher: AnyView? = nil,
         topExtraRow: AnyView? = nil) {
        self.platform = platform
        self._search = ObservedObject(wrappedValue: search)
        self.showsOwnSearch = showsOwnSearch
        self.reloadToken = reloadToken
        self.discoverSwitcher = discoverSwitcher
        self.topExtraRow = topExtraRow
        // 入口已按 ModeSpec 分流；兜底规格保证误入时也不崩。
        let spec = ModeSpec.spec(for: platform) ?? ModeSpec(
            mode: platform.mode, fallbackChannels: [], defaultChannel: "",
            collectLabel: "收藏", loginOptional: false, signedOutHint: nil,
            supportsFolders: false, landscapeGrid: platform.kind == .video)
        _model = StateObject(wrappedValue: ModeBrowserModel(platform: platform, spec: spec))
    }

    private var accent: Color {
        ModeBrowseKit.accent(mode: platform.mode, fallback: platform.tint)
    }

    /// 内容区可用宽（上游 layout 的 container 宽）：窗口宽扣侧边导航。
    private var contentWidth: CGFloat {
        layout.width - (layout.useRail ? layout.railWidth : 0)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let hint = loginHint { hintBanner(hint) }
                content
            }
            .padding(.bottom, DS.Space.pageBottom)
        }
        .scrollIndicators(.hidden)
        // 悬浮顶栏单层（收敛批4）：平台胶囊+搜索+登录一行、
        // 频道行第二行，内容从一层渐变遮罩下穿过。
        .floatingTopBar(estimatedHeight: 104) {
            VStack(spacing: 0) {
                topRow
                if let topExtraRow { topExtraRow }
                channelStrip
            }
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(STVTheme.bg.ignoresSafeArea())
        .overlay(alignment: .bottom) { toastView }
        .task { await model.bootstrap() }
        .onChange(of: search.term) { model.setSearchTerm($0) }
        .onChange(of: model.channelId) { _ in heroPage = 0 }
        .onChange(of: reloadToken) { _ in
            Task { await model.authChanged() }
        }
        .refreshable {
            await model.reloadAndWait()
        }
        .sheet(isPresented: $showAccount) {
            ModeAccountSheet(platform: platform, spec: model.spec) {
                Task { await model.authChanged() }
            }
        }
        .sheet(isPresented: $showLogin) {
            CoreLoginSheet(platform: platform)
                .onDisappear { Task { await model.authChanged() } }
        }
        .sheet(item: $folderCard) { card in
            ModeFolderSheet(
                platform: platform, spec: model.spec, card: card,
                onCollectDefault: { Task { await model.toggleCollect(card) } },
                onCollectFolder: { folder, on in
                    Task { await model.collect(card, folder: folder, on: on) }
                },
                onFolderCreated: { folder in
                    model.noteCollected(card, folderTitle: folder.title)
                }
            )
        }
        .accessibilityIdentifier("screen.modeBrowser.\(platform.id)")
    }

    // MARK: 顶栏一行（平台胶囊 + 搜索 + 登录，登录只留这一处）

    private var topRow: some View {
        DSTopBar(verticalPadding: DS.Space.sm) {
            if let discoverSwitcher { discoverSwitcher }
        } center: {
            if showsOwnSearch || discoverSwitcher != nil {
            DSTopBarSearchField(
                placeholder: "在\(platform.name)里搜",
                text: $search.keyword,
                accessibilityID: discoverSwitcher == nil ? nil : "discover.search",
                onSubmit: { search.submit() },
                onClear: { search.clear() }
            )
            }
        } trailing: {
            if model.spec.showsAccount { accountButton }
        }
    }

    // MARK: 频道 tab（第二行，纯频道）

    private var channelStrip: some View {
        ModeChannelTabs(
            channels: model.channels,
            selectedId: model.searchTerm == nil ? model.channelId : "",
            accent: accent
        ) { channel in
            if search.term != nil { search.clear() }
            model.selectChannel(channel.id)
        }
    }

    /// 账号/登录入口只留顶栏一行右侧（多账号切换是既有功能），小胶囊。
    private var accountButton: some View {
        Button {
            DS.tick()
            showAccount = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: model.signedIn ? "person.crop.circle.fill" : "person.crop.circle")
                    .font(.stv(15, weight: .semibold))
                Text(accountButtonTitle)
                    .font(.stv(13, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(model.signedIn ? accent : STVTheme.text)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(STVTheme.surface(opacity: cardOpacity), in: Capsule())
            .overlay(Capsule().stroke(STVTheme.glassBorder, lineWidth: 0.7))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 150)
        .accessibilityIdentifier("mode.account")
    }

    private var accountButtonTitle: String {
        if model.signedIn {
            let name = model.auth?.account ?? ""
            return name.isEmpty ? "我的" : name
        }
        return model.spec.loginOptional ? "我的" : "登录"
    }

    // MARK: 登录态提示

    private var loginHint: String? {
        guard model.coreState == .ready, !model.signedIn else { return nil }
        if model.needsLogin { return nil } // 内容区已有登录引导，不重复
        return model.spec.signedOutHint
    }

    private func hintBanner(_ hint: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "person.crop.circle.badge.questionmark")
                .font(.stv(14)).foregroundStyle(accent)
            Text(hint)
                .font(.stv(12)).foregroundStyle(STVTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if platform.offersOptionalLogin {
                Button("登录") { showLogin = true }
                    .font(.stv(13, weight: .semibold)).foregroundStyle(accent)
                    .padding(.horizontal, 12).frame(height: DS.Metric.chipHeight)
                    .background(accent.opacity(0.12), in: Capsule())
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(STVTheme.surface(opacity: cardOpacity), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, DS.Space.page)
        .padding(.bottom, 12)
    }

    // MARK: 内容

    @ViewBuilder
    private var content: some View {
        switch model.coreState {
        case .notLinked:
            degradedCard(
                title: "此版本暂不支持",
                message: "\(platform.name)的内容暂时打不开；此版本暂不支持该平台，频道先保留，更新 App 后这里直接可用。")
        case .failed(let message):
            VStack(spacing: 12) {
                degradedCard(title: "平台服务启动失败", message: message)
                Button {
                    Task { await model.retryBootstrap() }
                } label: { PillButtonLabel(title: "重试", small: true) }
                .buttonStyle(PressScale())
            }
        case .checking:
            DSSpinner(tint: accent)
                .frame(maxWidth: .infinity).padding(.top, 60)
        case .ready:
            readyContent
        }
    }

    private func degradedCard(title: String, message: String) -> some View {
        DSEmptyState(title, systemImage: "shippingbox", message: message)
            .padding(.top, 40)
            .padding(.horizontal, DS.Space.page)
    }

    @ViewBuilder
    private var readyContent: some View {
        if model.needsLogin {
            VStack(spacing: 12) {
                DSEmptyState(
                    "登录后查看",
                    systemImage: "person.crop.circle.badge.questionmark",
                    message: "这个频道需要\(platform.name)账号；其他频道免登录照常看。")
                if platform.offersOptionalLogin {
                    Button {
                        showLogin = true
                    } label: {
                        Text("登录\(platform.name)")
                            .font(.stv(15, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 28).frame(height: DS.Metric.pillButtonHeight)
                            .background(accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 40)
            .padding(.horizontal, DS.Space.page)
        } else if let error = model.error, model.isEmpty {
            ErrorStateView(error: error) { model.reload() }
                .padding(.top, 40)
        } else if model.loading && model.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                filterBar
                skeletonGrid
            }
        } else if model.isEmpty {
            DSEmptyState(
                model.searchTerm == nil ? "这个频道还没有内容" : "没有找到相关结果",
                systemImage: "film.stack",
                message: model.searchTerm == nil
                    ? "换一个频道或筛选试试。"
                    : "换一个关键词试试。")
                .padding(.top, 40)
        } else if model.searchTerm != nil {
            searchContent
        } else {
            editorialContent
        }
    }

    /// 筛选条：上游插在 hero 之后、其余分区之前（filterBar at heroCount）。
    @ViewBuilder
    private var filterBar: some View {
        if model.searchTerm == nil, !model.filters.isEmpty {
            ModeFilterBar(groups: model.filters, selection: model.filterSelection,
                          accent: accent) { group, value in
                model.selectFilter(group: group, value: value)
            }
            .padding(.bottom, 12)
        }
    }

    // MARK: Editorial 编排（照 editorialSections）

    /// 只有模式的第一个频道开 hero；hero 卡 = 内核 hero + 网格前几张补齐 4，
    /// 且从网格里扣掉，不重复出现。
    private var heroItems: [CoreMediaCard] {
        guard model.searchTerm == nil,
              model.channelId == model.channels.first?.id else { return [] }
        var result: [CoreMediaCard] = []
        var seen = Set<String>()
        if let hero = model.hero {
            seen.insert(hero.id)
            result.append(hero)
        }
        for card in model.items {
            if seen.insert(card.id).inserted { result.append(card) }
            if result.count >= 4 { break }
        }
        return result
    }

    /// Top 10：首屏扣掉 hero 后仍剩 >10 才画，只排首屏、后续页不重排；
    /// 人人按评分排序（上游 sortedByScore），红果按原序。
    private var top10Items: [CoreMediaCard] {
        guard model.spec.top10Title(channelId: model.channelId) != nil else { return [] }
        let heroIds = Set(heroItems.map(\.id))
        var seenIds = Set<String>()
        let remaining = model.items.filter { !heroIds.contains($0.id) && seenIds.insert($0.id).inserted }
        let firstPage = model.firstPageCount - (model.items.count - remaining.count)
        guard firstPage > 10 else { return [] }
        var pool = Array(remaining.prefix(firstPage))
        if platform.mode == "renren" {
            pool.sort {
                let l = Double($0.score ?? "") ?? 0
                let r = Double($1.score ?? "") ?? 0
                if abs(l - r) > 0.001 { return l > r }
                return $0.id < $1.id
            }
        }
        return Array(pool.prefix(10))
    }

    /// 单榜/单货架内按 id 去重（跨榜不管），保留首个。
    private func deduped(_ cards: [CoreMediaCard]) -> [CoreMediaCard] {
        var seen = Set<String>()
        return cards.filter { seen.insert($0.id).inserted }
    }

    /// 货架实际展示的卡（扣 hero/Top10、货架内去重），网格与货架共用这一口径。
    private func shelfCards(_ shelf: CoreShelf) -> [CoreMediaCard] {
        let shown = Set(heroItems.map(\.id) + top10Items.map(\.id))
        return deduped((shelf.items ?? []).filter { !shown.contains($0.id) })
    }

    /// 网格条目：items 扣掉 hero、Top 10 与全部货架已展示的，自身按 id 去重。
    private var gridItems: [CoreMediaCard] {
        var shown = Set(heroItems.map(\.id) + top10Items.map(\.id))
        for shelf in model.shelves {
            for card in shelfCards(shelf) { shown.insert(card.id) }
        }
        return deduped(model.items.filter { !shown.contains($0.id) })
    }

    private var editorialContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !heroItems.isEmpty { heroCarousel }
            filterBar
            if let title = model.spec.top10Title(channelId: model.channelId),
               !top10Items.isEmpty {
                top10Section(title: title)
            }
            ForEach(Array(model.shelves.enumerated()), id: \.offset) { _, shelf in
                shelfSection(shelf)
            }
            if !gridItems.isEmpty {
                if let title = model.spec.gridTitle(channelId: model.channelId) {
                    ModeSectionHeader(title: title)
                }
                itemsGrid(gridItems)
            }
            loadingFooter
        }
    }

    @ViewBuilder
    private var loadingFooter: some View {
        if let failure = model.loadMoreFailure {
            // 分页失败 footer 重试（保留 cursor，不重拉首屏）。
            VStack(spacing: 8) {
                Text("加载更多失败：\(failure)")
                    .font(.stv(12)).foregroundStyle(STVTheme.secondary)
                    .multilineTextAlignment(.center)
                Button { model.retryLoadMore() } label: { MiniButtonLabel(title: "重试") }
                    .buttonStyle(PressScale())
            }
            .frame(maxWidth: .infinity).padding(.vertical, 16)
        } else if model.loadingMore {
            DSSpinner(tint: accent)
                .frame(maxWidth: .infinity).padding(.vertical, 16)
        } else if model.hasMore && model.searchTerm == nil && gridItems.isEmpty && !model.items.isEmpty {
            // 去重后网格为空时没有触发格，给手动加载更多，别把分页堵死。
            Button { model.loadMore() } label: { MiniButtonLabel(title: "加载更多") }
                .buttonStyle(PressScale())
                .frame(maxWidth: .infinity).padding(.vertical, 16)
        } else if !model.hasMore && !model.items.isEmpty {
            Text("没有更多了")
                .font(.stv(12)).foregroundStyle(STVTheme.tertiary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
        }
    }

    // MARK: Hero 轮播（收敛批4：左右 inset 16、圆角 16、
    // 高上限手机 240 / 宽屏 320，不再整宽 300–420 压首屏）

    private var heroCarousel: some View {
        let height: CGFloat = contentWidth >= 700 ? 320 : 240
        return TabView(selection: $heroPage) {
            ForEach(Array(heroItems.enumerated()), id: \.element.id) { index, card in
                heroCard(card, index: index)
                    .tag(index)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .padding(.horizontal, DS.Space.page)
        .padding(.bottom, 12)
    }

    private func heroCard(_ card: CoreMediaCard, index: Int) -> some View {
        NavigationLink(value: Route.series(card.hgSeries(source: platform.source))) {
            ZStack(alignment: .bottomLeading) {
                CoverView(url: CoreModeProvider.coverURL(card.cover) ?? "",
                          corner: 0, maxPixelSize: CoverPixels.hero)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                LinearGradient(colors: [.clear, .black.opacity(0.55)],
                               startPoint: .center, endPoint: .bottom)
                HStack(alignment: .bottom, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        if !heroEyebrow(card).isEmpty {
                            Text(heroEyebrow(card))
                                .font(.stv(12, weight: .medium).monospacedDigit())
                                .foregroundStyle(Color.white.opacity(0.84))
                                .lineLimit(1)
                                .shadow(color: .black.opacity(0.36), radius: 3, y: 1)
                        }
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
                    Image(systemName: "play.fill")
                        .font(.stv(15, weight: .semibold))
                        .foregroundStyle(.white)
                        .offset(x: 1.5)
                        .frame(width: 44, height: 44)
                        .background(Color.white.opacity(0.12), in: Circle())
                        .overlay(Circle().stroke(Color.white.opacity(0.28), lineWidth: 0.5))
                        .accessibilityLabel((card.progressSec ?? 0) > 0 ? "继续播放" : "立即播放")
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 22)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { collectMenu(card) }
        .accessibilityIdentifier("mode.hero.\(card.id)")
    }

    /// 眉行（configureEyebrow）：视频社区 = badge · 作者；剧集类 =
    /// 分类/badge · 全N集；末尾 ★评分。
    private func heroEyebrow(_ card: CoreMediaCard) -> String {
        var parts: [String] = []
        if model.spec.landscapeGrid {
            if let badge = card.badge, !badge.isEmpty { parts.append(badge) }
            parts.append((card.author ?? "").isEmpty ? platform.name : (card.author ?? ""))
        } else {
            if !card.modeCategoryTag.isEmpty {
                parts.append(card.modeCategoryTag)
            } else if let badge = card.badge, !badge.isEmpty {
                parts.append(badge)
            } else {
                parts.append(platform.name)
            }
            if (card.score ?? "").isEmpty, let badge = card.badge, !badge.isEmpty,
               parts.first != badge {
                parts.append(badge)
            } else if (card.totalEpisodes ?? 0) > 1, platform.mode == "hongguo" {
                parts.append("全 \(card.totalEpisodes ?? 0) 集")
            }
        }
        if let score = card.score, !score.isEmpty {
            parts.append("★ \(score)")
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    // MARK: Top 10 / 货架 / 网格

    private func top10Section(title: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ModeSectionHeader(title: title)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(top10Items.enumerated()), id: \.element.id) { index, card in
                        cardLink(card) {
                            ModeRankedPosterCard(card: card, rank: index + 1, accent: accent)
                        }
                        .frame(width: DS.Poster.Ranked.cardWidth(wide: contentWidth >= 600))
                    }
                }
                .padding(.horizontal, DS.Space.page)
                .padding(.top, 8)
                .padding(.bottom, 20)
            }
            .scrollIndicators(.hidden)
        }
    }

    /// 货架卡宽照上游 shelf layout：横版 min(268,宽×0.70)/304、方 138/156、
    /// 竖版 128/148，间距 12，左右 16。
    private func shelfSection(_ shelf: CoreShelf) -> some View {
        // 顶部重复卡片去掉：货架里与 hero/Top10 已展示的同一条不再重复出现（见 shelfCards）。
        let cards = shelfCards(shelf)
        let landscape = shelf.aspect == "16:9"
            || (shelf.aspect == nil && cards.first?.aspect == "16:9")
        let square = shelf.aspect == "1:1"
        let width: CGFloat = landscape
            ? DS.Poster.Shelf.wideWidth(wide: contentWidth >= 600, container: contentWidth)
            : square ? DS.Poster.Shelf.squareWidth(wide: contentWidth >= 600)
                     : DS.Poster.Shelf.posterWidth(wide: contentWidth >= 600)
        return Group {
            if cards.isEmpty { EmptyView() } else {
        VStack(alignment: .leading, spacing: 0) {
            ModeSectionHeader(title: shelf.title ?? "")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(cards, id: \.id) { card in
                        cardLink(card) {
                            shelfCard(card, landscape: landscape, square: square)
                        }
                        .frame(width: width)
                    }
                }
                .padding(.horizontal, DS.Space.page)
                .padding(.top, 8)
                .padding(.bottom, 20)
            }
            .scrollIndicators(.hidden)
        }
            }
        }
    }

    @ViewBuilder
    private func shelfCard(_ card: CoreMediaCard, landscape: Bool, square: Bool) -> some View {
        if card.isLiveCard {
            ModeLiveCard(card: card)
        } else if landscape {
            ModeLandscapeCard(card: card, accent: accent)
        } else {
            ModePosterCard(card: card,
                           aspect: square ? DS.Poster.squareAspect : nil,
                           accent: accent)
        }
    }

    /// 网格列数按目标卡宽反推（收敛批4）：竖 132、横 240，
    /// 删横版写死 2/3；左右一律页面边距 `DS.Space.page`。
    private func itemsGrid(_ cards: [CoreMediaCard]) -> some View {
        let landscape = model.spec.landscapeGrid
        let columns: Int = landscape
            ? LayoutMetrics.columns(containerWidth: contentWidth - 32,
                                    target: DS.Poster.Wide.gridTargetWidth,
                                    spacing: 8, minCols: 2)
            : DS.Poster.gridColumns(containerWidth: contentWidth - 32, spacing: DS.Space.s10)
        let gutter: CGFloat = landscape ? 8 : 10
        let cols = Array(repeating: GridItem(.flexible(), spacing: gutter, alignment: .top),
                         count: columns)
        return LazyVGrid(columns: cols, spacing: landscape ? 8 : 16) {
            ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                cardLink(card) { gridCard(card, landscape: landscape) }
                    .onAppear {
                        if model.hasMore, index >= cards.count - columns * 3 {
                            model.loadMore()
                        }
                    }
            }
        }
        .padding(.horizontal, DS.Space.page)
        .padding(.top, 8)
    }

    @ViewBuilder
    private func gridCard(_ card: CoreMediaCard, landscape: Bool) -> some View {
        if card.isLiveCard {
            ModeLiveCard(card: card)
        } else if landscape {
            ModeLandscapeCard(card: card, accent: accent)
        } else {
            ModePosterCard(card: card, aspect: model.spec.posterAspect, accent: accent)
        }
    }

    // MARK: 搜索（分区呈现：label 作分区头，卡型与浏览一致）

    private var searchContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.searchSections.count <= 1 {
                itemsGrid(deduped(model.items))
            } else {
                ForEach(Array(model.searchSections.enumerated()), id: \.offset) { _, section in
                    if let label = section.label, !label.isEmpty {
                        ModeSectionHeader(title: label)
                    }
                    itemsGrid(deduped(section.items ?? []))
                }
            }
            loadingFooter
        }
    }

    // MARK: 卡片链接 / 收藏菜单

    private func cardLink<Label: View>(_ card: CoreMediaCard,
                                       @ViewBuilder label: () -> Label) -> some View {
        NavigationLink(value: Route.series(card.hgSeries(source: platform.source))) {
            label()
        }
        .buttonStyle(PressScale(scale: 0.975))
        .contextMenu { collectMenu(card) }
        .accessibilityIdentifier("mode.card.\(card.id)")
    }

    /// 长按菜单照上游：加入/移出收藏（bookmark）；收藏夹选择与离线下载保留。
    @ViewBuilder
    private func collectMenu(_ card: CoreMediaCard) -> some View {
        let collected = model.collectedIds.contains(card.id)
        Button {
            Task { await model.toggleCollect(card) }
        } label: {
            Label(collected ? "移出\(model.spec.collectLabel)" : "加入\(model.spec.collectLabel)",
                  systemImage: collected ? "bookmark.slash" : "bookmark")
        }
        .disabled(model.collectBusyIds.contains(card.id))
        if model.spec.supportsFolders {
            Button {
                folderCard = card
            } label: {
                Label("收藏到…", systemImage: "folder.badge.plus")
            }
        }
        // 离线下载（内核 downloads）：直播卡下不了，不给假入口。
        if !card.isLiveCard {
            Button {
                Task { await model.enqueueDownload(card) }
            } label: {
                Label("下载离线看", systemImage: "arrow.down.to.line")
            }
        }
    }

    /// 骨架镜像网格：列数同 itemsGrid 公式，卡数满两行；
    /// 横版 16:10 tile + 页脚行等高，竖版封面+标题+副行。
    private var skeletonGrid: some View {
        let landscape = model.spec.landscapeGrid
        let columns: Int = landscape
            ? LayoutMetrics.columns(containerWidth: contentWidth - 32,
                                    target: DS.Poster.Wide.gridTargetWidth,
                                    spacing: 8, minCols: 2)
            : DS.Poster.gridColumns(containerWidth: contentWidth - 32, spacing: DS.Space.s10)
        let gutter: CGFloat = landscape ? 8 : 10
        let cols = Array(repeating: GridItem(.flexible(), spacing: gutter, alignment: .top),
                         count: columns)
        return LazyVGrid(columns: cols, spacing: landscape ? 8 : 16) {
            ForEach(0..<(columns * 2), id: \.self) { _ in
                DSSkeletonCard(
                    aspect: landscape ? DS.Poster.tileAspect : model.spec.posterAspect,
                    corner: landscape ? 10 : 12,
                    tileFooter: landscape)
            }
        }
        .padding(.horizontal, DS.Space.page)
        .padding(.top, 8)
    }

    @ViewBuilder
    private var toastView: some View {
        if let toast = model.toast {
            Text(toast)
                .font(.stv(13, weight: .medium)).foregroundStyle(STVTheme.text)
                .padding(.horizontal, DS.Space.page).frame(minHeight: DS.Metric.menuHeight)
                .background(STVTheme.glass, in: Capsule())
                .overlay(Capsule().stroke(STVTheme.glassBorder, lineWidth: 0.7))
                .padding(.bottom, DS.Metric.toastBottom)
                .transition(.opacity)
                .task(id: toast) {
                    try? await Task.sleep(for: .seconds(2.2))
                    if model.toast == toast { model.toast = nil }
                }
        }
    }
}
