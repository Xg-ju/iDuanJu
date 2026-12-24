import Combine
import SwiftUI

/// Shared inline reorder list for Home sources:
/// Row bodies never attach Drag/LongPress gestures so parent ScrollViews always scroll cleanly;
/// reordering uses 1-tap ↑ / ↓ / 置顶 buttons or the dedicated trailing ≡ drag handle.
struct HomeSourceOrderRows: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.stvCardOpacity) private var cardOpacity
    let sources: [HomeSource]
    let onChange: ([HomeSource]) -> Void
    var onPinToTop: ((HomeSource) -> Void)? = nil
    var onHideFromHome: ((HomeSource) -> Void)? = nil
    var onDraggingChange: ((Bool) -> Void)? = nil

    @State private var draggingKey: String? = nil
    @State private var dragAnchorY: CGFloat = 0
    @State private var dragAnchorSet = false
    @State private var dragOffsetY: CGFloat = 0
    private let rowHeight: CGFloat = 50

    var body: some View {
        VStack(spacing: 0) {
            ForEach(sources, id: \.id) { item in
                let idx = sources.firstIndex(where: { $0.id == item.id }) ?? 0
                let isDragging = draggingKey == item.key
                HStack(spacing: 8) {
                    Text("\(idx + 1)")
                        .dsFont(12, .bold, relativeTo: .caption)
                        .foregroundStyle(isDragging || idx == 0 ? STVTheme.accent : STVTheme.tertiary)
                        .frame(width: 24, alignment: .center)
                    Text(item.label)
                        .dsFont(15, isDragging ? .bold : .medium, relativeTo: .body)
                        .foregroundStyle(isDragging ? STVTheme.accent : STVTheme.text)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if case .site(let s) = item {
                        DSTag(text: s.isLivePlugin ? "直播" : (s.pluginID != nil ? "插件" : "内置"))
                    }
                    Spacer(minLength: 4)
                    if let onHide = onHideFromHome, item.canHideFromHome {
                        Button { onHide(item) } label: {
                            Image(systemName: "eye.slash")
                                .font(.stv(DS.FontSize.chip, weight: .medium))
                                .foregroundStyle(STVTheme.secondary)
                                .frame(width: 32, height: 38).contentShape(Rectangle())
                        }
                        .buttonStyle(PressScale()).accessibilityLabel("从首页收起 \(item.label)")
                    }
                    // Dedicated trailing drag grip (clean direct drag without cluttered ↑/↓/置顶 buttons)
                    Image(systemName: "line.3.horizontal")
                        .font(.stv(15, weight: .semibold))
                        .foregroundStyle(isDragging ? STVTheme.accent : STVTheme.tertiary)
                        .frame(width: 40, height: rowHeight)
                        .contentShape(Rectangle())
                        .highPriorityGesture(
                            DragGesture(minimumDistance: 4, coordinateSpace: .named("homeOrderList"))
                                .onChanged { v in handleDragChanged(item: item, locationY: v.location.y) }
                                .onEnded { _ in finishDrag() }
                        )
                        .accessibilityLabel("拖动排序 \(item.label)")
                }
                .padding(.leading, 12).padding(.trailing, 6)
                .frame(height: rowHeight)
                .background(
                    RoundedRectangle(cornerRadius: isDragging ? 14 : 0, style: .continuous)
                        .fill(isDragging ? STVTheme.card(opacity: cardOpacity) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                        .strokeBorder(isDragging ? STVTheme.accent.opacity(0.85) : Color.clear, lineWidth: 1.5)
                )
                .overlay(alignment: .bottom) {
                    if !isDragging && idx < sources.count - 1 { Hairline().padding(.leading, 40) }
                }
                .shadow(color: isDragging ? Color.black.opacity(0.24) : .clear, radius: 10, y: 4)
                .scaleEffect(isDragging ? 1.02 : 1.0)
                .offset(y: isDragging ? dragOffsetY : 0)
                .zIndex(isDragging ? 10 : 0)
                .accessibilityAction(named: "置顶") { moveTop(item) }
                .accessibilityAction(named: "上移") { move(item, by: -1) }
                .accessibilityAction(named: "下移") { move(item, by: 1) }
            }
        }
        .coordinateSpace(name: "homeOrderList")
        .dsCard(DS.Radius.lg)
        .onDisappear { finishDrag() }
        .compatOnChange(of: sources.count) { _ in finishDrag() }
    }

    private func handleDragChanged(item: HomeSource, locationY: CGFloat) {
        if draggingKey != item.key || !dragAnchorSet {
            draggingKey = item.key
            dragAnchorY = locationY
            dragAnchorSet = true
            dragOffsetY = 0
            onDraggingChange?(true)
            DS.tick()
            return
        }
        var dy = locationY - dragAnchorY
        guard let curIdx = sources.firstIndex(where: { $0.id == item.id }) else { return }
        if dy > rowHeight * 0.52, curIdx + 1 < sources.count {
            var copy = sources
            copy.swapAt(curIdx, curIdx + 1)
            dragAnchorY += rowHeight
            dy -= rowHeight
            dragOffsetY = dy
            DS.tick()
            withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { onChange(copy) }
        } else if dy < -rowHeight * 0.52, curIdx - 1 >= 0 {
            var copy = sources
            copy.swapAt(curIdx, curIdx - 1)
            dragAnchorY -= rowHeight
            dy += rowHeight
            dragOffsetY = dy
            DS.tick()
            withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { onChange(copy) }
        } else {
            dragOffsetY = dy
        }
    }

    private func finishDrag() {
        onDraggingChange?(false)
        guard draggingKey != nil || dragAnchorSet || dragOffsetY != 0 else { return }
        withAnimation(DS.motion(DS.select, reduce: reduceMotion)) {
            draggingKey = nil
            dragAnchorSet = false
            dragOffsetY = 0
        }
    }

    private func moveTop(_ item: HomeSource) {
        if let onPin = onPinToTop {
            DS.tick()
            withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { onPin(item) }
            return
        }
        guard let idx = sources.firstIndex(where: { $0.id == item.id }), idx > 0 else { return }
        DS.tick()
        var copy = sources
        let picked = copy.remove(at: idx)
        copy.insert(picked, at: 0)
        withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { onChange(copy) }
    }

    private func move(_ item: HomeSource, by delta: Int) {
        guard let idx = sources.firstIndex(where: { $0.id == item.id }) else { return }
        let target = idx + delta
        guard sources.indices.contains(target) else { return }
        DS.tick()
        var copy = sources
        copy.swapAt(idx, target)
        withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { onChange(copy) }
    }
}

/// Top-bar reorder list supporting both standalone sources and source folders (`HomeTopEntry`),
/// with 1-tap pin-to-top and smooth drag-to-reorder via the trailing ≡ handle.
struct HomeTopEntryOrderRows: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.stvCardOpacity) private var cardOpacity
    let entries: [HomeTopEntry]
    let isUnlocked: (HomeFolder) -> Bool
    let onChange: ([HomeTopEntry]) -> Void
    var onPinToTop: ((HomeTopEntry) -> Void)? = nil
    var onHideSource: ((HomeSource) -> Void)? = nil
    var onDraggingChange: ((Bool) -> Void)? = nil

    @State private var draggingToken: String? = nil
    @State private var dragAnchorY: CGFloat = 0
    @State private var dragAnchorSet = false
    @State private var dragOffsetY: CGFloat = 0
    private let rowHeight: CGFloat = 52

    var body: some View {
        VStack(spacing: 0) {
            ForEach(entries, id: \.token) { entry in
                let idx = entries.firstIndex(where: { $0.token == entry.token }) ?? 0
                let isDragging = draggingToken == entry.token
                HStack(spacing: 8) {
                    Text("\(idx + 1)")
                        .dsFont(12, .bold, relativeTo: .caption)
                        .foregroundStyle(isDragging || idx == 0 ? STVTheme.accent : STVTheme.tertiary)
                        .frame(width: 24, alignment: .center)

                    switch entry {
                    case .folder(let f, let members):
                        let lockedNow = f.locked && !isUnlocked(f)
                        Image(systemName: HomeTopEntry.sfSymbol(for: f.icon, locked: lockedNow))
                            .font(.stv(DS.FontSize.chip, weight: .semibold))
                            .foregroundStyle(STVTheme.accent)
                        Text(f.name)
                            .dsFont(15, isDragging ? .bold : .semibold, relativeTo: .body)
                            .foregroundStyle(isDragging ? STVTheme.accent : STVTheme.text)
                            .lineLimit(1)
                            .layoutPriority(1)
                        DSTag(text: lockedNow ? "隐私锁 · \(members.count)" : "文件夹 · \(members.count)")
                    case .source(let item):
                        Text(item.label)
                            .dsFont(15, isDragging ? .bold : .medium, relativeTo: .body)
                            .foregroundStyle(isDragging ? STVTheme.accent : STVTheme.text)
                            .lineLimit(1)
                            .layoutPriority(1)
                        if case .site(let s) = item {
                            DSTag(text: s.isLivePlugin ? "直播" : (s.pluginID != nil ? "插件" : "内置"))
                        }
                    }

                    Spacer(minLength: 4)

                    if idx > 0 {
                        Button { moveTop(entry) } label: {
                            Image(systemName: "arrow.up.to.line")
                                .font(.stv(12, weight: .semibold))
                                .foregroundStyle(STVTheme.secondary)
                                .frame(width: 30, height: 38).contentShape(Rectangle())
                        }
                        .buttonStyle(PressScale())
                        .accessibilityLabel("置顶 \(entryLabel(entry))")
                    }

                    if case .source(let item) = entry, let onHide = onHideSource, item.canHideFromHome {
                        Button { onHide(item) } label: {
                            Image(systemName: "eye.slash")
                                .font(.stv(DS.FontSize.chip, weight: .medium))
                                .foregroundStyle(STVTheme.secondary)
                                .frame(width: 32, height: 38).contentShape(Rectangle())
                        }
                        .buttonStyle(PressScale())
                        .accessibilityLabel("从首页收起 \(item.label)")
                    }

                    Image(systemName: "line.3.horizontal")
                        .font(.stv(15, weight: .semibold))
                        .foregroundStyle(isDragging ? STVTheme.accent : STVTheme.tertiary)
                        .frame(width: 40, height: rowHeight)
                        .contentShape(Rectangle())
                        .highPriorityGesture(
                            DragGesture(minimumDistance: 4, coordinateSpace: .named("homeTopOrderList"))
                                .onChanged { v in handleDragChanged(entry: entry, locationY: v.location.y) }
                                .onEnded { _ in finishDrag() }
                        )
                        .accessibilityLabel("拖动排序 \(entryLabel(entry))")
                }
                .padding(.leading, 12).padding(.trailing, 6)
                .frame(height: rowHeight)
                .background(
                    RoundedRectangle(cornerRadius: isDragging ? 14 : 0, style: .continuous)
                        .fill(isDragging ? STVTheme.card(opacity: cardOpacity) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                        .strokeBorder(isDragging ? STVTheme.accent.opacity(0.85) : Color.clear, lineWidth: 1.5)
                )
                .overlay(alignment: .bottom) {
                    if !isDragging && idx < entries.count - 1 { Hairline().padding(.leading, 40) }
                }
                .shadow(color: isDragging ? Color.black.opacity(0.24) : .clear, radius: 10, y: 4)
                .scaleEffect(isDragging ? 1.02 : 1.0)
                .offset(y: isDragging ? dragOffsetY : 0)
                .zIndex(isDragging ? 10 : 0)
                .accessibilityAction(named: "置顶") { moveTop(entry) }
                .accessibilityAction(named: "上移") { move(entry, by: -1) }
                .accessibilityAction(named: "下移") { move(entry, by: 1) }
            }
        }
        .coordinateSpace(name: "homeTopOrderList")
        .dsCard(DS.Radius.lg)
        .onDisappear { finishDrag() }
        .compatOnChange(of: entries.count) { _ in finishDrag() }
    }

    private func entryLabel(_ entry: HomeTopEntry) -> String {
        switch entry {
        case .folder(let f, _): return f.name
        case .source(let s): return s.label
        }
    }

    private func handleDragChanged(entry: HomeTopEntry, locationY: CGFloat) {
        if draggingToken != entry.token || !dragAnchorSet {
            draggingToken = entry.token
            dragAnchorY = locationY
            dragAnchorSet = true
            dragOffsetY = 0
            onDraggingChange?(true)
            DS.tick()
            return
        }
        var dy = locationY - dragAnchorY
        guard let curIdx = entries.firstIndex(where: { $0.token == entry.token }) else { return }
        if dy > rowHeight * 0.52, curIdx + 1 < entries.count {
            var copy = entries
            copy.swapAt(curIdx, curIdx + 1)
            dragAnchorY += rowHeight
            dy -= rowHeight
            dragOffsetY = dy
            DS.tick()
            withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { onChange(copy) }
        } else if dy < -rowHeight * 0.52, curIdx - 1 >= 0 {
            var copy = entries
            copy.swapAt(curIdx, curIdx - 1)
            dragAnchorY -= rowHeight
            dy += rowHeight
            dragOffsetY = dy
            DS.tick()
            withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { onChange(copy) }
        } else {
            dragOffsetY = dy
        }
    }

    private func finishDrag() {
        onDraggingChange?(false)
        guard draggingToken != nil || dragAnchorSet || dragOffsetY != 0 else { return }
        withAnimation(DS.motion(DS.select, reduce: reduceMotion)) {
            draggingToken = nil
            dragAnchorSet = false
            dragOffsetY = 0
        }
    }

    private func moveTop(_ entry: HomeTopEntry) {
        if let onPin = onPinToTop {
            DS.tick()
            withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { onPin(entry) }
            return
        }
        guard let idx = entries.firstIndex(where: { $0.token == entry.token }), idx > 0 else { return }
        DS.tick()
        var copy = entries
        let picked = copy.remove(at: idx)
        copy.insert(picked, at: 0)
        withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { onChange(copy) }
    }

    private func move(_ entry: HomeTopEntry, by delta: Int) {
        guard let idx = entries.firstIndex(where: { $0.token == entry.token }) else { return }
        let target = idx + delta
        guard entries.indices.contains(target) else { return }
        DS.tick()
        var copy = entries
        copy.swapAt(idx, target)
        withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { onChange(copy) }
    }
}

/// Stable-identity wrapper so lazy mounting never alters the pager cell's outer view type.
struct HomePageSlot: View {
    let source: HomeSource
    let mounted: Bool
    let isPrimary: Bool
    @Binding var tab: HomeTab
    var body: some View {
        ZStack {
            if mounted {
                HomePage(source: source, isPrimary: isPrimary, tab: $tab)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Built only when the pager reaches it: 频道 / 漫画 / 小说 load their stores from disk on first use, and constructing those
/// views together with the header used to do all of that at launch.
struct HomePage: View {
    let source: HomeSource
    let isPrimary: Bool
    @Binding var tab: HomeTab
    var body: some View {
        switch source {
        case .discoverEmpty: HomePluginsEmptyPage()
        case .channels: ChannelFeedView(embedded: true)
        case .manga: MangaHomeView(embedded: true)
        case .novel: NovelHomeView(embedded: true)
        default: HomeFeedPage(source: source, isPrimary: isPrimary, tab: $tab)
        }
    }
}

struct HomePluginsEmptyPage: View {
    @Environment(\.homeHeader) private var header
    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                DSEmptyState(
                    "暂未安装片源插件",
                    systemImage: "puzzlepiece.extension",
                    message: "App 保持纯净，不内置第三方片源与插件。你可以导入外部 .idjplugin 插件包、添加订阅，或向右滑动使用频道、漫画与小说。"
                )
                NavigationLink(value: Route.plugins) {
                    PillButtonLabel(title: "前往安装插件")
                }
                .buttonStyle(PressScale())
                NavigationLink(value: Route.webdav) {
                    Text("从 PC / 手机备份还原 (.idjbackup)")
                        .dsFont(14, .semibold)
                        .foregroundStyle(STVTheme.accent)
                        .padding(.horizontal, DS.Space.page).padding(.vertical, 10)
                        .background(STVTheme.accentSoft, in: Capsule())
                }
                .buttonStyle(PressScale())
            }
            .frame(maxWidth: .infinity)
            .padding(.top, max(header.rest?.inset ?? 110, 110) + 48)
            .padding(.horizontal, DS.Space.xxl)
            .padding(.bottom, max(header.tabBar, 80) + DS.Space.pageBottom)
        }
        .scrollIndicators(.hidden)
    }
}

/// One source page: secondary board chips → hero → real board sections. Vertical scroll inside a horizontal pager.
struct HomeFeedPage: View {
    let source: HomeSource
    let isPrimary: Bool
    @Binding var tab: HomeTab
    @ObservedObject private var boardCache = BoardCache.shared
    @State private var legacyChannels: [HuangguoChannel] = []
    @State private var legacyError: Error?
    /// 旧版频道列表已成功拉过一次：拉完仍为空走空状态，而不是永久骨架。
    @State private var legacyLoaded = false
    /// 现在的频道列表是在哪个榜单缓存版本下拉到的；版本变了就要重取。
    @State private var legacyRevision = -1
    @Environment(\.layoutMetrics) private var layout
    private var gutter: CGFloat { layout.pagePadding }
    /// DEBUG `STV_HOME_SCROLL=bottom` opens the feed scrolled to the end (simulator screenshots).
    private static var debugAnchor: UnitPoint? {
        #if DEBUG
        if ProcessInfo.processInfo.environment["STV_HOME_SCROLL"] == "bottom" { return .bottom }
        #endif
        return nil
    }

    var body: some View {
        if case .site(let src) = tab {
            if let pid = src.pluginID {
                PluginEditorialFeed(source: src, pluginID: pid, isPrimary: isPrimary)
            } else {
                rankFeed
            }
        } else {
            rankFeed
        }
    }

    private var rankFeed: some View {
        let boards = self.boards
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if source.subs.count > 1 { subChips } else if case .site = source { boardChips(boards) }
                if tab == .actorRank {
                    ActorRankList().padding(.vertical, 16)
                } else {
                    // Lazy: boards below the fold are neither built nor requested until they are scrolled to.
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if let first = boards.first { HomeHeroSection(feed: BoardCache.shared.feed(first), board: first).id(first.id) }
                        if source == .hongguo { HomeContinueSection() }
                        sections(boards)
                    }
                    .id(boardCache.revision)
                }
            }
            .padding(.bottom, DS.Space.pageBottom)
            .compatScrollContent()
        }
        .scrollIndicators(.hidden)
        .compatDefaultScrollAnchor(Self.debugAnchor)
        .accessibilityIdentifier("home.page.\(source.label)")
        .homePageInset()
        .refreshable {
            if tab == .actorRank { await ActorRankStore.shared.reload() } else {
                await withTaskGroup(of: Void.self) { group in
                    for board in boards {
                        group.addTask { await BoardCache.shared.feed(board).loadAndWait() }
                    }
                }
            }
        }
        .task(id: legacyReloadKey) { await reloadLegacyIfStale() }
    }

    /// ui-redesign 10: secondary boards are the same segmented control as 找剧.
    private var subChips: some View {
        SegmentedTabs(items: source.subs, selection: $tab, label: \.subLabel, idPrefix: "home.sub")
            .padding(.horizontal, gutter)
            .padding(.top, 8)
    }

    /// Long-video site pages: same chip row height as 红果/黄果 (top never jumps); each chip opens that board.
    private func boardChips(_ boards: [BoardSpec]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                ForEach(Array(boards.enumerated()), id: \.element.id) { i, b in
                    NavigationLink(value: Route.board(b)) { Text(b.title) }
                    .buttonStyle(ToneChipStyle(on: false, neutral: true)) // 导航入口无选中态，首个不高亮冒充当前
                    .accessibilityIdentifier("home.sub.\(b.title)")
                }
            }.padding(.horizontal, gutter).padding(.vertical, 5)
        }
        .frame(height: 42)
        .compatScrollBounceBasedOnSize(axes: .horizontal)
        .mask(FadeMask())
        .padding(.top, 8)
    }

    // MARK: Data

    private var boards: [BoardSpec] {
        switch tab {
        case .hongguo(let g): g.subs.map { BoardSpec(kind: .hongguo(g, $0)) }
        case .huangguo(.ai): HuangguoClient.aiChannels.map { BoardSpec(kind: .huangguo($0)) }
        case .huangguo(.video): HuangguoClient.videoChannels.map { BoardSpec(kind: .huangguo($0)) }
        case .huangguo(.legacy): legacyChannels.map { BoardSpec(kind: .huangguo($0)) }
        case .site(let s): (Sites.provider(s)?.categories ?? []).map { BoardSpec(kind: .site(s, $0)) }
        case .actorRank: []
        }
    }

    @ViewBuilder private func sections(_ boards: [BoardSpec]) -> some View {
        if case .huangguo(.legacy) = tab, legacyChannels.isEmpty {
            if let legacyError { ErrorStateView(error: legacyError) { Task { await loadLegacy() } } }
            else if legacyLoaded {
                DSEmptyState(
                    "暂无频道",
                    systemImage: "rectangle.stack",
                    message: "旧版频道列表暂时为空，稍后重试，或切换其他榜单看看。",
                    actionTitle: "重试"
                ) { Task { await loadLegacy() } }
                .padding(.top, 24)
            }
            else { HomeCardsSkeleton(landscape: false).padding(.horizontal, gutter).padding(.top, 24) }
        } else {
            let landscape: Bool = { if case .site(let s) = tab { return s.isLongVideo } else { return false } }()
            ForEach(Array(boards.enumerated()), id: \.element.id) { n, b in
                HomeBoardSection(feed: BoardCache.shared.feed(b), board: b, skip: n == 0 ? HomeHeroSection.count : 0, landscape: landscape) {
                    boards.forEach { BoardCache.shared.feed($0).load(force: true) }
                }
                .padding(.top, 24)
            }
        }
    }

    /// 榜单缓存版本一变（例如同步恢复改了本机数据），已缓存的频道列表和错误状态都必须作废。
    private var legacyReloadKey: String { "\(tab)-\(boardCache.revision)" }

    private func reloadLegacyIfStale() async {
        guard case .huangguo(.legacy) = tab else { return }
        guard legacyChannels.isEmpty || legacyRevision != boardCache.revision else { return }
        legacyError = nil
        await loadLegacy()
        legacyRevision = boardCache.revision
    }

    private func loadLegacy() async {
        legacyLoaded = false
        do {
            legacyChannels = try await HuangguoClient.shared.legacyChannels()
            legacyError = nil
            legacyLoaded = true
        } catch { legacyError = error }
    }
}

/// Hero of the first board; observes that board only.
private struct HomeHeroSection: View {
    static let count = 5
    @ObservedObject var feed: BoardFeed
    let board: BoardSpec
    @State private var index = 0
    @Environment(\.layoutMetrics) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let picks = Array(feed.items.prefix(Self.count))
        let gutter = layout.pagePadding
        let skelH: CGFloat = layout.tier == .expanded ? 286 : (layout.tier == .medium ? 228 : 177)
        Group {
            if !picks.isEmpty {
                PosterHero(board: board.title, picks: picks, index: $index)
                    .padding(.horizontal, gutter).padding(.top, layout.useRail ? 10 : 16)
                    .transition(.opacity)
            } else if feed.error != nil {
                // 错误态由下方首榜分区的 ErrorStateView 呈现，hero 不再叠一份。
                EmptyView()
            } else if case .loaded = feed.state, !feed.isLoading {
                // 加载完是空数组：走空状态 + 重试，不再永久闪骨架（重试时 isLoading 回到骨架给反馈）。
                DSEmptyState(
                    "「\(board.title)」暂无内容",
                    systemImage: "rectangle.stack",
                    message: "这个榜单暂时没有可展示的剧集，稍后重试，或切换其他榜单看看。",
                    actionTitle: "重试"
                ) { feed.load(force: true) }
                .padding(.top, layout.useRail ? 10 : 16)
            } else {
                ShimmerBlock(corner: layout.tier == .compact ? 22 : 24).frame(height: skelH)
                    .overlay { DSSpinner(size: 26) }
                    .padding(.horizontal, gutter).padding(.top, layout.useRail ? 10 : 16)
            }
        }
        .animation(DS.motion(.easeOut(duration: 0.25), reduce: reduceMotion), value: picks.isEmpty)
        .onAppear { feed.load() }
    }
}

/// Watch history lives in its own view: playback writes progress every few seconds, which must not re-render the feed.
private struct HomeContinueSection: View {
    @ObservedObject private var library = LibraryStore.shared
    // Continue-watching visibility also depends on the session lock. Observe it so a
    // background relock immediately recomputes the list when the app returns.
    @ObservedObject private var sourceGate = SourceGate.shared
    @ObservedObject private var theme = AppThemeStore.shared

    var body: some View {
        let _ = sourceGate.revision
        let items = Array(library.continueWatching.prefix(10))
        if theme.showHomeContinue, !items.isEmpty { HomeContinueRow(items: items).padding(.top, 24) }
    }
}

/// One board: shelf, skeleton or inline error.
private struct HomeBoardSection: View {
    @ObservedObject var feed: BoardFeed
    let board: BoardSpec
    /// Items already shown by the hero above.
    let skip: Int
    let landscape: Bool
    let reloadAll: () -> Void
    @State private var verify: VerifyTarget?
    @Environment(\.layoutMetrics) private var layout

    var body: some View {
        Group {
            if let e = feed.error {
                if skip > 0 {
                    ErrorStateView(error: e, retry: reloadAll)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        HomeShelf(title: board.title, note: nil, items: [], more: board)
                        HStack(spacing: 10) {
                            Text(e.verifyTarget != nil ? "需要站点验证" : "加载失败").dsFont(13, relativeTo: .footnote).foregroundStyle(STVTheme.secondary)
                            Spacer(minLength: 0)
                            if let t = e.verifyTarget { Button { verify = t } label: { MiniButtonLabel(title: "去验证") } }
                            Button {
                                CFSolver.shared.resetCooldown()
                                PluginVerifyHost.shared.clearCooldown(for: e.verifyTarget?.source.pluginID)
                                feed.load(force: true)
                            } label: { MiniButtonLabel(title: "重试") }
                        }
                        .buttonStyle(PressScale())
                        .padding(.horizontal, layout.pagePadding)
                    }
                }
            } else if case .loaded(let items) = feed.state {
                // 第一个榜单一律跳过 hero 里已展示的剧；平板端首榜展开为无框整行海报矩阵（列数按标准海报宽反推），避免第二行大面积空位。
                let isTabletMatrix = layout.tier != .compact && skip > 0 && !landscape
                let rem = Array(items.dropFirst(skip))
                let shown: [HGSeries] = {
                    if isTabletMatrix {
                        let cols = layout.posterCols
                        let fullRows = (rem.count / cols) * cols
                        let count = fullRows > 0 ? min(fullRows, cols * 2) : cols
                        return Array(rem.prefix(count))
                    }
                    return Array(rem.prefix(layout.tier == .compact ? 12 : 16))
                }()
                if shown.isEmpty {
                    // 首榜（skip > 0）的空态/全部剧集已由 hero 呈现，不再留一个空货架标题；
                    // 其余榜单加载完为空时给一行紧凑空状态 + 重试，区分于加载骨架与错误态。
                    if skip == 0, items.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            HomeSectionHeader(title: board.title, inset: layout.pagePadding)
                            HStack(spacing: 10) {
                                Text(feed.isLoading ? "正在刷新…" : "暂无内容").dsFont(13, relativeTo: .footnote).foregroundStyle(STVTheme.secondary)
                                Spacer(minLength: 0)
                                Button { feed.load(force: true) } label: { MiniButtonLabel(title: "重试") }
                                    .disabled(feed.isLoading)
                                    .opacity(feed.isLoading ? 0.45 : 1)
                            }
                            .buttonStyle(PressScale())
                            .padding(.horizontal, layout.pagePadding)
                        }
                    }
                } else {
                    HomeShelf(title: board.title, note: nil, items: shown, more: board, gridOnTablet: isTabletMatrix)
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HomeSectionHeader(title: board.title, inset: layout.pagePadding)
                    HomeCardsSkeleton(landscape: landscape).padding(.horizontal, layout.pagePadding)
                }
            }
        }
        .onAppear { feed.load() }
        .sheet(item: $verify) { t in
            SiteVerifySheet(target: t) {
                if let pid = t.source.pluginID { PluginVerifyHost.shared.clearCooldown(for: pid) }
                reloadAll()
            }
        }
    }
}

private struct HomeCardsSkeleton: View {
    let landscape: Bool
    @Environment(\.layoutMetrics) private var layout
    var body: some View {
        HStack(alignment: .top, spacing: landscape ? 12 : 10) {
            ForEach(0..<(landscape ? 2 : 3), id: \.self) { _ in
                VStack(alignment: .leading, spacing: 8) {
                    ShimmerBlock().aspectRatio(landscape ? DS.Poster.wideAspect : DS.Poster.aspect, contentMode: .fit)
                    ShimmerBlock(corner: DS.Radius.xs).frame(height: 12).frame(maxWidth: 90)
                }
                .frame(width: landscape ? layout.wideShelfCardWidth : layout.shelfCardWidth)
            }
            Spacer(minLength: 0)
        }
    }
}

/// Protocol-driven editorial sub-tab layout for video/shortdrama plugins (grouped boards + optional 剧星榜).
private enum PluginSubTab: Hashable, Identifiable {
    case group(id: String, label: String, boards: [BoardSpec])
    case actorRank(pluginID: String)

    var id: String {
        switch self {
        case .group(let id, _, _): "grp:" + id
        case .actorRank(let pid): "actor:" + pid
        }
    }
    var label: String {
        switch self {
        case .group(_, let label, _): label
        case .actorRank: "剧星榜"
        }
    }
    var boards: [BoardSpec] {
        if case .group(_, _, let b) = self { return b }
        return []
    }

    static func build(source: DramaSource, pluginID: String, categories: [PluginCategory]) -> [PluginSubTab] {
        guard !categories.isEmpty else { return [] }
        var groups: [(key: String, label: String, boards: [BoardSpec])] = []
        var idxByKey: [String: Int] = [:]

        func appendBoard(groupKey: String, groupLabel: String, board: BoardSpec) {
            if let idx = idxByKey[groupKey] {
                groups[idx].boards.append(board)
            } else {
                idxByKey[groupKey] = groups.count
                groups.append((groupKey, groupLabel, [board]))
            }
        }

        let hasExplicitGroup = categories.contains { ($0.group ?? "").isEmpty == false }
        let dottedCount = categories.filter { $0.name.contains("·") }.count
        let rankCount = categories.filter(\.isRank).count

        if hasExplicitGroup {
            for c in categories {
                let g = (c.group ?? "").trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOr("推荐")
                let tabLabel = g == "全部" ? "全部榜单" : g
                let rawTitle = c.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let shelfTitle = (c.isRank && !rawTitle.hasSuffix("榜") && !rawTitle.hasSuffix("榜单")) ? (rawTitle + "榜") : rawTitle
                let sc = SiteCategory(id: c.id, title: shelfTitle, path: c.id, isRank: c.isRank, group: g)
                appendBoard(groupKey: g, groupLabel: tabLabel, board: BoardSpec(kind: .site(source, sc)))
            }
        } else if dottedCount >= 2 {
            for c in categories {
                let parts = c.name.split(separator: "·", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                let g = parts.count == 2 && !parts[0].isEmpty ? parts[0] : "全部"
                let suffix = parts.count == 2 && !parts[1].isEmpty ? parts[1] : c.name
                let tabLabel = g == "全部" ? "全部榜单" : g
                let prefix = g == "全部" ? "" : g
                let rankSuffix = (c.isRank && !suffix.hasSuffix("榜") && !suffix.hasSuffix("榜单")) ? (suffix + "榜") : suffix
                let shelfTitle = prefix + rankSuffix
                let sc = SiteCategory(id: c.id, title: shelfTitle, path: c.id, isRank: c.isRank, group: g)
                appendBoard(groupKey: g, groupLabel: tabLabel, board: BoardSpec(kind: .site(source, sc)))
            }
        } else if rankCount >= 2 {
            for c in categories where c.isRank {
                let shelfTitle = (c.name.hasSuffix("榜") || c.name.hasSuffix("榜单")) ? c.name : (c.name + "榜")
                let sc = SiteCategory(id: c.id, title: shelfTitle, path: c.id, isRank: true, group: "榜单")
                appendBoard(groupKey: "榜单", groupLabel: "全部榜单", board: BoardSpec(kind: .site(source, sc)))
            }
        }

        guard !groups.isEmpty else { return [] }
        var out: [PluginSubTab] = groups.map { .group(id: $0.key, label: $0.label, boards: $0.boards) }
        if PluginRuntime.supportsCapability(pluginID, "peopleRank") {
            out.append(.actorRank(pluginID: pluginID))
        }
        return out
    }
}

/// Native editorial home layout for plugins: mirrors the built-in segmented tabs + PosterHero + ContinueWatching +
/// horizontal board shelves + optional 剧星榜 when the plugin exposes grouped/ranked boards, and falls back to the
/// upgraded DynamicSiteFeed for flat-category plugins.
private struct PluginEditorialFeed: View {
    let source: DramaSource
    let pluginID: String
    let isPrimary: Bool
    @ObservedObject private var pluginStore = PluginStore.shared
    @ObservedObject private var boardCache = BoardCache.shared
    @State private var selectedTabID = ""
    @State private var bootstrapped = false
    @State private var bootstrapError: Error?
    @Environment(\.layoutMetrics) private var layout
    private var gutter: CGFloat { layout.pagePadding }

    private var cachedCategories: [PluginCategory] {
        pluginStore.plugin(pluginID)?.cachedCategories ?? []
    }

    private var tabs: [PluginSubTab] {
        PluginSubTab.build(source: source, pluginID: pluginID, categories: cachedCategories)
    }

    private var activeTab: PluginSubTab? {
        if let found = tabs.first(where: { $0.id == selectedTabID }) { return found }
        return tabs.first
    }

    var body: some View {
        Group {
            if !tabs.isEmpty, let current = activeTab {
                editorialScroll(tabs: tabs, current: current)
            } else if !bootstrapped && cachedCategories.isEmpty {
                bootstrapSkeleton
            } else if let err = bootstrapError, cachedCategories.isEmpty {
                ScrollView {
                    ErrorStateView(error: err) { Task { await bootstrap(force: true) } }
                        .padding(.top, 40)
                }
                .homePageInset()
            } else {
                DynamicSiteFeed(source: source, isPrimary: isPrimary)
            }
        }
        .task(id: bootstrapTaskKey) {
            await bootstrap(force: cachedCategories.isEmpty)
        }
    }

    /// 插件版本或榜单缓存版本变化时重新走一遍首屏引导：同步恢复换了插件内容也要重取。
    private var bootstrapTaskKey: String {
        let version = pluginStore.plugin(pluginID)?.manifest.version ?? ""
        let updatedAt = pluginStore.plugin(pluginID)?.updatedAt.timeIntervalSince1970 ?? 0
        return "\(pluginID):\(version):\(updatedAt):\(boardCache.revision)"
    }

    private var bootstrapSkeleton: some View {
        let skelH: CGFloat = layout.tier == .expanded ? 286 : (layout.tier == .medium ? 228 : 177)
        return ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                ShimmerBlock(corner: layout.tier == .compact ? 22 : 24)
                    .frame(height: skelH)
                    .padding(.horizontal, gutter)
                    .padding(.top, layout.useRail ? 10 : 16)
                HomeCardsSkeleton(landscape: source.isLongVideo).padding(.horizontal, gutter)
                HomeCardsSkeleton(landscape: source.isLongVideo).padding(.horizontal, gutter)
            }
            .padding(.bottom, DS.Space.pageBottom)
        }
        .scrollIndicators(.hidden)
        .homePageInset()
    }

    private func editorialScroll(tabs: [PluginSubTab], current: PluginSubTab) -> some View {
        let boards = current.boards
        let selection = Binding<PluginSubTab>(
            get: { current },
            set: { selectedTabID = $0.id }
        )
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if tabs.count > 1 {
                    Group {
                        if tabs.count > 4 {
                            ChipRow(items: tabs, selection: selection, label: \.label)
                        } else {
                            SegmentedTabs(items: tabs, selection: selection, label: \.label, idPrefix: "home.sub")
                        }
                    }
                    .padding(.horizontal, gutter)
                    .padding(.top, 8)
                }
                if case .actorRank(let pid) = current {
                    ActorRankList(preferredPluginID: pid)
                        .padding(.vertical, 16)
                } else {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if let first = boards.first {
                            HomeHeroSection(feed: BoardCache.shared.feed(first), board: first).id(first.id)
                        }
                        if isPrimary { HomeContinueSection() }
                        ForEach(Array(boards.enumerated()), id: \.element.id) { n, b in
                            HomeBoardSection(
                                feed: BoardCache.shared.feed(b),
                                board: b,
                                skip: n == 0 ? HomeHeroSection.count : 0,
                                landscape: source.isLongVideo
                            ) {
                                boards.forEach { BoardCache.shared.feed($0).load(force: true) }
                            }
                            .padding(.top, 24)
                        }
                    }
                    .id(boardCache.revision)
                }
            }
            .padding(.bottom, DS.Space.pageBottom)
            .compatScrollContent()
        }
        .scrollIndicators(.hidden)
        .accessibilityIdentifier("home.page.\(source.label)")
        .homePageInset()
        .refreshable {
            if case .actorRank(let pid) = current {
                await ActorRankStore.shared.selectPlugin(pid)
                await ActorRankStore.shared.reload()
            } else {
                await withTaskGroup(of: Void.self) { group in
                    for board in boards {
                        group.addTask { await BoardCache.shared.feed(board).loadAndWait() }
                    }
                }
            }
        }
    }

    private func bootstrap(force: Bool) async {
        if !force && !cachedCategories.isEmpty {
            bootstrapped = true
            return
        }
        bootstrapError = nil
        do {
            let p = try await JSVideoProvider(source: source).list(SiteCategory(id: JSVideoProvider.homeID, title: "推荐", path: JSVideoProvider.homeID), page: 1)
            let built = PluginSubTab.build(source: source, pluginID: pluginID, categories: cachedCategories)
            if let firstBoard = built.first?.boards.first, !p.items.isEmpty {
                BoardCache.shared.feed(firstBoard).seed(p.items)
            }
        } catch {
            if cachedCategories.isEmpty { bootstrapError = error }
        }
        bootstrapped = true
    }
}

/// CMS / flat JS plugin home: every returned category is a selectable module, with PosterHero & ContinueWatching on the default portrait tab.
/// Plugins that declare `filterPanel` also get a native collapsible inline filter drawer right on their Home feed.
private struct DynamicSiteFeed: View {
    let source: DramaSource
    var isPrimary: Bool = false
    @ObservedObject private var boardCache = BoardCache.shared
    @State private var categories: [SiteCategory] = []
    @State private var selected = ""
    @State private var heroIndex = 0
    @StateObject private var pager = Pager()
    @State private var didLoad = false
    @State private var showBackToTop = false
    @State private var filterExpanded = false
    @State private var filterActive = false
    @State private var filterPanelData: HGPanel?
    @State private var filterPanelError: Error?
    @State private var filterLoading = false
    @State private var filterSelected: [String: String] = [:]
    @State private var filterGeneration = 0
    @Environment(\.layoutMetrics) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var supportsFilterPanel: Bool {
        guard let pid = source.pluginID else { return false }
        return PluginRuntime.supportsCapability(pid, "filterPanel")
    }

    private var activeFilterCount: Int {
        filterSelected.values.filter { !$0.isEmpty }.count
    }

    var body: some View {
        let isDefaultTab = !filterActive && selected == (categories.first?.id ?? "")
        let showHero = isDefaultTab && !source.isLongVideo && pager.items.count >= HomeHeroSection.count
        let gridItems = showHero ? Array(pager.items.dropFirst(HomeHeroSection.count)) : pager.items
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Color.clear.frame(height: 1)
                        .compatScrollThresholdAnchor(showAt: 360, hideAt: 160)
                        .id("dynamic.top")
                    if categories.count > 1 || supportsFilterPanel { chips }
                    if supportsFilterPanel && filterExpanded { inlineFilterCard }
                    if let e = pager.error, pager.items.isEmpty {
                        ErrorStateView(error: e) { filterActive ? reloadFiltered() : reload(selected) }
                    } else if pager.items.isEmpty && (pager.isLoading || pager.hasMore) {
                        // hasMore 仍为 true 说明首拉还没完成（初始态），先给骨架而不是闪一下空状态；
                        // 首拉返回空数组后 Pager 会把 hasMore 置 false，才落到下面的空状态。
                        HomeCardsSkeleton(landscape: source.isLongVideo).padding(.horizontal, layout.pagePadding)
                    } else if pager.items.isEmpty {
                        DSEmptyState(
                            filterActive ? "暂无符合条件的影片" : "该分类暂无内容",
                            systemImage: filterActive ? "line.3.horizontal.decrease.circle" : "rectangle.stack",
                            message: filterActive ? "试试放宽地区、年份或分类筛选条件，或点「重置」查看全部。" : "请切换其他具体分类或稍后重试。",
                            actionTitle: "重试"
                        ) { filterActive ? reloadFiltered() : reload(selected) }
                    } else {
                        if showHero {
                            PosterHero(
                                board: categories.first?.title.nonEmptyOr(source.label) ?? source.label,
                                picks: Array(pager.items.prefix(HomeHeroSection.count)),
                                index: $heroIndex
                            )
                            .padding(.horizontal, layout.pagePadding)
                            .padding(.top, 4)
                        }
                        if isPrimary && isDefaultTab {
                            HomeContinueSection()
                        }
                        if !gridItems.isEmpty {
                            NumberedGrid(items: gridItems, numbered: false, hasMore: pager.hasMore, loading: pager.isLoading) { pager.loadMore() }
                                .padding(.top, showHero ? 20 : 0)
                        }
                        if let e = pager.error { PagerErrorFooter(error: e) { pager.retry() } }
                    }
                }
                .padding(.vertical, 8)
                .compatScrollContent()
            }
            .compatOnScrollThreshold(showAt: 360, hideAt: 160) { next in
                if next != showBackToTop {
                    withAnimation(DS.select) { showBackToTop = next }
                }
            }
            .scrollIndicators(.hidden)
            .accessibilityIdentifier("home.page.\(source.label)")
            .refreshable { await refresh() }
            // 同步恢复改了本机数据：重新拉分类并重置分页（清空旧列表、错误与加载中标记）。
            .compatOnChange(of: boardCache.revision) { _ in Task { await refresh() } }
            .overlay(alignment: .bottomTrailing) {
                if showBackToTop {
                    Button {
                        DS.tick()
                        withAnimation(DS.motion(.easeOut(duration: 0.28), reduce: reduceMotion)) { proxy.scrollTo("dynamic.top", anchor: .top) }
                    } label: {
                        Image(systemName: "arrow.up.to.line")
                            .font(.stv(16, weight: .semibold))
                            .foregroundStyle(STVTheme.text)
                            .frame(width: 48, height: 48)
                            .liquidGlass(Circle(), interactive: true)
                            .contentShape(Circle())
                    }
                    .buttonStyle(GlassPress())
                    .accessibilityLabel("返回顶部")
                    .accessibilityIdentifier("home.dynamic.backToTop")
                    .transition(DS.transition(.scale(scale: 0.82).combined(with: .opacity), reduce: reduceMotion))
                    .padding(.trailing, 18).padding(.bottom, 24)
                }
            }
            .homePageInset()
        }
        .task {
            guard !didLoad else { return }
            didLoad = true
            await refresh()
        }
    }

    private var chips: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    if supportsFilterPanel {
                        let filterOn = filterExpanded || filterActive
                        Button {
                            DS.tick()
                            withAnimation(DS.motion(DS.select, reduce: reduceMotion)) {
                                filterExpanded.toggle()
                            }
                            if filterExpanded {
                                Task { await ensureInlineFilterPanel() }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "line.3.horizontal.decrease")
                                    .font(.stv(DS.FontSize.footnote, weight: .semibold))
                                Text(activeFilterCount > 0 ? "筛选 · \(activeFilterCount)" : "筛选")
                                Image(systemName: filterExpanded ? "chevron.up" : "chevron.down")
                                    .font(.stv(9.5, weight: .bold))
                            }
                        }
                        .buttonStyle(ToneChipStyle(on: filterOn))
                        .id("__inline_filter")
                        .accessibilityIdentifier("home.module.筛选")
                    }
                    ForEach(categories) { c in
                        let on = !filterActive && c.id == selected
                        Button {
                            DS.tick()
                            withAnimation(DS.motion(DS.select, reduce: reduceMotion)) {
                                filterActive = false
                                filterExpanded = false
                                selected = c.id
                            }
                            reload(c.id)
                        } label: { Text(c.title) }
                            .buttonStyle(ToneChipStyle(on: on))
                            .id(c.id)
                            .accessibilityIdentifier("home.module.\(c.title)")
                            .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }.padding(.horizontal, layout.pagePadding)
            }
            .frame(height: 34)
            .compatScrollBounceBasedOnSize(axes: .horizontal)
            .compatOnChange(of: selected) { id in
                if !filterActive {
                    withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
    }

    @ViewBuilder
    private var inlineFilterCard: some View {
        if let p = filterPanelData {
            let genreRow = p.rows.first { $0.type == "genre" }
            VStack(alignment: .leading, spacing: 0) {
                if let genreRow {
                    let options = [HGFilterOption(id: "", name: "全部")] + genreRow.items
                    SegmentedTabs(items: options, selection: inlineFilterBinding(genreRow, options), label: \.name, idPrefix: "home.filter.genre")
                        .padding(.trailing, 14).padding(.bottom, 8)
                }
                ForEach(p.rows.filter { $0.type != "genre" }) { row in
                    let options = [HGFilterOption(id: "", name: "全部")] + row.items
                    HStack(spacing: 6) {
                        Text(row.name).font(.stv(13)).foregroundStyle(STVTheme.tertiary).lineLimit(1)
                            .frame(minWidth: 36, alignment: .leading).fixedSize()
                        if row.prefersDropdown {
                            FilterDropdownPicker(rowName: row.name, options: options, selection: inlineFilterBinding(row, options), idPrefix: "home.filter.\(row.type)")
                                .padding(.trailing, 14)
                        } else {
                            ChipRow(items: options, selection: inlineFilterBinding(row, options), label: \.name, neutral: { $0.id.isEmpty }, leading: 0,
                                    idPrefix: "home.filter.\(row.type)")
                        }
                    }
                    .frame(height: 40)
                }
                HStack(spacing: 12) {
                    Text(activeFilterCount > 0 ? "已选 \(activeFilterCount) 项条件" : "全部筛选条件")
                        .font(.stv(DS.FontSize.chipSmall)).foregroundStyle(STVTheme.tertiary)
                    Spacer(minLength: 0)
                    if activeFilterCount > 0 {
                        Button {
                            DS.tick()
                            // 重置 = 回到当前分类视图（此前仍停留在筛选结果，回不到分类）。
                            withAnimation(DS.motion(DS.select, reduce: reduceMotion)) {
                                filterSelected = [:]
                                filterActive = false
                            }
                            reload(selected)
                        } label: {
                            Text("重置").font(.stv(DS.FontSize.chipSmall, weight: .semibold)).foregroundStyle(STVTheme.accent)
                        }
                        .buttonStyle(PressScale())
                    }
                    Button {
                        DS.tick()
                        withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { filterExpanded = false }
                    } label: {
                        Text("收起").font(.stv(DS.FontSize.chipSmall, weight: .medium)).foregroundStyle(STVTheme.secondary)
                    }
                    .buttonStyle(PressScale())
                }
                .padding(.trailing, 14)
                .frame(height: 40)
                .overlay(alignment: .top) { Hairline() }
                .padding(.top, 4)
            }
            .padding(.top, 12).padding(.leading, 14)
            .dsCard(DS.Radius.xl)
            .padding(.horizontal, layout.pagePadding)
            .transition(.opacity.combined(with: .move(edge: .top)))
        } else if let err = filterPanelError {
            ErrorStateView(error: err) { Task { await loadInlineFilterPanel() } }
                .padding(.horizontal, layout.pagePadding)
        } else if filterLoading {
            ShimmerBlock().frame(height: 140).clipShape(RoundedRectangle(cornerRadius: DS.Radius.xl, style: .continuous))
                .padding(.horizontal, layout.pagePadding)
        }
    }

    private func inlineFilterBinding(_ row: HGFilterRow, _ options: [HGFilterOption]) -> Binding<HGFilterOption> {
        Binding(
            get: { options.first { $0.id == (filterSelected[row.type] ?? "") } ?? options[0] },
            set: { opt in
                if row.type == "genre" {
                    filterSelected = opt.id.isEmpty ? [:] : ["genre": opt.id]
                } else {
                    filterSelected[row.type] = opt.id
                }
                if filterSelected.values.allSatisfy({ $0.isEmpty }) {
                    // 全部回到「全部」= 退出筛选、回分类视图。
                    filterActive = false
                    reload(selected)
                } else {
                    filterActive = true
                    if row.type == "genre" {
                        Task {
                            await loadInlineFilterPanel()
                            if filterActive { reloadFiltered() }
                        }
                    } else {
                        reloadFiltered()
                    }
                }
            }
        )
    }

    /// 打开抽屉只加载面板数据，绝不改当前列表：此前一打开就切到筛选结果，
    /// 用户没选任何条件列表就变了，且重置也回不到分类。
    private func ensureInlineFilterPanel() async {
        if filterPanelData == nil {
            await loadInlineFilterPanel()
        }
    }

    private func loadInlineFilterPanel() async {
        guard source.pluginID != nil else { return }
        filterGeneration += 1
        let gen = filterGeneration
        let g = filterSelected["genre"] ?? ""
        filterPanelError = nil
        filterLoading = true
        do {
            let fresh = try await JSVideoProvider(source: source).filterPanel(genre: g)
            guard gen == filterGeneration, g == (filterSelected["genre"] ?? "") else { return }
            withAnimation(DS.panel) { filterPanelData = fresh }
        } catch {
            if gen == filterGeneration { filterPanelError = error }
        }
        if gen == filterGeneration { filterLoading = false }
    }

    private func reloadFiltered() {
        guard source.pluginID != nil else { return }
        let ids = filterSelected.values.filter { !$0.isEmpty }.sorted()
        let prov = JSVideoProvider(source: source)
        pager.reset { prev, seen in
            try await prov.filteredList(filterIds: ids, offset: prev.nextOffset ?? 0, sessionId: prev.sessionId, seenIds: seen.map(\.seriesId))
        }
    }

    private func refresh() async {
        let loaded = await Self.loadCategories(source)
        categories = loaded
        if filterActive && supportsFilterPanel {
            if filterPanelData == nil { await loadInlineFilterPanel() }
            reloadFiltered()
            return
        }
        let id = loaded.contains { $0.id == selected } ? selected : (loaded.first?.id ?? "")
        selected = id
        reload(id)
    }

    private func reload(_ id: String) {
        let source = source
        final class PageBox: @unchecked Sendable { var next = 1 }
        let pageBox = PageBox()
        pager.reset { prev, seen in
            let p = seen.isEmpty ? 1 : pageBox.next
            let category = SiteCategory(id: id, title: "", path: id)
            let page: HGPage
            if source.pluginID != nil {
                let prov = JSVideoProvider(source: source)
                page = try await prov.listBoard(category, prev: prev, seenIds: seen.map(\.seriesId))
                if p <= 1 {
                    let latestCats = prov.categories
                    if !latestCats.isEmpty {
                        await MainActor.run {
                            if categories.map(\.id) != latestCats.map(\.id) { categories = latestCats }
                        }
                    }
                }
            } else {
                guard let provider = Sites.provider(source) else { throw ProviderError.unsupported(source.label) }
                page = try await provider.list(category, page: p)
            }
            pageBox.next = p + 1
            return page
        }
    }

    private static func loadCategories(_ source: DramaSource) async -> [SiteCategory] {
        let fallback = SiteCategory(id: "", title: "推荐", path: "")
        guard let provider = Sites.provider(source) else { return [fallback] }
        let cats = provider.categories
        return cats.isEmpty ? [fallback] : cats
    }
}

