import SwiftUI
import UIKit

/// Pure visibility & self-healing rules for the root floating tab bar / navigation rail.
enum RootTabNavVisibility {
    static func shouldShowNav(pathIsEmpty: Bool, atRoot: Bool) -> Bool {
        pathIsEmpty && atRoot
    }

    /// True when UIKit's `UINavigationController` has already settled at root (`count <= 1`),
    /// no push/pop transition is in flight, yet SwiftUI's `NavigationPath` stayed non-empty (desync).
    static func shouldHealStalePath(navStackCount: Int, pathIsEmpty: Bool, hasActiveTransition: Bool) -> Bool {
        navStackCount <= 1 && !pathIsEmpty && !hasActiveTransition
    }
}

extension Notification.Name {
    /// Posted whenever the native bottom Dock / TabBar expands (scroll-to-top, tap minimized Dock,
    /// bottom accessory expanding, returning to root, or dismissing full-screen audio player)
    /// so collapsible top headers stay in lockstep with the bottom bar.
    static let stvDockDidExpand = Notification.Name("stv.dock.didExpand")
}

private struct RootTabActiveKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    var rootTabActive: Bool {
        get { self[RootTabActiveKey.self] }
        set { self[RootTabActiveKey.self] = newValue }
    }
}

/// 四个根页面 + 窄屏底部悬浮玻璃胶囊 / 平板宽屏贴左全高侧边栏（系统 TabBar 隐藏）。
/// 导航栏只在根页面显示；进入详情 / 播放器等二级页面时隐藏。
struct RootTabView: View {
    struct TabItem: Identifiable, Equatable {
        let id: Int
        let key: String
        let title: String
        let symbol: String
        let glyph: YMTabGlyph?
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var musicPlayer = MusicPlayerEngine.shared
    @ObservedObject private var novelAudio = NovelAudioEngine.shared
    @ObservedObject private var gate = SourceGate.shared
    @ObservedObject private var theme = AppThemeStore.shared
    @ObservedObject private var background = AppBackgroundStore.shared
    @ObservedObject private var fonts = AppFontStore.shared
    /// 强调色 / 全局字号 / 局部字体覆盖变化时整棵树重绘（颜色与字号都是静态读取，必须由根视图驱动刷新）。
    @ObservedObject private var accentStore = AppAccentStore.shared
    @ObservedObject private var textStore = AppTextStore.shared
    @ObservedObject private var fontRoles = AppFontRoleStore.shared
    @ObservedObject private var achievements = AchievementCenter.shared
    @State private var tab: Int
    @State private var previousTab: Int
    @State private var outgoingTab: Int = -1
    @State private var tabDirection: CGFloat = 0
    @State private var mountedTabs: Set<Int>
    @State private var paths = Array(repeating: NavigationPath(), count: 9)
    @State private var atRoot = Array(repeating: true, count: 9)
    @State private var scrollTopTick = Array(repeating: 0, count: 9)
    /// iPad 侧边导航展开态，持久化跨启动保留（展开图标+文字 / 收起只图标）。
    @AppStorage("stv.sidenav.expanded") private var sideNavExpanded = true
    /// 侧边栏完全隐藏态（持久化）：只留左边缘唤出手柄，点按/右滑唤回。
    @AppStorage("stv.sidenav.hidden") private var sideNavHidden = false
    @State private var forceExpandDock = false
    @State private var forceExpandDockTask: Task<Void, Never>?
    @State private var musicDragProgress: CGFloat = 0
    @State private var stableViewportSize: CGSize = .zero
    @State private var viewportDebounceTask: Task<Void, Never>?
    /// 非当前 tab 冻结的 metrics：旋转/分屏时隐藏 tab 不跟着重排，切回时一次性补齐。
    @State private var frozenTabMetrics: [Int: LayoutMetrics] = [:]
    @Namespace private var musicPlayerNS

    static let musicTabId = 3
    static let profileTabId = 4
    static let searchTabId = 5
    static let novelTabId = 6
    /// 「发现」：接入的平台（抖音 / 人人视频）都在这里。
    static let platformsTabId = 7
    /// 「片库」：侧栏专属入口（收藏/历史聚合，UnifiedLibraryView），不进底栏排序列表。
    static let libraryTabId = 8

    static func defaultTitle(for key: String) -> String {
        switch key {
        case "home": return "首页"
        case "platforms": return "发现"
        case "discover": return "找剧"
        case "music": return "音乐"
        case "novel": return "小说"
        case "search": return "搜索"
        case "library": return "片库"
        case "profile": return "我的"
        default: return key
        }
    }

    static func visibleItems(
        showMusic: Bool,
        showNovel: Bool = true,
        order: [String],
        labels: [String: String],
        hidden: [String] = []
    ) -> [TabItem] {
        let catalog: [String: (id: Int, title: String, symbol: String, glyph: YMTabGlyph?)] = [
            "home": (0, "首页", "house.fill", .home),
            "platforms": (platformsTabId, "发现", "sparkles", nil),
            "discover": (2, "找剧", "square.grid.2x2.fill", .discover),
            "music": (musicTabId, "音乐", "music.note", .music),
            "novel": (novelTabId, "小说", "book.closed.fill", nil),
            "search": (searchTabId, "搜索", "magnifyingglass", .search),
            "profile": (profileTabId, "我的", "person.crop.circle.fill", .profile),
        ]
        let orderedKeys = SourceGate.orderedBottomTabKeys(showMusic: showMusic, showNovel: showNovel, savedOrder: order, hidden: hidden)
        return orderedKeys.compactMap { key in
            guard let spec = catalog[key] else { return nil }
            let title = SourceGate.bottomTabDisplayTitle(for: key, defaultTitle: spec.title, labels: labels)
            return TabItem(id: spec.id, key: key, title: title, symbol: spec.symbol, glyph: spec.glyph)
        }
    }

    @MainActor
    static func visibleItems(showMusic: Bool, showNovel: Bool = true) -> [TabItem] {
        let gate = SourceGate.shared
        return visibleItems(
            showMusic: showMusic,
            showNovel: showNovel,
            order: gate.bottomTabOrder,
            labels: gate.bottomTabLabels,
            hidden: gate.bottomTabHidden
        )
    }

    init() {
        let env = ProcessInfo.processInfo.environment
        let initial: Int
        if env["STV_HOME_TAB"] == "music" || env["STV_HOME_SRC"] == "music" {
            initial = Self.musicTabId
        } else if env["STV_HOME_TAB"] == "novel" || env["STV_HOME_SRC"] == "novel" {
            initial = Self.novelTabId
        } else if let raw = env["STV_TAB"], let idx = Int(raw), (0...Self.platformsTabId).contains(idx) {
            initial = idx
        } else {
            initial = 0
        }
        _tab = State(initialValue: initial)
        _previousTab = State(initialValue: initial)
        _mountedTabs = State(initialValue: [initial])
    }
    /// 展开态动态栏宽：按当前可见导航标题（含改名）+「片库」+「收起」量最长字宽换算。
    /// gate / 字号 / 字体任一变化根视图都会重算，改名后栏宽与内容 inset 自动适配。
    private var sideNavDynamicExpandedWidth: CGFloat {
        let titles = Self.visibleItems(showMusic: gate.showMusicTab, showNovel: gate.showNovelTab).map(\.title)
        return LayoutMetrics.measuredSideNavExpandedWidth(titles: titles + ["片库", "收起"])
    }

    /// 布局量化：tier/列数/横竖等签名变化（旋转、跨档分屏）立即更新；
    /// 同签名内的连续尺寸变化（分屏/台前拖拽）只防抖，停手 150ms 后补齐精确值，
    /// 避免逐帧把新 metrics 环境推给整棵树重排。
    private func updateStableViewportSize(_ size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }
        let expandedWidth = sideNavDynamicExpandedWidth
        let current = LayoutMetrics(width: stableViewportSize.width, height: stableViewportSize.height, sideNavExpanded: sideNavExpanded, sideNavHidden: sideNavHidden, sideNavExpandedWidth: expandedWidth)
        let next = LayoutMetrics(width: size.width, height: size.height, sideNavExpanded: sideNavExpanded, sideNavHidden: sideNavHidden, sideNavExpandedWidth: expandedWidth)
        if stableViewportSize.width <= 1 || current.quantizedSignature != next.quantizedSignature {
            viewportDebounceTask?.cancel()
            viewportDebounceTask = nil
            if stableViewportSize != size { stableViewportSize = size }
            return
        }
        guard abs(stableViewportSize.width - size.width) > 0.5
                || abs(stableViewportSize.height - size.height) > 0.5 else { return }
        viewportDebounceTask?.cancel()
        viewportDebounceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            stableViewportSize = size
        }
    }

    var body: some View {
        ZStack {
            // 全局根层地面：自定义背景开启时是背景图；关闭时实底 + 一层 AmbientGlow，
            // 全页共用（含 liquidTopBar 页），页面底恒近透明透出这一层。
            // 实底恒画在背景图之下兜底：背景层淡入/旋转重排瞬间边缘不再露窗口色；
            // 背景图不透明铺满后实底不可见。光晕只在背景关闭时画（图下画了也看不见）。
            STVTheme.bgBase.ignoresSafeArea()
            if !(background.enabled && background.hasImage) {
                AmbientGlow()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            AppBackgroundLayer()
            // Measure window viewport ignoring software keyboard so opening the keyboard never collapses
            // `LayoutMetrics.height` below 740 pt and shrinks titles/cards/spacing on standard iPhones.
            GeometryReader { stableGeo in
                let measured = stableGeo.size
                Color.clear
                    .onAppear { updateStableViewportSize(measured) }
                    .compatOnChange(of: measured) { updateStableViewportSize($0) }
            }
            .ignoresSafeArea(.keyboard)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            if !achievements.celebrating.isEmpty {
                BadgeCelebrationOverlay(badges: achievements.celebrating) {
                    achievements.dismissCelebration()
                }
                .transition(.opacity)
                .zIndex(20)
            }

            GeometryReader { geo in
                // metrics 只认量化后的 stable 尺寸（首帧未播种时才用实时 geo 兜底）：
                // 旋转签名变化会立即更新 stable，同档拖拽不逐帧重排。
                let viewport = stableViewportSize.width > 1 ? stableViewportSize : geo.size
            let navItems = Self.visibleItems(showMusic: gate.showMusicTab, showNovel: gate.showNovelTab)
            // 动态栏宽与 metrics / 侧栏共用同一份量测结果，栏体与内容 inset 恒等宽。
            let expandedWidth = LayoutMetrics.measuredSideNavExpandedWidth(titles: navItems.map(\.title) + ["片库", "收起"])
                let metrics = LayoutMetrics(width: viewport.width, height: viewport.height, sideNavExpanded: sideNavExpanded, sideNavHidden: sideNavHidden, sideNavExpandedWidth: expandedWidth)
            // 宽屏（useRail）一律走自定义侧边导航：系统 sidebarAdaptable 在 iPad 上是顶部悬浮胶囊，
            // 与侧边栏目标冲突；窄屏 iPhone 液态玻璃底部 Dock 不变。
            let useNativeLiquidTabBar: Bool = {
                #if compiler(>=6.2)
                if #available(iOS 26.0, *) {
                    return theme.visualTheme == .liquidGlass && !metrics.useRail
                }
                #endif
                return false
            }()
            let showNav = RootTabNavVisibility.shouldShowNav(pathIsEmpty: paths[tab].isEmpty, atRoot: atRoot[tab])
            // 原版导航：窄屏底部悬浮玻璃胶囊、宽屏贴左全高可收起侧边栏（展开图标+文字/收起只图标），两者互斥。
            let showRail = showNav && metrics.useRail && !useNativeLiquidTabBar && !sideNavHidden
            let showBottomBar = showNav && !metrics.useRail && !useNativeLiquidTabBar
            // 内容层恒近透明：实底/光晕/背景图都在根层（见 body 顶部），
            // 近透明而非 .clear 保证空白处仍可命中起手滑动（见 STVTheme.bg）。
            let rootBg: Color = STVTheme.bgClearButHittable
            // 注意：这里绝不能再用 .id(背景/字体/强调色) 给内容树换 identity。
            // 旧做法把这三项编进 shellKey，任一变化整棵树被销毁重建：
            // 正在呈现的 sheet 随 presenting 视图一起消失（选色/启用背景/换字体时弹窗自动退出），
            // 重建瞬间底色未就绪还会整页闪黑，滚动位置与各页 @State 也全部丢失。
            // 根视图已 @ObservedObject 观察 background/fonts/accentStore/textStore/fontRoles，
            // 它们变化时 body 重算、子视图随之重绘，静态语义色与 .stv() 字体自然读到新值，无需换 identity。
            let playerExpanded = musicPlayer.showFullPlayer
            let clampedDrag = min(max(musicDragProgress, 0), 1)
            let rootScale: CGFloat = (!playerExpanded || reduceMotion) ? 1.0 : (0.94 + 0.06 * clampedDrag)
            let rootCorner: CGFloat = (!playerExpanded || reduceMotion) ? 0 : (18 * (1 - clampedDrag))
            let rootDim: Double = playerExpanded ? (0.30 * Double(1 - clampedDrag)) : 0
            ZStack {
                ZStack(alignment: .topLeading) {
                    Group {
                        #if compiler(>=6.2)
                        if #available(iOS 26.0, *), useNativeLiquidTabBar {
                            nativeLiquidTabView(navItems: navItems, playerExpanded: playerExpanded)
                        } else {
                            customTabContainer(metrics: metrics)
                        }
                        #else
                        customTabContainer(metrics: metrics)
                        #endif
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(rootBg.ignoresSafeArea())
                    .tint(STVTheme.accent)
                    .overlay(alignment: .bottom) {
                        if !useNativeLiquidTabBar {
                            ZStack(alignment: .bottom) {
                                // Keep GlassTabBar stably mounted on compact widths instead of tearing down /
                                // re-inserting LiquidGlassGroup mid-swipe-back, which can leave the bar invisible on iOS 18/26.
                                if !metrics.useRail {
                                    GlassTabBar(selection: $tab, items: navItems) { i in
                                        handleTabReselect(i)
                                    }
                                    .opacity(showBottomBar ? 1 : 0)
                                    .offset(y: showBottomBar ? 0 : (reduceMotion ? 0 : 96))
                                    .allowsHitTesting(showBottomBar)
                                    .accessibilityHidden(!showBottomBar)
                                    .animation(DS.motion(DS.select, reduce: reduceMotion), value: showBottomBar)
                                }
                                if !metrics.useRail && novelAudio.shouldShowGlobalMiniBar && !playerExpanded {
                                    NovelAudioMiniPlayerBar()
                                        .frame(maxWidth: 440)
                                        .padding(.horizontal, DS.Space.page)
                                        .padding(.bottom, showBottomBar ? 64 : 10)
                                        .transition(DS.transition(.move(edge: .bottom).combined(with: .opacity), reduce: reduceMotion))
                                        .animation(DS.motion(DS.select, reduce: reduceMotion), value: showBottomBar)
                                } else if !metrics.useRail && musicPlayer.shouldShowGlobalMiniBar && !playerExpanded {
                                    MusicMiniPlayerBar(playerNS: musicPlayerNS)
                                        .frame(maxWidth: 440)
                                        .padding(.horizontal, DS.Space.page)
                                        .padding(.bottom, showBottomBar ? 64 : 10)
                                        .transition(DS.transition(.move(edge: .bottom).combined(with: .opacity), reduce: reduceMotion))
                                        .animation(DS.motion(DS.select, reduce: reduceMotion), value: showBottomBar)
                                }
                            }
                            .animation(DS.motion(DS.select, reduce: reduceMotion), value: musicPlayer.shouldShowGlobalMiniBar)
                            .animation(DS.motion(DS.select, reduce: reduceMotion), value: novelAudio.shouldShowGlobalMiniBar)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        // 迷你条挂在根层（不吃 Stack 的 leading inset）：限宽扣侧边栏宽，
                        // 窄窗（600–760）展开侧边栏时左缘不钻到侧边栏底下。
                        let miniBarMaxWidth = max(0, metrics.width - metrics.railLeadingInset - 40)
                        if !useNativeLiquidTabBar && metrics.useRail && novelAudio.shouldShowGlobalMiniBar && !playerExpanded {
                            NovelAudioMiniPlayerBar()
                                .frame(maxWidth: min(360, miniBarMaxWidth))
                                .padding(.trailing, 20)
                                .padding(.bottom, 16)
                                .transition(DS.transition(.move(edge: .bottom).combined(with: .opacity), reduce: reduceMotion))
                        } else if !useNativeLiquidTabBar && metrics.useRail && musicPlayer.shouldShowGlobalMiniBar && !playerExpanded {
                            MusicMiniPlayerBar(playerNS: musicPlayerNS)
                                .frame(maxWidth: min(560, miniBarMaxWidth))
                                .padding(.trailing, 20)
                                .padding(.bottom, 14)
                                .transition(DS.transition(.move(edge: .bottom).combined(with: .opacity), reduce: reduceMotion))
                        }
                    }
                    .compatOnChange(of: tab) { next in
                        AchievementCenter.shared.noteTab(next)
                        let oldIdx = navItems.firstIndex(where: { $0.id == previousTab }) ?? previousTab
                        let newIdx = navItems.firstIndex(where: { $0.id == next }) ?? next
                        tabDirection = newIdx >= oldIdx ? 1 : -1
                        outgoingTab = previousTab
                        previousTab = next
                        mountedTabs.insert(next)
                    }
                    .compatOnChange(of: musicPlayer.showFullPlayer) { open in
                        if open {
                            musicDragProgress = 0
                        } else {
                            NotificationCenter.default.post(name: .stvDockDidExpand, object: nil)
                        }
                    }
                    .compatOnChange(of: gate.showMusicTab) { on in
                        if !on && tab == Self.musicTabId { tab = 0 }
                    }
                    .compatOnChange(of: gate.showNovelTab) { on in
                        if !on && tab == Self.novelTabId { tab = 0 }
                    }
                    .compatOnChange(of: gate.bottomTabHidden) { _ in
                        // 关掉当前项（或被隐藏）就跳到第一个可见项，避免停在空页。
                        if tab != Self.libraryTabId && !navItems.contains(where: { $0.id == tab }) {
                            tab = navItems.first?.id ?? 0
                        }
                    }
                    .compatOnChange(of: sideNavExpanded) { next in syncFrozenRailState(expanded: next, hidden: sideNavHidden, expandedWidth: expandedWidth) }
                    .compatOnChange(of: sideNavHidden) { next in syncFrozenRailState(expanded: sideNavExpanded, hidden: next, expandedWidth: expandedWidth) }
                    // 改名 / 字号 / 字体使动态宽变化时，冻结 tab 的 inset 一并跟上。
                    .compatOnChange(of: expandedWidth) { next in syncFrozenRailState(expanded: sideNavExpanded, hidden: sideNavHidden, expandedWidth: next) }
                    .compatOnChange(of: colorScheme) { _ in
                        StatusBarGate.shared.refreshAppearance()
                    }
                    .task { AchievementCenter.shared.appDidOpen() }
                    if !useNativeLiquidTabBar && metrics.useRail {
                        SideNavigationBar(selection: $tab, items: navItems, libraryTag: Self.libraryTabId, expanded: $sideNavExpanded, hidden: $sideNavHidden, expandedWidth: expandedWidth) { i in
                            handleTabReselect(i)
                        }
                        .opacity(showRail ? 1 : 0)
                        .offset(x: showRail ? 0 : (reduceMotion ? 0 : -metrics.railWidth))
                        .allowsHitTesting(showRail)
                        .accessibilityHidden(!showRail)
                        .animation(DS.motion(DS.select, reduce: reduceMotion), value: showRail)
                    }
                    if !useNativeLiquidTabBar && metrics.useRail && showNav && sideNavHidden {
                        // 完全隐藏后只留左边缘手柄：点按或向右滑唤回侧边栏（收起态）。
                        Button {
                            DS.tick()
                            withAnimation(DS.motion(DS.continuityCapsule, reduce: reduceMotion)) {
                                sideNavHidden = false
                                sideNavExpanded = false
                            }
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.stv(11, weight: .bold))
                                .foregroundStyle(STVTheme.secondary)
                                .frame(width: 18, height: 72)
                                .background(STVTheme.card(opacity: 0.72), in: UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0, bottomTrailingRadius: 10, topTrailingRadius: 10, style: .continuous))
                                .overlay(alignment: .trailing) {
                                    Rectangle().fill(STVTheme.cardBorder).frame(width: 1)
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .gesture(
                            DragGesture(minimumDistance: 12)
                                .onEnded { value in
                                    guard value.translation.width > 24 else { return }
                                    DS.tick()
                                    withAnimation(DS.motion(DS.continuityCapsule, reduce: reduceMotion)) {
                                        sideNavHidden = false
                                        sideNavExpanded = false
                                    }
                                }
                        )
                        .frame(maxHeight: .infinity, alignment: .center)
                        .accessibilityLabel("显示导航")
                        .accessibilityIdentifier("sidenav.edgeHandle")
                        .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                }
                .clipShape(UnclippedOrRoundedShape(radius: rootCorner))
                .scaleEffect(rootScale)
                .overlay {
                    if rootDim > 0.001 {
                        Color.black.opacity(rootDim)
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                    }
                }
                .animation(DS.motion(DS.continuityExpand, reduce: reduceMotion), value: playerExpanded)

                if playerExpanded {
                    MusicNowPlayingView(
                        playerNS: musicPlayerNS,
                        interactiveDragProgress: $musicDragProgress,
                        onDismiss: {
                            withAnimation(DS.motion(DS.continuityExpand, reduce: reduceMotion)) {
                                musicDragProgress = 1
                                musicPlayer.showFullPlayer = false
                            }
                        }
                    )
                    .transition(.opacity)
                    .zIndex(100)
                }
            }
            .environment(\.layoutMetrics, metrics)
            // 侧边栏模式才注入导航标题：与左侧导航同名的页面大标题据此隐藏；
            // iPhone 底部导航（useRail=false）为空集，标题照常显示。含搜索项与改名后文案。
            .environment(\.sideNavigationTitles, metrics.useRail ? Set(navItems.map(\.title)).union(["片库"]) : [])
            .animation(DS.motion(DS.continuityCapsule, reduce: reduceMotion), value: sideNavExpanded)
            .animation(DS.motion(DS.continuityCapsule, reduce: reduceMotion), value: sideNavHidden)
            // 改名后动态宽平滑过渡，栏体与内容 inset 同曲线（Stack 内 leadingRail 亦同曲线）。
            .animation(DS.motion(DS.continuityCapsule, reduce: reduceMotion), value: expandedWidth)
            .animation(DS.motion(DS.continuityExpand, reduce: reduceMotion), value: playerExpanded)
            }
        }
        .onAppear {
            Router.handler = { r in paths[tab].append(r) }
            #if DEBUG
            if ProcessInfo.processInfo.environment["STV_TD_OPEN"] == "1" { Router.push(.tdlib) }
            #endif
        }
        // Cold start: restore a saved TDLib login (no network login, nothing is sent).
        .task { await TDLibService.shared.bootstrap() }
        .fullScreenCover(isPresented: $novelAudio.showFullPlayer) {
            if let session = novelAudio.session {
                switch session {
                case let .plugin(pluginID, book, chapters, shelfBook):
                    PluginNovelAudioView(
                        pluginID: pluginID,
                        book: book,
                        chapters: chapters,
                        startIndex: novelAudio.chapterIndex,
                        shelfBook: shelfBook,
                        startPositionSec: novelAudio.elapsed
                    )
                case let .legado(source, book, chapters, shelfBook):
                    NovelMediaPlayer(
                        source: source,
                        chapters: chapters,
                        startIndex: novelAudio.chapterIndex,
                        book: book,
                        shelfBook: shelfBook,
                        startPositionSec: novelAudio.elapsed
                    )
                }
            }
        }
    }

    private func triggerDockExpand() {
        NotificationCenter.default.post(name: .stvDockDidExpand, object: nil)
        forceExpandDockTask?.cancel()
        if !forceExpandDock { forceExpandDock = true }
        forceExpandDockTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 320_000_000)
            guard !Task.isCancelled else { return }
            forceExpandDock = false
        }
    }

    /// Re-selecting the active tab pops back to root first; when already at root, smoothly scrolls to top (#122).
    private func handleTabReselect(_ idx: Int) {
        guard idx == tab, paths.indices.contains(idx) else { return }
        if !paths[idx].isEmpty || !atRoot[idx] {
            paths[idx] = NavigationPath()
        } else {
            scrollTopTick[idx] += 1
            triggerDockExpand()
        }
    }

    /// 收起/隐藏/改名时把所有冻结 tab 的栏状态一并更新：否则切回旧 tab 时
    /// 内容仍按旧展开宽 inset 排版，与当前栏宽错位重叠（或留空）。
    /// 只同步栏状态字段，窗口尺寸仍冻结（旋转不推动隐藏 tab 的约定不变）。
    private func syncFrozenRailState(expanded: Bool, hidden: Bool, expandedWidth: CGFloat) {
        for (idx, frozen) in frozenTabMetrics
        where frozen.sideNavExpanded != expanded || frozen.sideNavHidden != hidden
            || frozen.sideNavExpandedWidth != expandedWidth {
            var next = frozen
            next.sideNavExpanded = expanded
            next.sideNavHidden = hidden
            next.sideNavExpandedWidth = expandedWidth
            frozenTabMetrics[idx] = next
        }
    }

    @ViewBuilder
    private func customTabContainer(metrics: LayoutMetrics) -> some View {
        // Deterministic lazy-mounted tab container for iOS 16–25, Doodle theme, and wide-screen rail mode.
        ZStack {
            tabSlot(0, metrics: metrics) { HomeView() }
            tabSlot(Self.platformsTabId, metrics: metrics) { PlatformDiscoverView() }
            tabSlot(2, metrics: metrics) { CategoryView() }
            if gate.showMusicTab {
                tabSlot(Self.musicTabId, metrics: metrics) { MusicHomeView(isRootTab: true) }
            }
            if gate.showNovelTab {
                tabSlot(Self.novelTabId, metrics: metrics) { NovelHomeView(embedded: false) }
            }
            tabSlot(Self.profileTabId, metrics: metrics) { ProfileView() }
            tabSlot(Self.searchTabId, metrics: metrics) { SearchView() }
            tabSlot(Self.libraryTabId, metrics: metrics) { UnifiedLibraryView(isRootTab: true) }
        }
    }

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    @ViewBuilder
    private func nativeLiquidTabView(navItems: [TabItem], playerExpanded: Bool) -> some View {
        let selectionBinding = Binding<Int>(
            get: { tab },
            set: { next in
                if next == tab {
                    handleTabReselect(next)
                } else {
                    tab = next
                }
            }
        )
        let showNovelMini = novelAudio.shouldShowGlobalMiniBar && !playerExpanded
        let showMusicMini = !showNovelMini && musicPlayer.shouldShowGlobalMiniBar && !playerExpanded
        let hasAccessory = showNovelMini || showMusicMini

        let navOrderToken = navItems.map { String($0.id) }.joined(separator: ",")

        TabView(selection: selectionBinding) {
            ForEach(navItems) { item in
                Tab(item.title, systemImage: item.symbol, value: item.id) {
                    nativeTabStack(item.id, hasAccessory: hasAccessory, rebindToken: navOrderToken)
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        // 系统滚动边缘雾化带压在背景图上像一层半透明遮罩，随 Dock 收缩/展开
        // 与开屏安全区定型上下滑动（底部那条会从屏幕底部飘上来一动一动）。
        // 自定义背景开启时全藏；关闭时底部恒藏、只保留顶部原生液态玻璃柔边。
        .hideScrollEdgeEffect(true, edges: (background.enabled && background.hasImage) ? .all : .bottom)
        .tabBarMinimizeBehavior(forceExpandDock ? .never : .onScrollDown)
        .modifier(NativeLiquidTabAccessoryModifier(
            isEnabled: hasAccessory,
            showNovelMini: showNovelMini,
            musicPlayerNS: musicPlayerNS
        ))
    }

    @available(iOS 26.0, *)
    @ViewBuilder
    private func nativeTabStack(_ idx: Int, hasAccessory: Bool, rebindToken: String) -> some View {
        let active = tab == idx
        Stack(
            path: $paths[idx],
            isActive: active,
            hideSystemTabBar: false,
            reserveBottomBar: false,
            leadingRail: 0,
            scrollTopTick: scrollTopTick[idx],
            rebindToken: rebindToken,
            isForceExpandDock: forceExpandDock,
            onAtRootChange: { isAtRoot in
                if atRoot[idx] != isAtRoot { atRoot[idx] = isAtRoot }
            },
            onForceExpandDock: {
                triggerDockExpand()
            }
        ) {
            nativeTabRootContent(idx)
        }
        .environment(\.rootTabActive, active)
        .environment(\.usesNativeLiquidTabBar, true)
        .environment(\.nativeTabBottomAccessoryActive, hasAccessory)
    }

    @available(iOS 26.0, *)
    @ViewBuilder
    private func nativeTabRootContent(_ idx: Int) -> some View {
        switch idx {
        case 0: HomeView()
        case Self.platformsTabId: PlatformDiscoverView()
        case 2: CategoryView()
        case Self.musicTabId: MusicHomeView(isRootTab: true)
        case Self.novelTabId: NovelHomeView(embedded: false)
        case Self.profileTabId: ProfileView()
        case Self.libraryTabId: UnifiedLibraryView(isRootTab: true)
        default: SearchView()
        }
    }
    #endif

    @ViewBuilder
    private func tabSlot<V: View>(_ idx: Int, metrics: LayoutMetrics, @ViewBuilder content: () -> V) -> some View {
        if mountedTabs.contains(idx) || tab == idx {
            let active = tab == idx
            // 非当前 tab 用离开时冻结的 metrics：旋转时隐藏 tab 不重排，切回一次性补齐。
            let effectiveMetrics = active ? metrics : (frozenTabMetrics[idx] ?? metrics)
            let reserveBottomBar = !effectiveMetrics.useRail
            let leadingRail: CGFloat = effectiveMetrics.railLeadingInset
            let slideOffset: CGFloat = (active || reduceMotion) ? 0 : (idx == outgoingTab ? -tabDirection * 18 : tabDirection * 18)
            Stack(
                path: $paths[idx],
                isActive: active,
                reserveBottomBar: reserveBottomBar,
                leadingRail: leadingRail,
                scrollTopTick: scrollTopTick[idx],
                onAtRootChange: { isAtRoot in
                    if atRoot[idx] != isAtRoot { atRoot[idx] = isAtRoot }
                },
                content: content
            )
                .environment(\.rootTabActive, active)
                .environment(\.layoutMetrics, effectiveMetrics)
                .compatOnChange(of: active) { _ in
                    // 切入/切出都定格当前 metrics：切出后旋转不再推动这个 tab。
                    frozenTabMetrics[idx] = metrics
                }
                .compatOnChange(of: metrics) { next in
                    if active { frozenTabMetrics[idx] = next }
                }
                .opacity(active ? 1 : 0)
                .offset(x: slideOffset)
                .animation(DS.motion(DS.continuityCapsule, reduce: reduceMotion), value: tab)
                .zIndex(active ? 1 : 0)
                .allowsHitTesting(active)
                .accessibilityHidden(!active)
        }
    }
}

#if compiler(>=6.2)
@available(iOS 26.0, *)
private struct NativeLiquidTabAccessoryModifier: ViewModifier {
    let isEnabled: Bool
    let showNovelMini: Bool
    let musicPlayerNS: Namespace.ID

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: isEnabled) {
                accessoryContent
            }
        } else if isEnabled {
            content.tabViewBottomAccessory {
                accessoryContent
            }
        } else {
            content
        }
    }

    @ViewBuilder
    private var accessoryContent: some View {
        TabAccessoryPlacementMonitor {
            if showNovelMini {
                NovelAudioMiniPlayerBar(embeddedInTabAccessory: true)
            } else {
                MusicMiniPlayerBar(playerNS: musicPlayerNS, embeddedInTabAccessory: true)
            }
        }
    }
}

@available(iOS 26.0, *)
private struct TabAccessoryPlacementMonitor<Content: View>: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .compatOnChange(of: placement) { next in
                if next == .expanded {
                    NotificationCenter.default.post(name: .stvDockDidExpand, object: nil)
                }
            }
    }
}
#endif

private struct UnclippedOrRoundedShape: Shape {
    var radius: CGFloat
    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }
    func path(in rect: CGRect) -> Path {
        if radius > 0.5 {
            return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
        }
        return Path(rect.insetBy(dx: -10000, dy: -10000))
    }
}

private struct Stack<V: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var path: NavigationPath
    var isActive: Bool = true
    var hideSystemTabBar: Bool = true
    var reserveBottomBar: Bool = true
    var leadingRail: CGFloat = 0
    var scrollTopTick: Int = 0
    var rebindToken: String = ""
    var isForceExpandDock: Bool = false
    var onAtRootChange: (Bool) -> Void = { _ in }
    var onForceExpandDock: () -> Void = {}
    @ViewBuilder var content: V
    @Namespace private var ns
    /// 观察背景店只为驱动本层重算：页面底色是静态读 `STVTheme.bg`，
    /// 开关拨动时靠这里重渲染让各页底色立即在实底/透明间切换。
    @ObservedObject private var background = AppBackgroundStore.shared
    var body: some View {
        let _ = background.enabled
        NavigationStack(path: $path) {
            content
                // 常驻探针（内部观察背景店）：开关拨动即清/恢复容器底色。
                // 旧写法只在开启时插入探针，且清底跳过呈现链 VC，
                // 导致在设置 sheet 里启用后背景不立即显示、要切页才出现。
                .clearBackdropsWhenBackgroundActive()
                // 底部雾化遮罩偶发残留：TabView 层的 hideScrollEdgeEffect 传不到
                // NavigationStack push 页与部分 tab 内层滚动视图，在每个 tab 的
                // Stack 根再压一层。底部恒藏（开屏/Dock 定型时它会从屏幕底部
                // 飘上来一动一动）；背景开启时连顶部一起藏，关闭时保留顶部柔边。
                .hideScrollEdgeEffect(true, edges: (background.enabled && background.hasImage) ? .all : .bottom)
                .environment(\.railLeadingInset, leadingRail)
                .environment(\.stvPop, { popTop() })
                .padding(.leading, leadingRail)
                // inset 与栏宽同曲线同步过渡：收起（动态宽→72）/ 隐藏（72→0）/ 改名改宽时内容不先跳后追。
                .animation(DS.motion(DS.continuityCapsule, reduce: reduceMotion), value: leadingRail)
                .toolbar(hideSystemTabBar ? .hidden : .automatic, for: .tabBar)
                .toolbarColorScheme(colorScheme, for: .navigationBar)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if reserveBottomBar {
                        Color.clear.frame(height: GlassTabBar.clearance)
                    }
                }
                .background(
                    NavRootLifecycleObserver(
                        isActive: isActive,
                        pathIsEmpty: path.isEmpty,
                        scrollTopTick: scrollTopTick,
                        rebindToken: rebindToken,
                        isForceExpandDock: isForceExpandDock,
                        onAtRootChange: onAtRootChange,
                        onForceExpandDock: onForceExpandDock,
                        onHealStalePath: {
                            if !path.isEmpty { path = NavigationPath() }
                        }
                    )
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                )
                .routes()
        }.environment(\.zoomNS, ns)
    }

    /// 详情页自绘的返回按钮直接改 path，避免 `dismiss()` 与绑定失同步后「点了没反应」。
    private func popTop() {
        guard !path.isEmpty else { return }
        path.removeLast()
    }
}

/// Observes the root view controller inside each tab's `NavigationStack` without touching
/// `UINavigationController.delegate`. Keeps `atRoot` synchronized with UIKit's real stack depth
/// and heals stale `NavigationPath` desyncs after interactive swipe-backs or zoom dismissals.
private struct NavRootLifecycleObserver: UIViewControllerRepresentable {
    let isActive: Bool
    let pathIsEmpty: Bool
    let scrollTopTick: Int
    let rebindToken: String
    let isForceExpandDock: Bool
    let onAtRootChange: (Bool) -> Void
    let onForceExpandDock: () -> Void
    let onHealStalePath: () -> Void

    func makeUIViewController(context: Context) -> ObserverVC {
        let vc = ObserverVC()
        vc.pathIsEmpty = pathIsEmpty
        vc.lastScrollTopTick = scrollTopTick
        vc.lastRebindToken = rebindToken
        vc.isForceExpandDock = isForceExpandDock
        vc.onAtRootChange = onAtRootChange
        vc.onForceExpandDock = onForceExpandDock
        vc.onHealStalePath = onHealStalePath
        return vc
    }

    func updateUIViewController(_ vc: ObserverVC, context: Context) {
        let becameActive = !vc.wasActive && isActive
        let shouldScrollTop = isActive && scrollTopTick != vc.lastScrollTopTick
        let tabsReordered = !rebindToken.isEmpty && rebindToken != vc.lastRebindToken
        vc.wasActive = isActive
        vc.pathIsEmpty = pathIsEmpty
        vc.lastScrollTopTick = scrollTopTick
        vc.lastRebindToken = rebindToken
        vc.isForceExpandDock = isForceExpandDock
        vc.onAtRootChange = onAtRootChange
        vc.onForceExpandDock = onForceExpandDock
        vc.onHealStalePath = onHealStalePath
        if becameActive || (isActive && !pathIsEmpty) || (isActive && tabsReordered) {
            DispatchQueue.main.async { [weak vc] in
                vc?.syncDepth(allowHeal: becameActive || tabsReordered)
                if tabsReordered {
                    vc?.bindInnerVerticalScrollView(force: true)
                }
            }
            if tabsReordered {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak vc] in
                    vc?.syncDepth(allowHeal: true)
                    vc?.bindInnerVerticalScrollView(force: true)
                }
            }
        }
        if shouldScrollTop {
            DispatchQueue.main.async { [weak vc] in
                vc?.scrollPrimaryContentToTop()
            }
        }
    }

    final class ObserverVC: UIViewController, UIGestureRecognizerDelegate {
        var wasActive = false
        var pathIsEmpty = true
        var lastScrollTopTick = 0
        var lastRebindToken = ""
        var isForceExpandDock = false
        var onAtRootChange: ((Bool) -> Void)?
        var onForceExpandDock: (() -> Void)?
        var onHealStalePath: (() -> Void)?
        private var fgObserver: NSObjectProtocol?
        private weak var attachedHostView: UIView?
        private var scrollTouchProbe: UIPanGestureRecognizer?
        private weak var attachedTabBar: UITabBar?
        private var tabBarTapProbe: UITapGestureRecognizer?
        private weak var trackedDockScrollView: UIScrollView?
        private var dockOffsetObs: NSKeyValueObservation?
        private var didScrollAwayFromTop = false
        private var expandWorkItem: DispatchWorkItem?
        private var didLeaveRootViaPush = false
        private var needsPostPopRearm = false
        private var rearmWorkItem: DispatchWorkItem?
        private var rearmSettleWorkItem: DispatchWorkItem?

        private func rootHostVC() -> UIViewController? {
            if let nav = navigationController {
                guard let rootVC = nav.viewControllers.first, nav.topViewController === rootVC else { return nil }
                return rootVC
            }
            return parent
        }

        private func isEligibleInnerVerticalScrollView(_ sv: UIScrollView, in window: UIWindow) -> Bool {
            guard sv.window === window, !sv.isHidden, sv.alpha > 0.01, sv.isScrollEnabled else { return false }
            if sv.isPagingEnabled && sv.contentSize.width > sv.bounds.width + 10 { return false }
            if sv.alwaysBounceHorizontal && !sv.alwaysBounceVertical { return false }
            if sv.contentSize.width > sv.bounds.width + 20 && sv.contentSize.height <= sv.bounds.height + 2 { return false }
            let frame = sv.convert(sv.bounds, to: window)
            let vis = frame.intersection(window.bounds)
            guard !vis.isNull, vis.width >= 140, vis.height >= 180 else { return false }
            // Must be horizontally centered on screen (excludes off-screen adjacent pager cells).
            guard frame.midX >= window.bounds.minX - 4 && frame.midX <= window.bounds.maxX + 4 else { return false }
            return true
        }

        private func installTouchProbeIfNeeded() {
            guard #available(iOS 26.0, *), let tbc = tabBarController else { return }
            if attachedTabBar !== tbc.tabBar || tabBarTapProbe == nil {
                if let oldBar = attachedTabBar, let oldTap = tabBarTapProbe {
                    oldBar.removeGestureRecognizer(oldTap)
                }
                let tap = UITapGestureRecognizer(target: self, action: #selector(handleTabBarTapProbe(_:)))
                tap.cancelsTouchesInView = false
                tap.delaysTouchesBegan = false
                tap.delaysTouchesEnded = false
                tap.delegate = self
                tbc.tabBar.addGestureRecognizer(tap)
                attachedTabBar = tbc.tabBar
                tabBarTapProbe = tap
            }
            guard let hostView = rootHostVC()?.view else { return }
            if attachedHostView === hostView, scrollTouchProbe != nil { return }
            if let oldView = attachedHostView, let oldProbe = scrollTouchProbe {
                oldView.removeGestureRecognizer(oldProbe)
            }
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handleScrollTouchProbe(_:)))
            pan.cancelsTouchesInView = false
            pan.delaysTouchesBegan = false
            pan.delaysTouchesEnded = false
            pan.delegate = self
            hostView.addGestureRecognizer(pan)
            attachedHostView = hostView
            scrollTouchProbe = pan
        }

        @objc private func handleTabBarTapProbe(_ tap: UITapGestureRecognizer) {
            guard wasActive, tap.state == .ended else { return }
            NotificationCenter.default.post(name: .stvDockDidExpand, object: nil)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        @objc private func handleScrollTouchProbe(_ pan: UIPanGestureRecognizer) {
            guard #available(iOS 26.0, *), let tbc = tabBarController else { return }
            // Only rebind on touch-down (.began) so we never interrupt an in-flight UIKit scroll-minimize gesture.
            guard pan.state == .began else { return }
            guard let hostVC = rootHostVC(), let hostView = hostVC.view, let window = hostView.window else { return }

            let pt = pan.location(in: hostView)
            var cursor = hostView.hitTest(pt, with: nil)
            while let v = cursor, v !== hostView {
                if let sv = v as? UIScrollView, isEligibleInnerVerticalScrollView(sv, in: window) {
                    if needsPostPopRearm || rearmWorkItem != nil {
                        didLeaveRootViaPush = false
                        needsPostPopRearm = false
                        rearmWorkItem?.cancel()
                        rearmWorkItem = nil
                        rearmSettleWorkItem?.cancel()
                        rearmSettleWorkItem = nil
                        expandWorkItem?.cancel()
                        expandWorkItem = nil
                        if !tbc.isTabBarHidden {
                            hostVC.setContentScrollView(nil, for: .bottom)
                            tbc.tabBarMinimizeBehavior = .never
                            if !isForceExpandDock {
                                tbc.tabBarMinimizeBehavior = .onScrollDown
                            }
                            hostVC.setContentScrollView(sv, for: .bottom)
                            observeDockScrollView(sv)
                        } else {
                            bindToHost(sv, hostVC: hostVC, force: true)
                        }
                        return
                    }
                    let y = sv.contentOffset.y + sv.adjustedContentInset.top
                    let scrollingDown = pan.velocity(in: hostView).y < -1 || pan.translation(in: hostView).y < -1
                    if !tbc.isTabBarHidden,
                       !isForceExpandDock,
                       tbc.tabBarMinimizeBehavior == .never,
                       expandWorkItem == nil,
                       (y > 6 || scrollingDown) {
                        tbc.tabBarMinimizeBehavior = .onScrollDown
                        bindToHost(sv, hostVC: hostVC, force: true)
                        return
                    }
                    bindToHost(sv, hostVC: hostVC)
                    return
                }
                cursor = v.superview
            }
        }

        @available(iOS 26.0, *)
        private func bindToHost(_ sv: UIScrollView, hostVC: UIViewController, force: Bool = false) {
            if hostVC.contentScrollView(for: .bottom) === sv {
                if force {
                    hostVC.setContentScrollView(nil, for: .bottom)
                    hostVC.setContentScrollView(sv, for: .bottom)
                }
            } else {
                hostVC.setContentScrollView(sv, for: .bottom)
            }
            observeDockScrollView(sv)
        }

        @available(iOS 26.0, *)
        private func rearmMinimizeBehaviorAfterPop(hostVC: UIViewController) {
            guard needsPostPopRearm,
                  (navigationController?.viewControllers.count ?? 1) <= 1,
                  navigationController?.transitionCoordinator == nil,
                  let tbc = tabBarController,
                  !tbc.isTabBarHidden else { return }

            didLeaveRootViaPush = false
            needsPostPopRearm = false
            expandWorkItem?.cancel()
            expandWorkItem = nil
            rearmWorkItem?.cancel()
            rearmWorkItem = nil
            rearmSettleWorkItem?.cancel()
            rearmSettleWorkItem = nil

            hostVC.setContentScrollView(nil, for: .bottom)
            tbc.tabBarMinimizeBehavior = .never
            tbc.view.setNeedsLayout()

            let rearm = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.rearmWorkItem = nil
                guard self.wasActive,
                      (self.navigationController?.viewControllers.count ?? 1) <= 1,
                      self.navigationController?.transitionCoordinator == nil,
                      let tbc = self.tabBarController,
                      !tbc.isTabBarHidden else { return }
                if !self.isForceExpandDock {
                    tbc.tabBarMinimizeBehavior = .onScrollDown
                }
                self.bindInnerVerticalScrollView(force: true)
            }
            rearmWorkItem = rearm
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: rearm)

            let settle = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.rearmSettleWorkItem = nil
                guard self.wasActive,
                      (self.navigationController?.viewControllers.count ?? 1) <= 1,
                      self.navigationController?.transitionCoordinator == nil,
                      let tbc = self.tabBarController,
                      !tbc.isTabBarHidden,
                      let hostVC = self.rootHostVC() else { return }
                if !self.isForceExpandDock && tbc.tabBarMinimizeBehavior != .onScrollDown {
                    tbc.tabBarMinimizeBehavior = .onScrollDown
                }
                if hostVC.contentScrollView(for: .bottom) == nil {
                    self.bindInnerVerticalScrollView(force: true)
                } else {
                    self.bindInnerVerticalScrollView(force: false)
                }
            }
            rearmSettleWorkItem = settle
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: settle)
        }

        @available(iOS 26.0, *)
        private func observeDockScrollView(_ sv: UIScrollView) {
            if trackedDockScrollView === sv, dockOffsetObs != nil { return }
            dockOffsetObs?.invalidate()
            expandWorkItem?.cancel()
            trackedDockScrollView = sv
            let initY = sv.contentOffset.y + sv.adjustedContentInset.top
            didScrollAwayFromTop = initY > 36

            dockOffsetObs = sv.observe(\.contentOffset, options: [.new]) { [weak self] scrollView, _ in
                guard let self else { return }
                let y = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
                if y > 36 {
                    self.didScrollAwayFromTop = true
                    self.expandWorkItem?.cancel()
                } else if y <= 6 && self.didScrollAwayFromTop {
                    self.didScrollAwayFromTop = false
                    self.scheduleExpandDockAtTop()
                }
            }
        }

        @available(iOS 26.0, *)
        private func scheduleExpandDockAtTop() {
            expandWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self, let tbc = self.tabBarController, !tbc.isTabBarHidden else { return }
                // Drive expansion through SwiftUI's bound TabBarMinimizeBehavior (held for 320ms so the
                // spring animation completes cleanly instead of coalescing into a 1-frame no-op).
                self.onForceExpandDock?()
                if tbc.tabBarMinimizeBehavior == .onScrollDown {
                    tbc.tabBarMinimizeBehavior = .never
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak tbc] in
                        if tbc?.tabBarMinimizeBehavior == .never {
                            tbc?.tabBarMinimizeBehavior = .onScrollDown
                        }
                    }
                }
            }
            expandWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: item)
        }

        /// Binds the active inner vertical `UIScrollView` on iOS 26+ so every root tab (Home, Category, Music, Novel, TVBox, Profile, Search)
        /// reliably drives native `TabView.tabBarMinimizeBehavior(.onScrollDown)` even after sub-tab switches or pop transitions.
        func bindInnerVerticalScrollView(force: Bool = false) {
            guard #available(iOS 26.0, *), tabBarController != nil else { return }
            installTouchProbeIfNeeded()
            guard let hostVC = rootHostVC(), let rootView = hostVC.view, let window = rootView.window else { return }

            if !force,
               let current = hostVC.contentScrollView(for: .bottom),
               current.isDescendant(of: rootView),
               isEligibleInnerVerticalScrollView(current, in: window) {
                observeDockScrollView(current)
                return
            }

            var best: (sv: UIScrollView, depth: Int, score: Int, area: CGFloat)?
            func scan(_ v: UIView, depth: Int) {
                guard !v.isHidden, v.alpha > 0.01 else { return }
                if let sv = v as? UIScrollView, isEligibleInnerVerticalScrollView(sv, in: window) {
                    let vis = sv.convert(sv.bounds, to: window).intersection(window.bounds)
                    let area = vis.width * vis.height
                    var score = 0
                    if sv.alwaysBounceVertical && !sv.alwaysBounceHorizontal { score += 4 }
                    if sv.contentSize.height > sv.bounds.height + 1 { score += 2 }
                    if sv.contentSize.width <= sv.bounds.width + 4 { score += 1 }
                    if let cur = best {
                        // Prefer deeper (inner) vertical scroll view when both are large vertical containers,
                        // otherwise prefer higher score / larger visible area.
                        let isInnerChild = sv.isDescendant(of: cur.sv) && vis.height >= 220
                        let isOuterParent = cur.sv.isDescendant(of: sv) && cur.area >= 140 * 220
                        if isInnerChild || (!isOuterParent && (score > cur.score || (score == cur.score && area > cur.area))) {
                            best = (sv, depth, score, area)
                        }
                    } else {
                        best = (sv, depth, score, area)
                    }
                }
                for sub in v.subviews { scan(sub, depth: depth + 1) }
            }
            scan(rootView, depth: 0)
            guard let target = best?.sv else { return }
            bindToHost(target, hostVC: hostVC, force: force)
        }

        /// Finds the primary visible vertical `UIScrollView` inside the active root tab and scrolls it to top.
        /// Works uniformly across all root tabs (Home paged sources, Category, Music, Novel, TVBox, Profile, Search)
        /// without triggering data reloads or interrupting media playback (#122).
        func scrollPrimaryContentToTop() {
            guard let rootView = navigationController?.topViewController?.view ?? parent?.view,
                  let window = rootView.window else { return }
            let screenBounds = window.bounds
            var best: (scrollView: UIScrollView, score: CGFloat)?

            func inspect(_ view: UIView) {
                guard !view.isHidden, view.alpha > 0.01 else { return }
                if let sv = view as? UIScrollView, sv.isScrollEnabled {
                    let frameInWin = sv.convert(sv.bounds, to: window)
                    let visible = frameInWin.intersection(screenBounds)
                    let topY = -sv.adjustedContentInset.top
                    let verticallyScrollable = sv.contentSize.height > sv.bounds.height + 1 || sv.contentOffset.y > topY + 1
                    let notPureHorizontal = !(sv.contentSize.width > sv.bounds.width + 20 && sv.contentSize.height <= sv.bounds.height + 1)
                    if visible.width >= 120 && visible.height >= 160 && verticallyScrollable && notPureHorizontal {
                        let area = visible.width * visible.height
                        // Prefer the deepest/most visible vertical scroll view (e.g. active page inside HomeView's horizontal pager).
                        let offsetBonus: CGFloat = sv.contentOffset.y > topY + 1 ? 10_000_000 : 0
                        let score = area + offsetBonus
                        if best == nil || score >= best!.score {
                            best = (sv, score)
                        }
                    }
                }
                for sub in view.subviews {
                    inspect(sub)
                }
            }

            inspect(rootView)
            if let sv = best?.scrollView {
                let topY = -sv.adjustedContentInset.top
                if sv.contentOffset.y > topY + 1 {
                    sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: topY), animated: true)
                }
            }
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isHidden = true
            view.isUserInteractionEnabled = false
            fgObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.syncDepth(allowHeal: true)
            }
        }

        deinit {
            dockOffsetObs?.invalidate()
            expandWorkItem?.cancel()
            rearmWorkItem?.cancel()
            rearmSettleWorkItem?.cancel()
            if let fgObserver { NotificationCenter.default.removeObserver(fgObserver) }
            if let oldView = attachedHostView, let oldProbe = scrollTouchProbe {
                oldView.removeGestureRecognizer(oldProbe)
            }
            if let oldBar = attachedTabBar, let oldTap = tabBarTapProbe {
                oldBar.removeGestureRecognizer(oldTap)
            }
        }

        private func applyNativeTabBarHidden(_ hidden: Bool, animated: Bool) {
            if #available(iOS 18.0, *) {
                guard let tbc = tabBarController, tbc.isTabBarHidden != hidden else { return }
                tbc.setTabBarHidden(hidden, animated: animated)
            }
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            let isReturningToRoot = (navigationController?.viewControllers.count ?? 1) <= 1
            if isReturningToRoot && didLeaveRootViaPush {
                needsPostPopRearm = true
            }
            if let coord = navigationController?.transitionCoordinator {
                if !coord.isInteractive && isReturningToRoot {
                    // Non-interactive pop (back button): reveal native tab bar immediately alongside the pop animation.
                    applyNativeTabBarHidden(false, animated: animated)
                    onAtRootChange?(true)
                } else if coord.isInteractive {
                    // Interactive swipe-back: reveal the instant the user commits the pop gesture.
                    coord.notifyWhenInteractionChanges { [weak self] ctx in
                        if !ctx.isCancelled {
                            let atRootNow = (self?.navigationController?.viewControllers.count ?? 1) <= 1
                            if atRootNow {
                                if self?.didLeaveRootViaPush == true {
                                    self?.needsPostPopRearm = true
                                }
                                self?.applyNativeTabBarHidden(false, animated: true)
                                self?.onAtRootChange?(true)
                            }
                        }
                    }
                }
                coord.animate(alongsideTransition: nil) { [weak self] ctx in
                    // Extract `isCancelled` synchronously: UIKit's `_UIViewControllerTransitionCoordinator`
                    // holds an unretained `_mainContext` that is deallocated once the completion returns,
                    // so capturing `ctx` into `DispatchQueue.main.async` crashes with SIGSEGV in objc_msgSend.
                    let allowHeal = !ctx.isCancelled
                    DispatchQueue.main.async {
                        self?.syncDepth(allowHeal: allowHeal)
                    }
                }
            } else {
                if isReturningToRoot {
                    applyNativeTabBarHidden(false, animated: animated)
                    onAtRootChange?(true)
                }
                DispatchQueue.main.async { [weak self] in
                    self?.syncDepth(allowHeal: false)
                }
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            if (navigationController?.viewControllers.count ?? 1) <= 1 {
                NotificationCenter.default.post(name: .stvDockDidExpand, object: nil)
            }
            DispatchQueue.main.async { [weak self] in
                self?.syncDepth(allowHeal: true)
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            let count = navigationController?.viewControllers.count ?? 1
            if count > 1 {
                didLeaveRootViaPush = true
                rearmWorkItem?.cancel()
                rearmWorkItem = nil
                rearmSettleWorkItem?.cancel()
                rearmSettleWorkItem = nil
                applyNativeTabBarHidden(true, animated: animated)
                DispatchQueue.main.async { [weak self] in
                    self?.syncDepth(allowHeal: false)
                }
            }
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            DispatchQueue.main.async { [weak self] in
                self?.syncDepth(allowHeal: false)
            }
        }

        func syncDepth(allowHeal: Bool) {
            guard let nav = navigationController else { return }
            let count = nav.viewControllers.count
            let hasTransition = nav.transitionCoordinator != nil
            let atRootNow = count <= 1
            if !hasTransition {
                applyNativeTabBarHidden(!atRootNow, animated: false)
                if atRootNow {
                    if #available(iOS 26.0, *) {
                        if needsPostPopRearm, let hostVC = rootHostVC() {
                            rearmMinimizeBehaviorAfterPop(hostVC: hostVC)
                        } else if rearmWorkItem == nil {
                            bindInnerVerticalScrollView(force: allowHeal)
                        }
                    } else {
                        bindInnerVerticalScrollView(force: allowHeal)
                    }
                }
            }
            onAtRootChange?(atRootNow)
            if allowHeal && RootTabNavVisibility.shouldHealStalePath(
                navStackCount: count,
                pathIsEmpty: pathIsEmpty,
                hasActiveTransition: hasTransition
            ) {
                onHealStalePath?()
            }
        }
    }
}

struct GlassTabBar: View {
    static let clearance: CGFloat = 72
    @Binding var selection: Int
    let items: [RootTabView.TabItem]
    var onReselect: (Int) -> Void = { _ in }
    @Namespace private var ns
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appVisualTheme) private var visualTheme
    @State private var capsuleStretching = false
    @State private var stretchToken = 0

    // 「搜索」已是 items 中的普通项（可排序/改名/开关），不再有分离的圆形搜索钮。
    private var barContent: some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                ForEach(items) { item in
                    NavBarItem(
                        id: item.id,
                        title: item.title,
                        symbol: item.symbol,
                        glyph: item.glyph,
                        on: item.id == selection,
                        height: 50,
                        ns: ns,
                        stretching: capsuleStretching,
                        vertical: false
                    ) { pick(item.id) }
                        .accessibilityIdentifier("tab.\(item.id)")
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .ymDockSurface(Capsule(style: .continuous))
            .animation(DS.geometryMotion(DS.continuityCapsule, reduce: reduceMotion), value: selection)

        }
    }

    var body: some View {
        Group {
            if visualTheme == .liquidGlass {
                LiquidGlassGroup(spacing: 10) { barContent }
            } else {
                barContent
            }
        }
        .frame(maxWidth: 440)
        .padding(.horizontal, DS.Space.page)
        .padding(.bottom, -6)
    }

    private func pick(_ i: Int) {
        if i == selection {
            onReselect(i)
        } else {
            withAnimation(DS.motion(DS.continuityCapsule, reduce: reduceMotion)) {
                selection = i
            }
            triggerCapsuleStretch()
        }
    }

    private func triggerCapsuleStretch() {
        guard !reduceMotion else { return }
        stretchToken &+= 1
        let token = stretchToken
        withAnimation(.easeOut(duration: 0.14)) { capsuleStretching = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            guard stretchToken == token else { return }
            withAnimation(DS.continuityCapsule) { capsuleStretching = false }
        }
    }
}

/// One destination of the Yimeng-faithful tab bar / rail: hand-drawn double-pass crayon glyph + sliding obsidian/cream pill.
private struct NavBarItem: View {
    let id: Int
    let title: String
    let symbol: String
    let glyph: YMTabGlyph?
    let on: Bool
    let height: CGFloat
    let ns: Namespace.ID
    var stretching: Bool = false
    var vertical: Bool = false
    /// 侧边导航展开：图标+文字横排；收起：只图标。底部胶囊恒为图标上、文字下。
    var horizontal: Bool = false
    var showsTitle: Bool = true
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appVisualTheme) private var visualTheme

    @ViewBuilder
    private var icon: some View {
        if let glyph {
            YMTabIcon(glyph: glyph, size: horizontal ? 22 : 21, active: on)
        } else {
            Image(systemName: symbol)
                .font(.stv(horizontal ? 18 : 17, weight: on ? .semibold : .regular))
                .frame(height: 21)
        }
    }

    var body: some View {
        Button(action: action) {
            Group {
                if horizontal && showsTitle {
                    HStack(spacing: LayoutMetrics.sideNavIconTextSpacing) {
                        icon.frame(width: LayoutMetrics.sideNavIconSlotWidth)
                        // 每项都有手绘图案（与 DSPageTitle 同语言）：文字下波浪线 + 右上小星星。
                        // 选中态强调色实绘，未选中态同图案淡绘；星星槽恒占位（动态宽公式已预留），
                        // 切换选中不挤动文字。波浪宽随文字宽伸展，波数随字数加密、封顶防过密。
                        HStack(spacing: LayoutMetrics.sideNavDoodleSpacing) {
                            Text(title)
                                .font(.stv(LayoutMetrics.sideNavTitleFontSize, weight: on ? .bold : .medium))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .overlay(alignment: .bottomLeading) {
                                    YMCrayonWave(waves: max(2, min(10, title.count)))
                                        .stroke(STVTheme.accent.opacity(on ? 1 : 0.38),
                                                style: StrokeStyle(lineWidth: on ? 2.2 : 1.8, lineCap: .round, lineJoin: .round))
                                        .frame(height: 5)
                                        .offset(y: 5)
                                        .accessibilityHidden(true)
                                }
                            YMDoodleSparkle()
                                .fill(STVTheme.accent.opacity(on ? 1 : 0.45))
                                .frame(width: LayoutMetrics.sideNavDoodleWidth, height: LayoutMetrics.sideNavDoodleWidth)
                                .rotationEffect(.degrees(12))
                                .offset(y: -6)
                                .layoutPriority(1)
                                .accessibilityHidden(true)
                        }
                        .transition(.opacity)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, LayoutMetrics.sideNavRowHorizontalPadding)
                } else if horizontal {
                    // 侧边栏收起态只图标：图标居中；选中时右上小星点（手绘图案的收起态版本）。
                    icon
                        .overlay(alignment: .topTrailing) {
                            if on {
                                YMDoodleSparkle()
                                    .fill(STVTheme.accent)
                                    .frame(width: 8, height: 8)
                                    .offset(x: 7, y: -3)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(maxWidth: .infinity)
                } else {
                    VStack(spacing: 3) {
                        icon
                        if showsTitle {
                            Text(title)
                                .font(.stv(10, weight: on ? .bold : .medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }
                }
            }
            .foregroundStyle(on ? YMTheme.accent(scheme) : YMTheme.fg(scheme).opacity(0.72))
            .frame(maxWidth: .infinity).frame(height: height)
            .background {
                if on {
                    let stretchX: CGFloat = (stretching && !reduceMotion) ? (vertical ? 0.85 : 1.15) : 1.0
                    let stretchY: CGFloat = (stretching && !reduceMotion) ? (vertical ? 1.15 : 0.85) : 1.0
                    let fill: Color = visualTheme == .liquidGlass
                        ? (scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08))
                        : (scheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.07))
                    // 侧边栏选中行是贴合行宽的圆角矩形高亮；底部胶囊保持胶囊形。
                    let pill = Group {
                        if horizontal {
                            RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous).fill(fill)
                        } else {
                            Capsule(style: .continuous).fill(fill)
                        }
                    }
                    if reduceMotion {
                        pill.transaction { $0.animation = nil }
                    } else {
                        pill
                            .scaleEffect(x: stretchX, y: stretchY)
                            .matchedGeometryEffect(id: "pill", in: ns)
                    }
                }
            }
            .contentShape(horizontal
                ? AnyShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                : AnyShape(Capsule(style: .continuous)))
        }
        .buttonStyle(PressScale(scale: 0.94))
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// iPad / 宽屏贴左全高侧边栏：单块表面从顶到底（背景越过上下安全区贴满屏幕左缘），
/// 搜索、导航项与底部收起/展开按钮同列一体，不再是悬浮胶囊 + 分离按钮。
/// 展开态图标+文字横排、栏宽按最长标题字宽动态钳制（148–268pt，见 LayoutMetrics），
/// 收起 72pt 只图标、隐藏 0 不变；展开态由根视图 @AppStorage 持久化，
/// 宽度与内容区 leading inset 共用同一份量测值同步过渡，不遮挡不留空。
/// 材质与全站卡片一致：STVTheme.card(opacity: cardOpacity) 地面 + cardBorder 右侧发丝线
/// （即 dsCard 的地面 token，只是贴边全高不取圆角/虚线描边）。
struct SideNavigationBar: View {
    @Binding var selection: Int
    let items: [RootTabView.TabItem]
    /// 「片库」侧栏专属入口（收藏/历史聚合）；搜索已进 items 统一排序，不再单独置顶。
    var libraryTag: Int? = nil
    @Binding var expanded: Bool
    /// 完全隐藏：收起态再点切换按钮即隐藏，只留根层左边缘手柄唤回。
    @Binding var hidden: Bool
    /// 展开态动态栏宽（根视图按最长标题量测注入，与内容 inset 同一份值）。
    var expandedWidth: CGFloat = LayoutMetrics.sideNavExpandedMinWidth
    var onReselect: (Int) -> Void = { _ in }
    @Namespace private var ns
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    /// 读 environment 而非静态单例：卡片透明度滑杆拖动时侧边栏随全站卡片一起失效重绘。
    @Environment(\.stvCardOpacity) private var cardOpacity
    @State private var capsuleStretching = false
    @State private var stretchToken = 0

    private var railWidth: CGFloat {
        // 与 LayoutMetrics.railWidth 同口径：隐藏 0 / 收起 72 / 展开动态宽（再钳制一次），
        // 栏宽与内容 inset 恒等，不再隐藏态仍占 72pt 隐形压内容。
        let clamped = min(max(expandedWidth, LayoutMetrics.sideNavExpandedMinWidth),
                          LayoutMetrics.sideNavExpandedMaxWidth)
        return hidden ? 0 : (expanded ? clamped : LayoutMetrics.sideNavCollapsedWidth)
    }

    var body: some View {
        VStack(spacing: DS.Space.xs) {
            // 导航列可滚动、切换按钮钉底：台前调度矮窗（宽 >= 600 但高不足）行不被裁掉。
            ScrollView(showsIndicators: false) {
                VStack(spacing: DS.Space.xs) {
                    ForEach(items) { item in
                        NavBarItem(
                            id: item.id,
                            title: item.title,
                            symbol: item.symbol,
                            glyph: item.glyph,
                            on: item.id == selection,
                            height: 48,
                            ns: ns,
                            stretching: capsuleStretching,
                            vertical: true,
                            horizontal: true,
                            showsTitle: expanded
                        ) { pick(item.id) }
                            .accessibilityIdentifier("tab.\(item.id)")
                    }
                }
                .frame(maxWidth: .infinity)
            }
            if let libraryTag {
                NavBarItem(
                    id: libraryTag, title: "片库", symbol: "play.square.stack.fill", glyph: nil,
                    on: selection == libraryTag, height: 48, ns: ns,
                    stretching: capsuleStretching, vertical: true, horizontal: true,
                    showsTitle: expanded
                ) { pick(libraryTag) }
                    .accessibilityIdentifier("tab.library")
            }
            Rectangle()
                .fill(STVTheme.hairline)
                .frame(height: 1)
            toggleButton
        }
        // 行内边距：展开 12（动态宽公式的外边距）/ 收起 10（行宽 52，图标正好居中）。
        .padding(.horizontal, expanded ? LayoutMetrics.sideNavOuterHorizontalPadding : 10)
        .padding(.vertical, DS.Space.md)
        .frame(width: railWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        // 收起过渡中文字不溢出栏外压到内容区；背景在 clipped 之后加，不被裁掉全高延伸。
        .clipped()
        .background { sidebarGround }
        .animation(DS.motion(DS.continuityCapsule, reduce: reduceMotion), value: expanded)
        .animation(DS.motion(DS.continuityCapsule, reduce: reduceMotion), value: hidden)
        // 改名改宽与展开/收起同曲线，栏体不先跳、内容 inset 不后追。
        .animation(DS.motion(DS.continuityCapsule, reduce: reduceMotion), value: railWidth)
        .animation(DS.geometryMotion(DS.continuityCapsule, reduce: reduceMotion), value: selection)
    }

    /// 全高地面：内容列只占安全区（搜索/切换按钮避开状态栏与主屏幕指示条），
    /// 地面本身越过上下安全区贴满顶底，右侧 1pt 发丝线与内容区分隔。
    private var sidebarGround: some View {
        ZStack(alignment: .trailing) {
            Rectangle().fill(STVTheme.card(opacity: cardOpacity))
            Rectangle().fill(STVTheme.cardBorder).frame(width: 1)
        }
        .ignoresSafeArea(edges: [.top, .bottom])
    }

    /// 收起/隐藏切换：展开→收起（只图标），收起→完全隐藏（图标也收进去，
    /// 只留左边缘手柄唤回）。侧边栏内部底行，与导航行同高同列。
    private var toggleButton: some View {
        Button {
            DS.tick()
            withAnimation(DS.motion(DS.continuityCapsule, reduce: reduceMotion)) {
                if expanded {
                    expanded = false
                } else {
                    hidden = true
                }
            }
        } label: {
            Group {
                if expanded {
                    HStack(spacing: LayoutMetrics.sideNavIconTextSpacing) {
                        Image(systemName: "chevron.left")
                            .font(.stv(14, weight: .semibold))
                            .frame(width: LayoutMetrics.sideNavIconSlotWidth)
                        // 与导航项同手绘语言（淡绘版）：波浪下划线 + 右上小星星，每行文字旁/下都有图案。
                        HStack(spacing: LayoutMetrics.sideNavDoodleSpacing) {
                            Text("收起")
                                .font(.stv(LayoutMetrics.sideNavTitleFontSize, weight: .medium))
                                .lineLimit(1)
                                .overlay(alignment: .bottomLeading) {
                                    YMCrayonWave(waves: 2)
                                        .stroke(STVTheme.accent.opacity(0.38),
                                                style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                                        .frame(height: 5)
                                        .offset(y: 5)
                                        .accessibilityHidden(true)
                                }
                            YMDoodleSparkle()
                                .fill(STVTheme.accent.opacity(0.45))
                                .frame(width: LayoutMetrics.sideNavDoodleWidth, height: LayoutMetrics.sideNavDoodleWidth)
                                .rotationEffect(.degrees(12))
                                .offset(y: -6)
                                .layoutPriority(1)
                                .accessibilityHidden(true)
                        }
                        .transition(.opacity)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, LayoutMetrics.sideNavRowHorizontalPadding)
                } else {
                    Image(systemName: "chevron.left")
                        .font(.stv(14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
            }
            .foregroundStyle(YMTheme.fg(scheme).opacity(0.72))
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
        }
        .buttonStyle(PressScale(scale: 0.94))
        .accessibilityLabel(expanded ? "收起导航" : "隐藏导航")
        .accessibilityIdentifier("sidenav.toggle")
    }

    private func pick(_ i: Int) {
        if i == selection {
            onReselect(i)
        } else {
            withAnimation(DS.motion(DS.continuityCapsule, reduce: reduceMotion)) {
                selection = i
            }
            triggerCapsuleStretch()
        }
    }

    private func triggerCapsuleStretch() {
        guard !reduceMotion else { return }
        stretchToken &+= 1
        let token = stretchToken
        withAnimation(.easeOut(duration: 0.14)) { capsuleStretching = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            guard stretchToken == token else { return }
            withAnimation(DS.continuityCapsule) { capsuleStretching = false }
        }
    }
}
