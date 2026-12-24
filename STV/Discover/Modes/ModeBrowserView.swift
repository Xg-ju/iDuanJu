import SwiftUI

/// 通用模式浏览器（阶段 C-1：红果 + B站）：网格/瀑布流 + 频道 strip +
/// 筛选 chip + 搜索 + 详情播放，复用现有卡片封面、详情页与播放器管线
/// （卡片 → `Route.series` → DramaDetailView → 现有播放器，连播/选集都在那边）。
///
/// 规格按 Tab 统一方案：频道 = Level-1 干净下划线（UnderlineTabs，高 40），
/// 筛选 = ToneChip（高 32），账号入口 = 菜单胶囊（高 40）。
/// 无内核时显示降级卡（频道条仍在），不白屏、不假装有内容。
struct ModeBrowserView: View {
    let platform: DiscoverPlatform
    @ObservedObject private var search: PlatformSearchModel
    private let showsOwnSearch: Bool
    private let reloadToken: Int

    @StateObject private var model: ModeBrowserModel
    @State private var showAccount = false
    @State private var showLogin = false
    @State private var folderCard: CoreMediaCard?
    @Environment(\.layoutMetrics) private var layout

    init(platform: DiscoverPlatform,
         search: PlatformSearchModel = PlatformSearchModel(),
         showsOwnSearch: Bool = true,
         reloadToken: Int = 0) {
        self.platform = platform
        self._search = ObservedObject(wrappedValue: search)
        self.showsOwnSearch = showsOwnSearch
        self.reloadToken = reloadToken
        // 入口已按 ModeSpec 分流；兜底规格保证误入时也不崩。
        let spec = ModeSpec.spec(for: platform) ?? ModeSpec(
            mode: platform.mode, fallbackChannels: [], defaultChannel: "",
            collectLabel: "收藏", loginOptional: false, signedOutHint: nil,
            supportsFolders: false, landscapeGrid: platform.kind == .video)
        _model = StateObject(wrappedValue: ModeBrowserModel(platform: platform, spec: spec))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if showsOwnSearch { ownSearchRow }
                channelStrip
                if model.searchTerm == nil {
                    ForEach(model.filters, id: \.key) { group in
                        filterRow(group)
                    }
                }
                if let hint = loginHint { hintBanner(hint) }
                content
            }
            .padding(.bottom, 120)
        }
        .scrollIndicators(.hidden)
        .background(STVTheme.bg.ignoresSafeArea())
        .overlay(alignment: .bottom) { toastView }
        .task { await model.bootstrap() }
        .onChange(of: search.term) { model.setSearchTerm($0) }
        .onChange(of: reloadToken) { _ in
            Task { await model.authChanged() }
        }
        .refreshable {
            await model.refreshAuth()
            model.reload()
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

    // MARK: 顶栏（自带搜索时）

    private var ownSearchRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.stv(14, weight: .semibold))
                    .foregroundStyle(STVTheme.tertiary)
                TextField("在\(platform.name)里搜", text: $search.keyword)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.stv(15))
                    .foregroundStyle(STVTheme.text)
                    .submitLabel(.search)
                    .onSubmit { search.submit() }
                if search.term != nil || !search.keyword.isEmpty {
                    Button {
                        search.clear()
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(STVTheme.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: DS.Metric.menuHeight)
            .background(STVTheme.glass, in: Capsule())
            .overlay(Capsule().stroke(STVTheme.glassBorder, lineWidth: 0.7))
        }
        .padding(.horizontal, layout.pagePadding)
        .padding(.top, 8)
    }

    // MARK: 频道 strip + 账号入口

    private var channelStrip: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                UnderlineTabs(
                    items: model.channels.map(\.id),
                    selection: Binding(
                        get: { model.searchTerm == nil ? model.channelId : "" },
                        set: { if search.term != nil { search.clear() }; model.selectChannel($0) }
                    ),
                    label: { id in model.channels.first { $0.id == id }?.title ?? id },
                    idPrefix: "mode.channel"
                )
                .padding(.horizontal, layout.pagePadding)
            }
            accountButton
                .padding(.trailing, DS.Space.page)
        }
    }

    /// 账号入口：菜单胶囊高 40；已登录显示账号名，未登录显示「登录/我的」。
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
            .foregroundStyle(model.signedIn ? STVTheme.accent : STVTheme.text)
            .padding(.horizontal, 12)
            .frame(height: DS.Metric.menuHeight)
            .background(STVTheme.glass, in: Capsule())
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

    // MARK: 筛选 chip（高 32）

    private func filterRow(_ group: CoreFilterGroup) -> some View {
        let options = group.options ?? []
        guard options.count > 1 else { return AnyView(EmptyView()) }
        return AnyView(
            ChipRow(
                items: options.map(\.value),
                selection: Binding(
                    get: { model.filterSelection[group.key] ?? options.first?.value ?? "" },
                    set: { model.selectFilter(group: group, value: $0) }
                ),
                label: { value in options.first { $0.value == value }?.label ?? value },
                neutral: { $0.isEmpty || $0 == "all" },
                idPrefix: "mode.filter.\(group.key)"
            )
        )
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
                .font(.stv(14)).foregroundStyle(STVTheme.accent)
            Text(hint)
                .font(.stv(12)).foregroundStyle(STVTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if platform.supportsCookieLogin {
                Button("登录") { showLogin = true }
                    .font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.accent)
                    .padding(.horizontal, 12).frame(height: DS.Metric.chipHeight)
                    .background(STVTheme.accentSoft, in: Capsule())
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
        .padding(.horizontal, layout.pagePadding)
    }

    // MARK: 内容

    @ViewBuilder
    private var content: some View {
        switch model.coreState {
        case .notLinked:
            degradedCard(
                title: "内核未内置",
                message: "\(platform.name)由 MyDouyin 内核提供内容；当前安装包没有内置内核，频道先保留，编入内核后这里直接可用。")
        case .failed(let message):
            degradedCard(title: "内核启动失败", message: message)
        case .checking:
            DSSpinner(tint: STVTheme.accent)
                .frame(maxWidth: .infinity).padding(.top, 60)
        case .ready:
            readyContent
        }
    }

    private func degradedCard(title: String, message: String) -> some View {
        DSEmptyState(title, systemImage: "shippingbox", message: message)
            .padding(.top, 40)
            .padding(.horizontal, layout.pagePadding)
    }

    @ViewBuilder
    private var readyContent: some View {
        if model.needsLogin {
            VStack(spacing: 12) {
                DSEmptyState(
                    "登录后查看",
                    systemImage: "person.crop.circle.badge.questionmark",
                    message: "这个频道需要\(platform.name)账号；其他频道免登录照常看。")
                if platform.supportsCookieLogin {
                    Button {
                        showLogin = true
                    } label: {
                        Text("登录\(platform.name)")
                            .font(.stv(15, weight: .semibold)).foregroundStyle(STVTheme.onAccent)
                            .padding(.horizontal, 28).frame(height: DS.Metric.pillButtonHeight)
                            .background(STVTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 40)
            .padding(.horizontal, layout.pagePadding)
        } else if let error = model.error, model.isEmpty {
            ErrorStateView(error: error) { model.reload() }
                .padding(.top, 40)
        } else if model.loading && model.isEmpty {
            skeletonGrid
        } else if model.isEmpty {
            DSEmptyState(
                model.searchTerm == nil ? "这个频道还没有内容" : "没搜到相关结果",
                systemImage: "film.stack",
                message: model.searchTerm == nil
                    ? "换一个频道或筛选试试。"
                    : "换一个关键词试试。")
                .padding(.top, 40)
        } else {
            VStack(alignment: .leading, spacing: 20) {
                if let hero = model.hero { heroCard(hero) }
                ForEach(Array(model.shelves.enumerated()), id: \.offset) { _, shelf in
                    shelfSection(shelf)
                }
                if !model.items.isEmpty { itemsGrid }
                if model.loadingMore {
                    DSSpinner(tint: STVTheme.accent)
                        .frame(maxWidth: .infinity).padding(.vertical, 8)
                } else if !model.hasMore && !model.items.isEmpty {
                    Text("没有更多了")
                        .font(.stv(DS.FontSize.footnote)).foregroundStyle(STVTheme.tertiary)
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }

    // MARK: 网格 / 分区

    private var gridLandscape: Bool {
        let cards = model.items
        guard !cards.isEmpty else { return model.spec.landscapeGrid }
        let portrait = cards.filter { $0.hgSeries(source: platform.source).orientation == "portrait" }.count
        return portrait * 2 <= cards.count
    }

    private var itemsGrid: some View {
        let landscape = gridLandscape
        let cols = landscape ? layout.wideGridItems(spacing: 10) : layout.posterGridItems(spacing: 10)
        let trigger = model.items.dropLast(max(0, min(model.items.count - 1, cols.count * 3))).last?.id
        return LazyVGrid(columns: cols, spacing: DS.Space.lg) {
            ForEach(Array(model.items.enumerated()), id: \.element.id) { index, card in
                cardCell(card, landscape: landscape)
                    .onAppear {
                        if model.hasMore, card.id == trigger || index == model.items.count - 1 {
                            model.loadMore()
                        }
                    }
            }
        }
        .padding(.horizontal, layout.pagePadding)
    }

    private func shelfSection(_ shelf: CoreShelf) -> some View {
        let cards = shelf.items ?? []
        let landscape = cards.first?.hgSeries(source: platform.source).orientation != "portrait"
        return VStack(alignment: .leading, spacing: 10) {
            DSSectionHeader(title: shelf.title ?? "", inset: layout.pagePadding)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 10) {
                    ForEach(cards, id: \.id) { card in
                        cardCell(card, landscape: landscape)
                            .frame(width: landscape ? layout.wideShelfCardWidth : layout.shelfCardWidth)
                    }
                }
                .padding(.horizontal, layout.pagePadding)
            }
        }
    }

    private func heroCard(_ card: CoreMediaCard) -> some View {
        ZStack(alignment: .topTrailing) {
        NavigationLink(value: Route.series(card.hgSeries(source: platform.source))) {
            ZStack(alignment: .bottomLeading) {
                Color.clear
                    .aspectRatio(DS.Poster.wideAspect, contentMode: .fit)
                    .overlay {
                        CoverView(url: CoreModeProvider.coverURL(card.cover) ?? "",
                                  corner: DS.Radius.lg, maxPixelSize: CoverPixels.wide)
                    }
                LinearGradient(colors: [.clear, .black.opacity(0.65)],
                               startPoint: .center, endPoint: .bottom)
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(card.title ?? "")
                        .font(.stv(DS.FontSize.headline, weight: .bold))
                        .foregroundStyle(.white).lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if !card.modeMetaLine.isEmpty {
                        Text(card.modeMetaLine)
                            .font(.stv(DS.FontSize.footnote)).foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                    }
                }
                .padding(14)
            }
        }
        .buttonStyle(PressScale(scale: DS.Press.regular))
        .contextMenu { collectMenu(card) }
        collectButton(card).padding(10)
        }
        .padding(.horizontal, layout.pagePadding)
    }

    private func cardCell(_ card: CoreMediaCard, landscape: Bool) -> some View {
        ZStack(alignment: .topTrailing) {
        NavigationLink(value: Route.series(card.hgSeries(source: platform.source))) {
            VStack(alignment: .leading, spacing: 6) {
                Color.clear
                    .aspectRatio(landscape ? DS.Poster.wideAspect : DS.Poster.aspect, contentMode: .fit)
                    .overlay {
                        CoverView(url: CoreModeProvider.coverURL(card.cover) ?? "",
                                  corner: 0,
                                  maxPixelSize: landscape ? CoverPixels.wide : CoverPixels.poster)
                    }
                    .overlay(alignment: .bottom) {
                        LinearGradient(colors: [.clear, .black.opacity(0.5)],
                                       startPoint: .center, endPoint: .bottom)
                            .allowsHitTesting(false)
                    }
                    .overlay(alignment: .topLeading) {
                        if card.isLiveCard {
                            Text("直播")
                                .font(.stv(DS.FontSize.caption, weight: .bold)).foregroundStyle(.white)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.red.opacity(0.85), in: RoundedRectangle(cornerRadius: DS.Radius.xs))
                                .padding(5)
                        } else if let score = card.score, !score.isEmpty {
                            Text(score)
                                .font(.stv(DS.FontSize.caption, weight: .bold)).foregroundStyle(.white)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: DS.Radius.xs))
                                .padding(5)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if let badge = card.modeCoverBadge, !card.isLiveCard {
                            Text(badge)
                                .font(.stv(DS.FontSize.caption)).foregroundStyle(.white.opacity(0.92))
                                .lineLimit(1)
                                .padding(.horizontal, 6).padding(.vertical, 4)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                Text(card.title ?? "未命名")
                    .font(.stv(DS.FontSize.body, weight: .medium))
                    .foregroundStyle(STVTheme.text)
                    .lineLimit(landscape ? 2 : 1)
                    .multilineTextAlignment(.leading)
                if !card.modeMetaLine.isEmpty {
                    Text(card.modeMetaLine)
                        .font(.stv(DS.FontSize.footnote)).foregroundStyle(STVTheme.tertiary)
                        .lineLimit(1)
                }
                if let progress = card.progressSec, progress > 0,
                   let duration = card.durationSec, duration > progress {
                    ProgressView(value: Double(progress), total: Double(duration))
                        .tint(STVTheme.accent)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale(scale: DS.Press.regular))
        .contextMenu { collectMenu(card) }
        .accessibilityIdentifier("mode.card.\(card.id)")
        collectButton(card).padding(6)
        }
    }

    /// Explicit collect entry on every card (not long-press only): filled
    /// heart + label when collected, outline heart otherwise.
    private func collectButton(_ card: CoreMediaCard) -> some View {
        let collected = model.collectedIds.contains(card.id)
        let busy = model.collectBusyIds.contains(card.id)
        return Button {
            DS.tick()
            Task { await model.toggleCollect(card) }
        } label: {
            HStack(spacing: 3) {
                if busy {
                    DSSpinner(size: 14, tint: .white)
                } else {
                    Image(systemName: collected ? "heart.fill" : "heart")
                        .font(.stv(12, weight: .semibold))
                }
                if collected {
                    Text("已\(model.spec.collectLabel)")
                        .font(.stv(11, weight: .semibold))
                }
            }
            .foregroundStyle(collected ? STVTheme.favorite : .white)
            .padding(.horizontal, collected ? 8 : 0)
            .frame(minWidth: 30, minHeight: 30)
            .background(Color.black.opacity(0.45), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressScale(scale: 0.92))
        .disabled(busy)
        .opacity(busy ? 0.7 : 1)
        .accessibilityLabel(collected ? "取消\(model.spec.collectLabel)" : model.spec.collectLabel)
        .accessibilityIdentifier("mode.collect.\(card.id)")
    }

    @ViewBuilder
    private func collectMenu(_ card: CoreMediaCard) -> some View {
        let collected = model.collectedIds.contains(card.id)
        Button {
            Task { await model.toggleCollect(card) }
        } label: {
            Label(collected ? "取消\(model.spec.collectLabel)" : model.spec.collectLabel,
                  systemImage: collected ? "heart.slash" : "heart")
        }
        .disabled(model.collectBusyIds.contains(card.id))
        if model.spec.supportsFolders {
            Button {
                folderCard = card
            } label: {
                Label("收藏到…", systemImage: "folder.badge.plus")
            }
        }
    }

    private var skeletonGrid: some View {
        let landscape = model.spec.landscapeGrid
        let cols = landscape ? layout.wideGridItems(spacing: 10) : layout.posterGridItems(spacing: 10)
        return LazyVGrid(columns: cols, spacing: DS.Space.lg) {
            ForEach(0..<9, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 6) {
                    ShimmerBlock().aspectRatio(landscape ? DS.Poster.wideAspect : DS.Poster.aspect, contentMode: .fit)
                    ShimmerBlock(corner: DS.Radius.xs).frame(height: 12)
                    ShimmerBlock(corner: DS.Radius.xs).frame(width: 60, height: 10)
                }
            }
        }
        .padding(.horizontal, layout.pagePadding)
    }

    @ViewBuilder
    private var toastView: some View {
        if let toast = model.toast {
            Text(toast)
                .font(.stv(13, weight: .medium)).foregroundStyle(STVTheme.text)
                .padding(.horizontal, 16).frame(minHeight: DS.Metric.menuHeight)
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


