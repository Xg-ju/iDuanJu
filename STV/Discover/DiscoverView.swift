import SwiftUI

/// 导航栏「发现」页：默认落地抖音全屏流（记住上次平台/频道，首次抖音/推荐），
/// 其他平台是「切换平台」按钮 + 网格内容。平台是一条数据（`DiscoverPlatform`），
/// 换平台只换 `current`，页面本身不跳转，导航状态始终是干净的。
struct PlatformDiscoverView: View {
    @ObservedObject private var status = DiscoverStatusStore.shared
    @StateObject private var search = PlatformSearchModel()
    @State private var current: String = DouyinPrefs.lastPlatformId
    @State private var showLogin = false
    @State private var showSwitcher = false
    @State private var showMarket = false
    @State private var reloadToken = 0
    @Environment(\.layoutMetrics) private var layout

    private var platform: DiscoverPlatform {
        DiscoverPlatform.find(current) ?? DiscoverPlatform.all[0]
    }

    /// 抖音平台对象（常驻预加载层用）：发现页一打开就把抖音层挂上预加载，
    /// 切到抖音时内容/首条缓冲已就绪，不再现拉转圈。
    private var douyinPlatform: DiscoverPlatform? {
        DiscoverPlatform.find("douyin")
    }

    private var canLogin: Bool {
        platform.supportsCookieLogin && MyDouyinCoreBuiltin.isLinked
    }

    private func switchPlatform(_ item: DiscoverPlatform) {
        search.clear()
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
            if platform.id != "douyin" {
                VStack(spacing: 0) {
                    header
                    if status.isLinked && !status.isInstalled(platform) {
                        notInstalledGuide
                    } else if platform.id == "tvbox" {
                        // TVBox：无源引导 / 片源管理 / 通用网格（源走内核原生解析）。
                        TVBoxHomeView(platform: platform, search: search,
                                      reloadToken: reloadToken)
                            .id(platform.id)
                    } else if platform.id == "live" {
                        LiveHubHomeView()
                            .id(platform.id)
                    } else if platform.id == "iptv" {
                        // 电视直播：用户自备 m3u，本机解析，不经内核（无内置源）。
                        IPTVHomeView()
                            .id(platform.id)
                    } else if platform.id == "ximalaya" {
                        XimalayaHomeView()
                            .id(platform.id)
                    } else if ModeSpec.usesModeBrowser(platform) {
                        // 阶段 C-1：红果/B站走通用模式浏览器（频道全量+筛选+收藏夹/多账号）。
                        ModeBrowserView(platform: platform,
                                        search: search,
                                        showsOwnSearch: false,
                                        reloadToken: reloadToken)
                            .id(platform.id)
                    } else {
                        PlatformHomeView(platform: platform,
                                         search: search,
                                         showsOwnSearch: false,
                                         reloadToken: reloadToken)
                            .id(platform.id)
                    }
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
        .accessibilityIdentifier("screen.discover")
    }

    private var header: some View {
        HStack(spacing: 8) {
            switcher
            if platform.id != "live" && platform.id != "iptv" && platform.id != "ximalaya" {
                searchField
                Spacer(minLength: 0)
            } else {
                Spacer()
            }
            if canLogin {
                Button {
                    DS.tick()
                    showLogin = true
                } label: {
                    Image(systemName: "person.crop.circle")
                        .font(.stv(16, weight: .semibold))
                        .foregroundStyle(STVTheme.accent)
                        .frame(width: 40, height: 40)
                        .background(STVTheme.accentSoft, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("登录\(platform.name)")
            }
        }
        .padding(.horizontal, layout.useRail ? 28 : 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    /// 「切换平台」按钮：点开形态分组 sheet（常用置顶 + 状态灯 + 登录态），
    /// 选中即刻换成该平台的内容。按钮上直接显示当前平台名。
    private var switcher: some View {
        Button {
            DS.tick()
            showSwitcher = true
        } label: {
            // 平台名 + 平台图标，高度随字号自适应（不再写死 40pt，放大字号不裁字）。
            AdaptiveChip(leadingSymbol: platform.symbol, symbolSize: 15, horizontalPadding: 16, height: DS.Metric.menuHeight) {
                Text(platform.name)
                    .dsFont(15, .semibold, relativeTo: .subheadline)
                    .foregroundStyle(STVTheme.text)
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
        VStack(spacing: 14) {
            Image(systemName: platform.symbol)
                .font(.stv(30, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 64, height: 64)
                .background(platform.tint.opacity(0.55),
                            in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            Text("\(platform.name)还没安装")
                .font(.stv(17, weight: .bold)).foregroundStyle(STVTheme.text)
            Text("\(platform.name)由内核插件提供，装好后这里就能直接打开。")
                .font(.stv(13)).foregroundStyle(STVTheme.secondary)
                .multilineTextAlignment(.center)
            Button {
                DS.tick()
                showMarket = true
            } label: {
                Text("去插件市场安装")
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

    /// 搜索框挪到切换按钮右侧：图标 + 当前平台内的搜索。
    private var searchField: some View {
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
                    DS.tick()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(STVTheme.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .searchBarWidth()
        .background(STVTheme.glass, in: Capsule())
        .overlay(Capsule().stroke(STVTheme.glassBorder, lineWidth: 0.7))
        .accessibilityIdentifier("discover.search")
    }
}
