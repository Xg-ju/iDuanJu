import SwiftUI

/// 平台内搜索状态（每平台一份，切平台保留搜索词）。
@MainActor
final class PlatformSearchModel: ObservableObject {
    @Published var keyword = "" {
        didSet {
            // 删光输入即退出搜索态，不留已提交 term 继续展示旧结果。
            if keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { term = nil }
        }
    }
    @Published var term: String?

    func submit() {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        term = trimmed.isEmpty ? nil : trimmed
    }

    func clear() {
        keyword = ""
        term = nil
    }
}

/// 导航栏「发现」页：默认落地抖音全屏流（记住上次平台/频道，首次抖音/推荐），
/// 其他平台是「切换平台」按钮 + 网格内容。平台是一条数据（`DiscoverPlatform`），
/// 换平台只换 `current`，页面本身不跳转，导航状态始终是干净的。
struct PlatformDiscoverView: View {
    @ObservedObject private var status = DiscoverStatusStore.shared
    /// 每平台一份搜索模型（收敛批6 切平台保留状态：搜索词/频道/滚动都不销毁）。
    @State private var searchModels: [String: PlatformSearchModel] = {
        let current = DouyinPrefs.lastPlatformId
        return current == "douyin" ? [:] : [current: PlatformSearchModel()]
    }()
    @StateObject private var fallbackSearch = PlatformSearchModel()
    /// 已访问的非抖音平台（常驻层，上限 6 个最近的，防内存无限涨）。
    @State private var visited: [String] = {
        let current = DouyinPrefs.lastPlatformId
        return current == "douyin" ? [] : [current]
    }()
    @State private var current: String = DouyinPrefs.lastPlatformId
    @State private var showLogin = false
    @State private var showSwitcher = false
    @State private var showMarket = false
    @State private var showProxy = false
    @State private var reloadToken = 0

    private var platform: DiscoverPlatform {
        DiscoverPlatform.find(current) ?? DiscoverPlatform.all[0]
    }

    /// 抖音平台对象（常驻预加载层用）：发现页一打开就把抖音层挂上预加载，
    /// 切到抖音时内容/首条缓冲已就绪，不再现拉转圈。
    private var douyinPlatform: DiscoverPlatform? {
        DiscoverPlatform.find("douyin")
    }

    private func switchPlatform(_ item: DiscoverPlatform) {
        // 不再 clear 搜索、不再销毁页面：切回来频道/滚动/搜索词原样。
        if item.id != "douyin" {
            if searchModels[item.id] == nil { searchModels[item.id] = PlatformSearchModel() }
            visited.removeAll { $0 == item.id }
            visited.append(item.id)
            while visited.count > 6 {
                let evicted = visited.removeFirst()
                if evicted != item.id { searchModels[evicted] = nil }
            }
        }
        current = item.id
        DouyinPrefs.lastPlatformId = item.id
        PlatformRecents.note(item.id)
        PlatformSwitcherCache.shared.warm()
        AchievementCenter.shared.notePlatform(item.id)
    }

    var body: some View {
        ZStack {
            // 抖音常驻层：发现页打开即预加载（隐藏时只拉数据/缓冲、不出声），
            // 切到其他平台也不销毁，切回抖音不重拉、不回顶、当前视频还在。
            if let douyinPlatform {
                DouyinFeedView(
                    platform: douyinPlatform,
                    onSwitchPlatform: { switchPlatform($0) },
                    onLogin: { showLogin = true },
                    reloadToken: reloadToken,
                    isVisible: platform.id == "douyin"
                )
                .id(douyinPlatform.id)
                .opacity(platform.id == "douyin" ? 1 : 0)
                .allowsHitTesting(platform.id == "douyin")
                .accessibilityHidden(platform.id != "douyin")
            }
            // 非抖音平台常驻层（收敛批6）：访问过的平台不销毁，切回保留
            // 频道/滚动/搜索词；隐藏层不吃点击、不进无障碍树。
            ForEach(visited, id: \.self) { id in
                if let item = DiscoverPlatform.find(id) {
                    platformLayer(item)
                        .opacity(platform.id == id ? 1 : 0)
                        .allowsHitTesting(platform.id == id)
                        .accessibilityHidden(platform.id != id)
                }
            }
            if platform.id != "douyin", status.isLinked, !status.isInstalled(platform) {
                // 未装插件引导盖在常驻层上（不替换内容层，装好后原地恢复）。
                notInstalledGuide
                    .background(STVTheme.bg)
                    .floatingTopBar(estimatedHeight: 56) {
                        DSTopBar(verticalPadding: DS.Space.sm) { switcher }
                    }
            }
        }
        .background((platform.id == "douyin" ? Color.black : STVTheme.bg).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task {
            AchievementCenter.shared.noteTab(RootTabView.platformsTabId)
            AchievementCenter.shared.notePlatform(current)
            PlatformSwitcherCache.shared.warm() // 切换弹窗预计算，点开即呈现
            await status.refresh()
        }
        .sheet(isPresented: $showLogin) {
            CoreLoginSheet(platform: platform)
                .onDisappear {
                    reloadToken += 1
                    Task { await status.refresh() }
                }
        }
        .sheet(isPresented: $showSwitcher) {
            PlatformSwitcherSheet(currentID: current) { switchPlatform($0) }
        }
        .sheet(isPresented: $showMarket) {
            PluginMarketplaceSheet(
                focusID: platform.mode,
                onInstalled: { _ in reloadToken += 1 },
                onOpen: { switchPlatform($0) },
                onChanged: { reloadToken += 1 }
            )
        }
        .sheet(isPresented: $showProxy) {
            CoreProxySettingsSheet()
        }
        .onReceive(NotificationCenter.default.publisher(for: .stvOpenPlatformTools)) { note in
            // 我的页状态行跳转：平台插件/代理只在发现页设置（收敛批7）。
            switch note.object as? String {
            case "market": showMarket = true
            case "proxy": showProxy = true
            default: break
            }
        }
        .accessibilityIdentifier("screen.discover")
    }

    @ViewBuilder
    private func platformLayer(_ item: DiscoverPlatform) -> some View {
        let search = searchModels[item.id] ?? fallbackSearch
        if item.id == "tvbox" {
            TVBoxHomeView(platform: item, search: search,
                          reloadToken: reloadToken,
                          discoverSwitcher: AnyView(switcherButton(for: item)))
        } else if item.id == "live" {
            LiveHubHomeView(discoverSwitcher: AnyView(switcherButton(for: item)))
        } else if item.id == "iptv" {
            IPTVHomeView(discoverSwitcher: AnyView(switcherButton(for: item)))
        } else if item.id == "ximalaya" {
            XimalayaHomeView(discoverSwitcher: AnyView(switcherButton(for: item)))
        } else {
            // 全部平台模式统一 ModeBrowser（PlatformHome 旧路径已删除合并）。
            ModeBrowserView(platform: item,
                            search: search,
                            showsOwnSearch: false,
                            reloadToken: reloadToken,
                            discoverSwitcher: AnyView(switcherButton(for: item)))
        }
    }

    /// 「切换平台」按钮：点开形态分组 sheet（常用置顶 + 状态灯 + 登录态），
    /// 选中即刻换成该平台的内容。按钮上直接显示当前平台名。
    private var switcher: some View { switcherButton(for: platform) }

    private func switcherButton(for item: DiscoverPlatform) -> some View {
        Button {
            DS.tick()
            showSwitcher = true
        } label: {
            // 平台名 + 平台图标，高度随字号自适应（不再写死 40pt，放大字号不裁字）。
            AdaptiveChip(leadingSymbol: item.symbol, symbolSize: 15, horizontalPadding: 16, height: DS.Metric.menuHeight) {
                Text(item.name)
                    .dsFont(15, .semibold, relativeTo: .subheadline)
                    .foregroundStyle(STVTheme.text)
                // 选平台标题手绘星星：用户要求保留，样式与官方标题星星一致。
                YMDoodleSparkle()
                    .fill(STVTheme.accent)
                    .frame(width: 11, height: 11)
                    .rotationEffect(.degrees(12))
                    .accessibilityHidden(true)
                Image(systemName: "chevron.down")
                    .font(.stv(11, weight: .bold))
                    .foregroundStyle(STVTheme.tertiary)
            }
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityIdentifier("discover.switchPlatform")
    }

    /// 当前平台的插件还没装（比如上次停在小红书、之后把插件删了）：
    /// 不进空壳页，给安装引导。
    private var notInstalledGuide: some View {
        VStack(spacing: DS.Space.s14) {
            Image(systemName: platform.symbol)
                .font(.stv(28, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 64, height: 64)
                .background(platform.tint.opacity(0.55),
                            in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            Text("\(platform.name)还没安装")
                .font(.stv(17, weight: .bold)).foregroundStyle(STVTheme.text)
            Text("\(platform.name)由平台插件提供，装好后这里就能直接打开。")
                .font(.stv(13)).foregroundStyle(STVTheme.secondary)
                .multilineTextAlignment(.center)
            Button {
                DS.tick()
                showMarket = true
            } label: {
                Text("去平台插件安装")
                    .font(.stv(15, weight: .semibold))
                    .foregroundStyle(STVTheme.onAccent)
                    .padding(.horizontal, 22)
                    .frame(height: 44)
                    .background(STVTheme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            Button {
                DS.tick()
                showSwitcher = true
            } label: {
                Text("换个平台")
                    .font(.stv(14, weight: .medium))
                    .foregroundStyle(STVTheme.accent)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 32)
        .accessibilityIdentifier("discover.notInstalled")
    }
}
