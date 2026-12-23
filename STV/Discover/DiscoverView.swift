import SwiftUI

/// 导航栏「发现」页：一个「切换平台」按钮 + 当前平台的内容。
/// 平台是一条数据（`DiscoverPlatform`），换平台只换 `current`，页面本身不跳转，
/// 所以从作品进详情再返回时，导航状态始终是干净的。
struct PlatformDiscoverView: View {
    @StateObject private var status = DiscoverStatusStore()
    @StateObject private var search = PlatformSearchModel()
    @State private var current: String = DiscoverPlatform.all.first?.id ?? "douyin"
    @State private var showLogin = false
    @State private var reloadToken = 0
    @Environment(\.layoutMetrics) private var layout

    private var platform: DiscoverPlatform {
        DiscoverPlatform.find(current) ?? DiscoverPlatform.all[0]
    }

    private var canLogin: Bool {
        platform.supportsCookieLogin && MyDouyinCoreBuiltin.isLinked
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            PlatformHomeView(platform: platform,
                             search: search,
                             showsOwnSearch: false,
                             reloadToken: reloadToken)
                .id(platform.id)
        }
        .background(STVTheme.bg.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task {
            AchievementCenter.shared.noteTab(RootTabView.platformsTabId)
            AchievementCenter.shared.notePlatform(current)
            await status.refresh()
        }
        .sheet(isPresented: $showLogin) {
            CoreLoginSheet(platform: platform)
                .onDisappear {
                    reloadToken += 1
                    Task { await status.refresh() }
                }
        }
        .accessibilityIdentifier("screen.discover")
    }

    private var header: some View {
        HStack(spacing: 8) {
            switcher
            searchField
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

    /// 「切换平台」按钮：点开就是平台列表，选中即刻换成该平台的内容。
    /// 按钮上直接显示当前平台名，不用再猜现在在看哪个平台。
    private var switcher: some View {
        Menu {
            ForEach(DiscoverPlatform.all) { item in
                Button {
                    guard item.id != current else { return }
                    DS.tick()
                    search.clear()
                    current = item.id
                    AchievementCenter.shared.notePlatform(item.id)
                } label: {
                    if item.id == current {
                        Label(item.name, systemImage: "checkmark")
                    } else {
                        Label(item.name, systemImage: item.symbol)
                    }
                }
            }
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
        .frame(maxWidth: .infinity)
        .background(STVTheme.glass, in: Capsule())
        .overlay(Capsule().stroke(STVTheme.glassBorder, lineWidth: 0.7))
        .accessibilityIdentifier("discover.search")
    }
}
