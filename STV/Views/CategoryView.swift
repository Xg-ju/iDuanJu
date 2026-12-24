import SwiftUI

/// 分类 (ui-redesign 01–03): underline tabs 榜单 / 筛选找片.
/// 榜单 = segmented 剧种 + tone chips + top-3 posters + ranked list rows.
/// 筛选找片 = one card panel (segmented 剧种, named chip rows, 已选 summary + 重置) that collapses into a sticky glass
/// strip once it scrolls away; 「展开」 springs back to the full panel.
struct CategoryView: View {
    enum Mode: String, CaseIterable { case rank = "榜单", filter = "筛选找片" }
    @ObservedObject private var pluginStore = PluginStore.shared
    @State private var mode: Mode = {
        #if DEBUG
        if ProcessInfo.processInfo.environment["STV_CATEGORY_MODE"] == "filter" { return .filter }
        #endif
        return .rank
    }()
    @State private var selectedRankPluginID: String = ""
    @State private var selectedFilterPluginID: String = ""
    @State private var selectedGroup: String = ""
    @State private var selectedCatID: String = ""
    @State private var panel: HGPanel?
    @State private var panelError: Error?
    @State private var selected: [String: String] = [:]
    /// Display names of the selected option per dimension (the panel reloads per 剧种).
    @State private var selectedNames: [String: String] = [:]
    // 榜单与筛选各用一个 pager：共用时切模式不 reload 会把榜单剧串到筛选列表里。
    @StateObject private var rankPager = Pager()
    @StateObject private var filterPager = Pager()
    private var pager: Pager { mode == .rank ? rankPager : filterPager }
    /// 上次 reload 的签名，用于挡住插件 revision 反复触发的重复重置（闪骨架、丢滚动）。
    @State private var lastReloadSignature = ""
    @State private var panelLoadingKey: String?
    @State private var panelGeneration = 0
    @State private var collapsed = false
    /// 悬浮顶栏实测高：筛选 sticky 条定位到它下缘、面板塌缩阈值也按它算。
    @State private var floatingHeaderHeight: CGFloat = 0
    @State private var toast: String?
    @State private var warmingHome = false
    @State private var warmingPluginID: String?
    @Environment(\.sideNavigationTabIDs) private var sideNavigationTabIDs

    private var videoPlugins: [InstalledPlugin] {
        pluginStore.visiblePlugins.filter {
            guard $0.enabled, [.video, .shortdrama, .live].contains($0.manifest.type) else { return false }
            if $0.manifest.type == .live {
                return PluginRuntime.supportsCapability($0.id, "home") || PluginRuntime.supportsCapability($0.id, "category")
            }
            return true
        }
    }
    /// Rank tab prefers plugins that actually expose `isRank` boards (non-adult & peopleRank-capable first).
    private var rankPlugins: [InstalledPlugin] {
        let withRanks = videoPlugins.filter { $0.cachedCategories.contains(where: \.isRank) }
        if !withRanks.isEmpty {
            return withRanks.sorted { (!$0.manifest.adult && $1.manifest.adult) }
        }
        return videoPlugins.sorted { a, b in
            let ta = a.manifest.type == .shortdrama ? 2 : (a.manifest.type == .video ? 1 : 0)
            let tb = b.manifest.type == .shortdrama ? 2 : (b.manifest.type == .video ? 1 : 0)
            let sa = (!a.manifest.adult ? 8 : 0) + (PluginRuntime.supportsCapability(a.id, "peopleRank") ? 4 : 0) + ta
            let sb = (!b.manifest.adult ? 8 : 0) + (PluginRuntime.supportsCapability(b.id, "peopleRank") ? 4 : 0) + tb
            return sa > sb
        }
    }
    private var filterPlugins: [InstalledPlugin] {
        videoPlugins.filter { PluginRuntime.supportsCapability($0.id, "filterPanel") }
            .sorted { (!$0.manifest.adult && $1.manifest.adult) }
    }
    private var activeRankPlugin: InstalledPlugin? {
        rankPlugins.first { $0.id == selectedRankPluginID } ?? rankPlugins.first
    }
    private var activeFilterPlugin: InstalledPlugin? {
        filterPlugins.first { $0.id == selectedFilterPluginID } ?? filterPlugins.first
    }
    private var activeRankCategories: [PluginCategory] {
        guard let p = activeRankPlugin else { return [] }
        let ranked = p.cachedCategories.filter(\.isRank)
        return ranked.isEmpty ? p.cachedCategories : ranked
    }
    /// Groups derived from explicit `category.group` or `"<组>·<榜>"` names (e.g. "全部·热播", "真人剧·热播").
    private var rankGroups: [String] {
        let cats = activeRankCategories
        let hasExplicitGroup = cats.contains { ($0.group ?? "").isEmpty == false }
        var out: [String] = []
        if hasExplicitGroup {
            for c in cats {
                let g = (c.group ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !g.isEmpty && !out.contains(g) { out.append(g) }
            }
            return out
        }
        for c in cats {
            guard let dot = c.name.firstIndex(of: "·") else { continue }
            let g = String(c.name[..<dot])
            if !g.isEmpty && !out.contains(g) { out.append(g) }
        }
        return out
    }
    private var visibleRankSubs: [PluginCategory] {
        let cats = activeRankCategories
        let groups = rankGroups
        if groups.isEmpty { return cats }
        let g = groups.contains(selectedGroup) ? selectedGroup : groups[0]
        if cats.contains(where: { ($0.group ?? "").isEmpty == false }) {
            return cats.filter { ($0.group ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == g }
        }
        return cats.filter { $0.name.hasPrefix(g + "·") }
    }
    private var activeRankCategory: PluginCategory? {
        visibleRankSubs.first { $0.id == selectedCatID } ?? visibleRankSubs.first
    }
    private func shortRankLabel(_ c: PluginCategory) -> String {
        if !rankGroups.isEmpty, let dot = c.name.firstIndex(of: "·") {
            return String(c.name[c.name.index(after: dot)...])
        }
        return c.name
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Group {
                        if mode == .rank { rankContent } else { filterContent }
                    }
                    .transition(.opacity)
                    .id("category.top")
                }
                .padding(.bottom, DS.Space.pageBottom)
                .compatScrollContent()
            }
            .scrollIndicators(.hidden)
            .refreshable { await forceRefresh() }
            // 悬浮顶栏：标题 + 榜单/筛选 tab + 搜索胶囊浮在内容之上，
            // 内容从渐变遮罩下穿过（原 topFade 由遮罩替代）。
            .floatingTopBar(estimatedHeight: sideNavigationTabIDs.contains(2) ? 52 : 112, onHeightChange: { floatingHeaderHeight = $0 }) {
                floatingHeader
            }
            .overlay(alignment: .top) {
                // The animation is scoped to the strip; on the scroll view it also animated every cell that changed in
                // the same update.
                ZStack(alignment: .top) {
                    if mode == .filter && collapsed {
                        stickyBar { withAnimation(DS.panel) { proxy.scrollTo("category.top", anchor: .top) } }
                            // 贴在悬浮顶栏下缘，不与标题/tab 重叠。
                            .padding(.top, (floatingHeaderHeight > 0 ? floatingHeaderHeight : 112) + 2)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .animation(DS.panel, value: collapsed)
            }
        }
        .coordinateSpace(name: "category")
        .dsAmbient()
        .dsToast($toast)
        .toolbar(.hidden, for: .navigationBar)
        .task(id: pluginStore.revision) {
            await ensureInitialized()
        }
        .compatOnChange(of: mode) {
            collapsed = false
            Task { await ensureInitialized() }
        }
        .compatOnChange(of: selectedRankPluginID) {
            selectedGroup = ""
            selectedCatID = ""
            Task { await warmCategoriesAndReload() }
        }
        .compatOnChange(of: selectedFilterPluginID) {
            selected = [:]; selectedNames = [:]; panel = nil
            Task { await loadPanel(); reload() }
        }
        .compatOnChange(of: selectedGroup) {
            if let first = visibleRankSubs.first { selectedCatID = first.id }
            reload()
        }
        .compatOnChange(of: selectedCatID) { reload() }
    }

    /// 悬浮顶栏本体：大标题（侧边栏同名时隐藏）+ 模式分类/源切换/搜索
    /// 一行（DSTopBar，页面边距）；悬浮与一行两边意图都保留。
    private var floatingHeader: some View {
        // 根页顶栏一种形态（收敛批4）：28 大标题 + 右侧图标钮一行，
        // 频道直下划线第二行。侧边栏同名时标题隐藏、右侧钮保留。
        VStack(alignment: .leading, spacing: 0) {
            DSRootHeader(title: "分类", tabID: 2) {
                HStack(spacing: DS.Space.sm) {
                    let switcherPlugins = mode == .rank ? rankPlugins : filterPlugins
                    let currentPlugin = mode == .rank ? activeRankPlugin : activeFilterPlugin
                    if switcherPlugins.count > 1, let currentPlugin {
                        Menu {
                            ForEach(switcherPlugins) { p in
                                Button {
                                    if mode == .rank { selectedRankPluginID = p.id } else { selectedFilterPluginID = p.id }
                                } label: {
                                    if p.id == currentPlugin.id {
                                        Label(p.manifest.name, systemImage: "checkmark")
                                    } else {
                                        Text(p.manifest.name)
                                    }
                                }
                            }
                        } label: {
                            CapsuleLabel(title: currentPlugin.manifest.name, trailingIcon: "chevron.down")
                        }
                    }
                    NavigationLink(value: Route.globalSearch(nil)) { DSBarLabel(systemName: "magnifyingglass") }
                        .buttonStyle(GlassPress())
                        .accessibilityLabel("搜索")
                }
            }
            .padding(.horizontal, DS.Space.page)
            .padding(.top, DS.Space.pageTop)
            UnderlineTabs(items: Mode.allCases, selection: $mode, label: \.rawValue, idPrefix: "category.mode")
                .padding(.horizontal, DS.Space.page)
        }
        .padding(.bottom, DS.Space.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 榜单

    @ViewBuilder private var rankContent: some View {
        let gutter = layout.pagePadding
        if rankPlugins.isEmpty {
            pluginInstallEmpty(
                title: "还没有安装片源插件",
                message: "App 不再内置第三方片源。请前往「我的 → 插件管理」安装视频、短剧或直播插件后查看榜单。"
            )
        } else {
            let groups = rankGroups
            if !groups.isEmpty {
                SegmentedTabs(
                    items: groups,
                    selection: Binding(get: { groups.contains(selectedGroup) ? selectedGroup : groups[0] }, set: { selectedGroup = $0 }),
                    label: { $0 },
                    idPrefix: "category.genre"
                )
                .padding(.horizontal, gutter).padding(.top, 22)
            }
            let subs = visibleRankSubs
            if !subs.isEmpty {
                ChipRow(
                    items: subs,
                    selection: Binding(get: { activeRankCategory ?? subs[0] }, set: { selectedCatID = $0.id }),
                    label: { shortRankLabel($0) },
                    idPrefix: "category.sub"
                )
                .padding(.top, groups.isEmpty ? 18 : 12)
            }
            if let e = pager.error, pager.items.isEmpty {
                ErrorStateView(error: e) { reload() }.padding(.top, 24)
            } else if pager.items.isEmpty, !pager.isLoading, !warmingHome, !pager.hasMore {
                // 加载完是空数组（首拉返回空后 Pager 置 hasMore=false）：空状态 + 重试，
                // 与加载骨架、错误态区分开，不再只剩顶部的 chip。
                DSEmptyState(
                    "该榜单还没有内容",
                    systemImage: "rectangle.stack",
                    message: "这个榜单暂时没有可展示的剧集，稍后重试，或切换其他榜单看看。",
                    actionTitle: "重试"
                ) { reload() }
                .padding(.top, 24)
            } else {
                let items = pager.items
                let topCount = layout.tier == .compact ? 3 : layout.posterCols
                LazyVGrid(columns: cols, spacing: 16) {
                    ForEach(Array(items.prefix(topCount).enumerated()), id: \.element.id) { i, s in
                        PosterCellView(series: s, rank: i + 1)
                    }
                    if items.isEmpty && (pager.isLoading || warmingHome) { skeletonCells(topCount) }
                }
                .padding(.horizontal, gutter).padding(.top, 18)
                let rest = Array(items.dropFirst(topCount))
                if layout.tier == .expanded {
                    // 榜单行列数按行目标宽 420 反推（删写死 2 列）。
                    let rankCols = LayoutMetrics.columns(containerWidth: layout.contentWidth,
                                                         target: 420, spacing: 24, minCols: 2, maxCols: 3)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 24, alignment: .top), count: rankCols), spacing: 0) {
                        ForEach(Array(rest.enumerated()), id: \.element.id) { i, s in
                            VStack(spacing: 0) {
                                if i >= rankCols { Hairline() }
                                RankListRow(series: s, rank: i + topCount + 1)
                            }
                            .onAppear { if i + topCount == items.count - 1, pager.hasMore, !pager.isLoading { pager.loadMore() } }
                        }
                    }
                    .padding(.horizontal, gutter).padding(.top, 14)
                    footer
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(rest.enumerated()), id: \.element.id) { i, s in
                            VStack(spacing: 0) {
                                if i > 0 { Hairline() }
                                RankListRow(series: s, rank: i + topCount + 1)
                            }
                            .onAppear { if i + topCount == items.count - 1, pager.hasMore, !pager.isLoading { pager.loadMore() } }
                        }
                        footer
                    }
                    .padding(.horizontal, gutter).padding(.top, 12)
                }
            }
        }
    }

    // MARK: 筛选找片

    @ViewBuilder private var filterContent: some View {
        if filterPlugins.isEmpty {
            pluginInstallEmpty(
                title: "还没有支持多维筛选的插件",
                message: "安装支持「筛选找片（filterPanel）」能力的插件后即可在此按题材、年份等维度筛选。"
            )
        } else {
            Group {
                if let panel { filterPanel(panel) }
                else if let panelError { ErrorStateView(error: panelError) { Task { await loadPanel(); reload() } } }
                else { DSFilterSkeleton(rows: 4).padding(.horizontal, DS.Space.page) }
            }
            .padding(.top, 22)
            .compatOnFrameMaxYBelow((floatingHeaderHeight > 0 ? floatingHeaderHeight : 112) + 8, in: .named("category")) { v in
                if v != collapsed { collapsed = v }
            }
            if let e = pager.error, pager.items.isEmpty {
                ErrorStateView(error: e) { reload() }.padding(.top, 24)
            } else if panel != nil, pager.items.isEmpty, !pager.isLoading, !pager.hasMore {
                // 筛选加载完无结果：空状态 + 重试（放宽条件在上方筛选面板里调）。
                DSEmptyState(
                    "还没有符合条件的影片",
                    systemImage: "line.3.horizontal.decrease.circle",
                    message: "试试放宽题材、年份等筛选条件，或点「重置」查看全部。",
                    actionTitle: "重试"
                ) { reload() }
                .padding(.top, 24)
            } else if panel != nil {
                let items = pager.items
                LazyVGrid(columns: cols, spacing: 16) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, s in
                        PosterCellView(series: s, subtitle: DS.genres(s) ?? DS.heat(s))
                            .onAppear { if i == items.count - 1, pager.hasMore, !pager.isLoading { pager.loadMore() } }
                    }
                    if pager.isLoading { skeletonCells(items.isEmpty ? layout.posterCols * 2 : layout.posterCols) }
                }
                .padding(.horizontal, layout.pagePadding).padding(.top, 16)
                footer
            }
        }
    }

    private func pluginInstallEmpty(title: String, message: String) -> some View {
        VStack(spacing: 16) {
            DSEmptyState(title, systemImage: "puzzlepiece.extension", message: message)
            NavigationLink(value: Route.plugins) {
                PillButtonLabel(title: "前往插件管理")
            }
            .buttonStyle(PressScale())
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 56)
    }

    private func filterPanel(_ p: HGPanel) -> some View {
        let genreRow = p.rows.first { $0.type == "genre" }
        return VStack(alignment: .leading, spacing: 0) {
            if let genreRow {
                let options = [HGFilterOption(id: "", name: "全部")] + genreRow.items
                SegmentedTabs(items: options, selection: binding(genreRow, options), label: \.name, idPrefix: "filter.genre")
                    .padding(.trailing, 14).padding(.bottom, 8)
            }
            ForEach(p.rows.filter { $0.type != "genre" }) { row in
                let options = [HGFilterOption(id: "", name: "全部")] + row.items
                HStack(spacing: 6) {
                    Text(row.name).font(.stv(13)).foregroundStyle(STVTheme.tertiary).lineLimit(1)
                        .frame(minWidth: 36, alignment: .leading).fixedSize()
                    if row.prefersDropdown {
                        FilterDropdownPicker(rowName: row.name, options: options, selection: binding(row, options), idPrefix: "filter.\(row.type)")
                            .padding(.trailing, 14)
                    } else {
                        ChipRow(items: options, selection: binding(row, options), label: \.name, neutral: { $0.id.isEmpty }, leading: 0,
                                idPrefix: "filter.\(row.type)")
                    }
                }
                .frame(height: 44)
            }
            summary(p)
        }
        .padding(.top, 14).padding(.leading, 14)
        .dsCard(DS.Radius.lg)
        .padding(.horizontal, DS.Space.page)
    }

    private struct Pick: Identifiable, Hashable { let type: String; let name: String; var id: String { type } }

    private func picks(_ p: HGPanel) -> [Pick] {
        let order = p.rows.map(\.type)
        return order.compactMap { t in
            guard let id = selected[t], !id.isEmpty else { return nil }
            let name = p.rows.first { $0.type == t }?.items.first { $0.id == id }?.name ?? selectedNames[t] ?? ""
            return name.isEmpty ? nil : Pick(type: t, name: name)
        }
    }

    private func summary(_ p: HGPanel) -> some View {
        let list = picks(p)
        return HStack(spacing: 7) {
            Text("已选").font(.stv(13)).foregroundStyle(STVTheme.tertiary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    if list.isEmpty {
                        Text("全部剧集").font(.stv(13)).foregroundStyle(STVTheme.tertiary)
                    }
                    ForEach(list) { pk in
                        Button { remove(pk.type) } label: {
                            HStack(spacing: 3) {
                                Text(pk.name).font(.stv(12)).foregroundStyle(STVTheme.text)
                                Image(systemName: "xmark").font(.stv(8, weight: .bold)).foregroundStyle(STVTheme.tertiary)
                            }
                            .padding(.leading, 9).padding(.trailing, 6).frame(height: 24)
                            .background(Capsule().fill(STVTheme.glass))
                        }
                        .buttonStyle(PressScale())
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                        .accessibilityIdentifier("filter.pick.\(pk.name)")
                    }
                }
                .animation(DS.select, value: list)
            }
            .compatScrollBounceBasedOnSize(axes: .horizontal)
            Button { resetAll() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.counterclockwise").font(.stv(12, weight: .semibold))
                    Text("重置").font(.stv(13, weight: .semibold))
                }
                .foregroundStyle(STVTheme.accent)
                .frame(height: 44).contentShape(Rectangle())
            }
            .buttonStyle(PressScale())
            .opacity(list.isEmpty ? 0.4 : 1)
            .disabled(list.isEmpty)
            .accessibilityIdentifier("filter.reset")
        }
        .padding(.trailing, 14)
        .frame(height: 48)
        .overlay(alignment: .top) { Hairline() }
        .padding(.top, 6)
    }

    private func stickyBar(expand: @escaping () -> Void) -> some View {
        let list = panel.map(picks) ?? []
        return HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease").font(.stv(15, weight: .semibold)).foregroundStyle(STVTheme.accent).accessibilityHidden(true)
            Text(list.isEmpty ? "全部剧集" : list.map(\.name).joined(separator: " · "))
                .font(.stv(15, weight: .semibold)).foregroundStyle(STVTheme.text).lineLimit(1)
            if !list.isEmpty {
                Text("\(list.count)").font(.stv(11, weight: .bold)).foregroundStyle(STVTheme.onAccent)
                    .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
                    .background(Capsule().fill(STVTheme.accent))
            }
            Spacer(minLength: 0)
            Button(action: expand) {
                HStack(spacing: 2) {
                    Text("展开").font(.stv(13))
                    Image(systemName: "chevron.down").font(.stv(10, weight: .semibold))
                }
                .foregroundStyle(STVTheme.secondary)
                .padding(.leading, 12).padding(.trailing, 8).frame(height: 32)
                .background(Capsule().fill(STVTheme.glass))
                .contentShape(Capsule().inset(by: -6))
            }
            .buttonStyle(PressScale())
            .accessibilityIdentifier("filter.expand")
        }
        .padding(.leading, 16).padding(.trailing, 8)
        .frame(height: 48)
        .dsBar(24)
        .padding(.horizontal, DS.Space.md).padding(.top, 2)
        .accessibilityIdentifier("filter.sticky")
    }

    @ViewBuilder private var footer: some View {
        // 条数 ≤ topCount 时 rest 为空、末行 onAppear 永不触发，分页停滞；
        // footer 本身作续拉触发点（短页自动续拉到满屏或无更多）。
        Color.clear.frame(height: 1)
            .onAppear { if pager.hasMore, !pager.isLoading, !pager.items.isEmpty { pager.loadMore() } }
        if let e = pager.error, !pager.items.isEmpty {
            PagerErrorFooter(error: e) { pager.retry() }
        } else if !pager.hasMore && !pager.isLoading && !pager.items.isEmpty {
            Text("没有更多了").font(.stv(12)).foregroundStyle(STVTheme.tertiary).frame(maxWidth: .infinity).padding(.vertical, 18)
        }
    }

    private func skeletonCells(_ n: Int) -> some View {
        ForEach(0..<n, id: \.self) { _ in
            DSSkeletonCard(aspect: DS.Poster.aspect)
        }
    }

    @Environment(\.layoutMetrics) private var layout
    private var cols: [GridItem] { layout.posterGridItems(spacing: DS.Space.s10, alignment: .top) }

    // MARK: Data

    private func binding(_ row: HGFilterRow, _ options: [HGFilterOption]) -> Binding<HGFilterOption> {
        Binding(get: { options.first { $0.id == (selected[row.type] ?? "") } ?? options[0] },
                set: { option in select(option, dimension: row.type) })
    }

    private func select(_ option: HGFilterOption, dimension: String) {
        if dimension == "genre" {
            // 选剧种不再静默清其他维度（收敛批6）：只改 genre，其余维度
            // 在新 panel 里仍有效的保留，失效的修剪并 toast 明说。
            if option.id.isEmpty {
                selected["genre"] = nil
                selectedNames["genre"] = nil
            } else {
                selected["genre"] = option.id
                selectedNames["genre"] = option.name
            }
            Task { await loadPanel(); reload() }
        } else {
            selected[dimension] = option.id
            selectedNames[dimension] = option.id.isEmpty ? nil : option.name
            reload()
        }
    }

    private func remove(_ type: String) {
        if type == "genre" { select(HGFilterOption(id: "", name: "全部"), dimension: "genre") }
        else { withAnimation(DS.select) { selected[type] = nil; selectedNames[type] = nil }; reload() }
    }

    private func resetAll() {
        withAnimation(DS.select) { selected = [:]; selectedNames = [:] }
        Task { await loadPanel(); reload() }
    }

    private func ensureInitialized() async {
        // revision 每次 bump（warm 写缓存等）都会重跑这里；只有插件选择真的变化时
        // 才走 onChange 的重置路径，否则不重复请求、不重置 pager。
        if mode == .filter {
            if let fp = activeFilterPlugin, selectedFilterPluginID != fp.id {
                selectedFilterPluginID = fp.id   // onChange 负责 loadPanel + reload
                return
            }
            if panel == nil { await loadPanel() }
            if pager.items.isEmpty { reload() }
        } else {
            if let rp = activeRankPlugin, selectedRankPluginID != rp.id {
                selectedRankPluginID = rp.id     // onChange 负责 warm + reload
                return
            }
            await warmCategoriesAndReload()
        }
    }

    private func warmCategoriesAndReload() async {
        guard let p = activeRankPlugin else { return }
        if p.cachedCategories.isEmpty {
            // 同一插件的 warm 只跑一份：写缓存 bump revision 会重跑 ensure，
            // 此前一次操作能打出 2–3 轮相同请求。
            guard warmingPluginID != p.id else { return }
            warmingPluginID = p.id
            warmingHome = true
            let prov = JSVideoProvider(source: .plugin(p.id))
            _ = try? await prov.list(SiteCategory(id: JSVideoProvider.homeID, title: "推荐", path: JSVideoProvider.homeID), page: 1)
            if warmingPluginID == p.id { warmingPluginID = nil; warmingHome = false }
            guard activeRankPlugin?.id == p.id, mode == .rank else { return }
        }
        let groups = rankGroups
        if !groups.isEmpty && !groups.contains(selectedGroup) {
            selectedGroup = groups[0]
        }
        if let first = visibleRankSubs.first, !visibleRankSubs.contains(where: { $0.id == selectedCatID }) {
            selectedCatID = first.id
        }
        reload()
    }

    /// 下拉刷新：绕过签名去重强制重拉当前榜单/筛选，并等首屏结束。
    private func forceRefresh() async {
        lastReloadSignature = ""
        if mode == .filter {
            await loadPanel(force: true)
        }
        reload()
        await pager.waitUntilIdle()
    }

    private func loadPanel(force: Bool = false) async {
        guard let p = activeFilterPlugin else { panel = nil; return }
        let selectedGenre = selected["genre"] ?? ""
        // 同插件同剧种的重复调用（revision 重跑）直接合并；换剧种仍走 generation 竞态保护。
        let key = "\(p.id)|\(selectedGenre)"
        guard force || panelLoadingKey != key else { return }
        panelLoadingKey = key
        defer { if panelLoadingKey == key { panelLoadingKey = nil } }
        panelGeneration += 1
        let generation = panelGeneration
        panelError = nil
        do {
            let fresh = try await JSVideoProvider(source: .plugin(p.id)).filterPanel(genre: selectedGenre)
            guard generation == panelGeneration, selectedGenre == (selected["genre"] ?? "") else { return }
            withAnimation(DS.panel) { panel = fresh }
            pruneInvalidSelections(panel: fresh)
            // panel 迟到时补 reload：并发 ensure 先 reload 因 panel==nil 返回后无人再触发会空白卡死。
            if mode == .filter, pager.items.isEmpty, !pager.isLoading { reload() }
        } catch { if generation == panelGeneration { panelError = error } }
    }

    /// 新 panel 下修剪失效维度（剧种切换后年份/地区等选项可能不存在）：
    /// 只删确实失效的，并 toast 明说删了什么，不静默。
    private func pruneInvalidSelections(panel fresh: HGPanel) {
        var removed: [String] = []
        for (type, value) in selected where type != "genre" && !value.isEmpty {
            let row = fresh.rows.first { $0.type == type }
            let valid = row.map { $0.items.contains { $0.id == value } } ?? false
            if !valid {
                removed.append(row?.name ?? selectedNames[type] ?? type)
                selected[type] = nil
                selectedNames[type] = nil
            }
        }
        if !removed.isEmpty {
            toast = "新剧种下「\(removed.joined(separator: "、"))」选项不可用，已移除"
        }
    }

    private func reload() {
        // 同签名且已有内容/正在加载时不重复重置：revision bump、group+cat 双 onChange
        // 都会连发 reload，此前每次都闪骨架、丢滚动并多打一轮请求。
        // 空结果/错误时放行，保证重试按钮有效。
        let signature: String
        if mode == .rank {
            signature = "rank|\(activeRankPlugin?.id ?? "")|\(activeRankCategory?.id ?? "")"
        } else {
            signature = "filter|\(activeFilterPlugin?.id ?? "")|\(selected.values.filter { !$0.isEmpty }.sorted().joined(separator: ","))"
        }
        if signature == lastReloadSignature, pager.error == nil,
           !pager.items.isEmpty || pager.isLoading { return }
        if mode == .rank {
            guard let p = activeRankPlugin else { return }
            lastReloadSignature = signature
            let prov = JSVideoProvider(source: .plugin(p.id))
            if let cat = activeRankCategory {
                let sc = SiteCategory(id: cat.id, title: cat.name, path: cat.id, isRank: cat.isRank, group: cat.group)
                pager.reset { prev, seen in try await prov.listBoard(sc, prev: prev, seenIds: seen.map(\.seriesId)) }
            } else {
                let homeCat = SiteCategory(id: JSVideoProvider.homeID, title: "推荐", path: JSVideoProvider.homeID)
                pager.reset { prev, _ in try await prov.list(homeCat, page: max(1, prev.nextOffset ?? 1)) }
            }
        } else {
            guard let p = activeFilterPlugin, panel != nil else { return }
            lastReloadSignature = signature
            let ids = selected.values.filter { !$0.isEmpty }.sorted()
            let prov = JSVideoProvider(source: .plugin(p.id))
            pager.reset { prev, seen in
                try await prov.filteredList(filterIds: ids, offset: prev.nextOffset ?? 0, sessionId: prev.sessionId, seenIds: seen.map(\.seriesId))
            }
        }
    }
}

extension HGFilterRow {
    /// Year dimensions carry 15–30+ numeric values that are tedious to swipe horizontally; use a native dropdown menu.
    var prefersDropdown: Bool {
        type == "year" || name.contains("年份") || name.contains("年代")
    }
}

struct FilterDropdownPicker: View {
    let rowName: String
    let options: [HGFilterOption]
    @Binding var selection: HGFilterOption
    var idPrefix: String = "filter.dropdown"

    private func title(for opt: HGFilterOption) -> String {
        opt.id.isEmpty ? "全部\(rowName)" : opt.name
    }

    var body: some View {
        let isAll = selection.id.isEmpty
        HStack(spacing: 6) {
            Menu {
                ForEach(options) { opt in
                    Button {
                        DS.tick()
                        selection = opt
                    } label: {
                        if opt.id == selection.id {
                            Label(title(for: opt), systemImage: "checkmark")
                        } else {
                            Text(title(for: opt))
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(title(for: selection))
                        .font(.stv(DS.FontSize.chip, weight: isAll ? .medium : .semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.stv(11, weight: .semibold))
                        .opacity(0.75)
                }
                .foregroundStyle(isAll ? STVTheme.text : STVTheme.onAccent)
                .padding(.horizontal, DS.Space.md)
                .frame(height: 30)
                .background(Capsule().fill(isAll ? STVTheme.glass : STVTheme.accent))
                .contentShape(Capsule())
            }
            .accessibilityIdentifier("\(idPrefix).dropdown")

            if !isAll, let allOpt = options.first {
                Button {
                    DS.tick()
                    selection = allOpt
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.stv(15))
                        .foregroundStyle(STVTheme.tertiary)
                        .frame(width: 26, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScale())
                .accessibilityLabel("清除\(rowName)")
            }
            Spacer(minLength: 0)
        }
    }
}
