import SwiftUI

struct ProfileView: View {
    @State private var message: String?
    @State private var loginPluginID: String?
    @State private var backupBusy: String?
    @State private var refreshTick = 0
    @State private var showUpdateMirror = false
    @State private var showReleaseList = false

    @ObservedObject private var webdav = WebDAVSync.shared
    @ObservedObject private var theme = AppThemeStore.shared
    @ObservedObject private var updater = AppUpdater.shared
    @Environment(\.layoutMetrics) private var layout

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        Text("我的").dsFont(32, .heavy, relativeTo: .largeTitle).foregroundStyle(STVTheme.text)
                            .accessibilityAddTraits(.isHeader)
                        YMDoodleSparkle()
                            .fill(STVTheme.accent)
                            .frame(width: 15, height: 15)
                            .rotationEffect(.degrees(12))
                    }
                    YMAnimatedWave(waves: 3, color: STVTheme.accent.opacity(0.75), lineWidth: 2.2, speed: 1.8, active: false)
                        .frame(width: 62, height: 8)
                }
                // 标题和卡片用同一套水平边距：卡片左缘正好贴住「我的」标题左缘。
                .padding(.horizontal, layout.pagePadding)

                if layout.tier == .expanded {
                    // 两栏严格等宽：宽度由布局给，不由内容 ideal 宽决定（右栏内容不再挤窄左栏）。
                    EqualHSplit(spacing: 20) {
                        VStack(alignment: .leading, spacing: 18) {
                            ProfileAccountSection()
                            ProfileLibrary()
                            // 账号管理：平台账号 + 片源插件账号合成一张卡，放在「我的收藏」下方、「外观与主题」上方。
                            AccountManagementCard(message: $message, loginPluginID: $loginPluginID)
                            ProfileLinks(refreshTick: refreshTick)
                            versionFooter
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        VStack(alignment: .leading, spacing: 18) {
                            ProfileAppearanceSection()
                            updateSection
                            backupAndMaintenance
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    // 卡片自带 16pt 内边距，这里补到 pagePadding，让左缘与标题对齐。
                    .padding(.horizontal, layout.pagePadding - 16)
                    .frame(maxWidth: .infinity)
                } else {
                    VStack(alignment: .leading, spacing: 18) {
                        ProfileAccountSection()
                        ProfileLibrary()
                        AccountManagementCard(message: $message, loginPluginID: $loginPluginID)
                        ProfileAppearanceSection()
                        ProfileLinks(refreshTick: refreshTick)
                        updateSection
                        backupAndMaintenance
                        versionFooter
                    }
                    // 卡片宽度与其它页面一致：只留 pagePadding 边距，不再额外限宽。
                    .padding(.horizontal, layout.pagePadding - 16)
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.top, 8).padding(.bottom, 24)
            // 切 Tab 回来后滚回原来的位置而不是弹回顶部。
            .background(ScrollOffsetKeeper(key: "profile"))
            .compatScrollContent()
        }
        .scrollIndicators(.hidden)
        .scrollTopButton()
        .dsStatusFade()
        .dsAmbient(cool: true)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(item: Binding(get: { loginPluginID.map(LoginTarget.init) }, set: { loginPluginID = $0?.id })) { t in
            PluginLoginSheet(pluginID: t.id) {
                if let p = PluginAccountManager.shared.profile(for: t.id) {
                    message = "已登录：\(p.nickname)"
                }
                if PluginStore.snapshot(t.id)?.manifest.type == .music {
                    Task { _ = await MusicStore.shared.syncCloudPlaylists() }
                }
            }
        }
        .sheet(isPresented: $showUpdateMirror) {
            AppUpdateMirrorSheet(updater: updater) { toast in
                message = toast
            }
        }
        .sheet(isPresented: $showReleaseList) {
            AppReleaseListSheet(updater: updater)
        }
        .dsToast($message, icon: "checkmark.circle.fill", bottom: 16)
    }

    private struct LoginTarget: Identifiable { let id: String }

    @ViewBuilder private var updateSection: some View {
        DSSection("版本列表", separatorInset: 58) {
            DSRow(
                "iOS 版本列表",
                icon: "clock.arrow.circlepath",
                subtitle: "查看全部 iOS 历史版本，可按需手动下载 IPA 升级或回退",
                value: updater.currentVersionString,
                chevron: true
            ) {
                showReleaseList = true
            }
            DSRow(
                "下载加速镜像",
                icon: "network",
                subtitle: "国内网络可配置 GitHub 加速前缀",
                value: updater.mirrorLabel,
                chevron: true
            ) {
                showUpdateMirror = true
            }
        }
    }

    @ViewBuilder private var backupAndMaintenance: some View {
        DSSection(
            "数据备份与迁移",
            footer: "支持 WebDAV 多端同步进度与插件；换证书自签或换机前也可导出本地备份，退到后台会自动写入系统「文件 → 我的 iPhone → i短剧 → AutoBackup」防掉签。",
            separatorInset: 58
        ) {
            DSLinkRow("WebDAV 多端同步", route: Route.webdav, icon: "icloud.and.arrow.up", value: webdav.statusBadge)
            DSRow(
                backupBusy == "export" ? "正在打包备份…" : "导出全量备份",
                icon: "square.and.arrow.up",
                subtitle: "插件、片源、观看历史、收藏、书源与小说"
            ) { Task { await exportBackup() } }
            DSRow(
                backupBusy == "import" ? "正在恢复备份…" : "从备份文件恢复",
                icon: "arrow.down.doc",
                subtitle: "导入 .idjbackup 无损合并恢复"
            ) { Task { await importBackup() } }
        }
        DSSection("维护", separatorInset: 58) {
            maintenance("重启插件运行时", "arrow.counterclockwise") {
                PluginRuntime.unloadAll()
                message = "已重载所有插件运行时"
            }
            maintenance("清空封面缓存", "photo.stack") { await CoverStore.shared.clear(); message = "封面缓存已清空" }
            maintenance("清空播放缓存", "trash") {
                await Task.detached { try? FileManager.default.removeItem(at: EpisodePlaybackLoader.cacheDir) }.value
                message = "播放缓存已清空"
            }
        }
    }

    private var versionFooter: some View {
        Text("所有数据由本机直连上游，观看记录和收藏只保存在本机。\n\(Self.versionText)")
            .dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.tertiary).lineSpacing(3).padding(.horizontal, 20)
            .contentShape(Rectangle())
            .onTapGesture { AchievementCenter.shared.bump("version.tap", threshold: 7) }
    }

    static var versionText: String {
        let i = Bundle.main.infoDictionary
        return "i短剧 \(i?["CFBundleShortVersionString"] as? String ?? "") (\(i?["CFBundleVersion"] as? String ?? ""))"
    }

    private func maintenance(_ t: String, _ icon: String, _ action: @escaping () async -> Void) -> some View {
        DSRow(t, icon: icon) { Task { await action() } }
    }

    private func exportBackup() async {
        guard backupBusy == nil else { return }
        backupBusy = "export"
        defer { backupBusy = nil }
        do {
            let url = try await AppBackup.exportTemporaryFile()
            AchievementCenter.shared.note("backup.used")
            await SystemFilePicker.shareFile(url)
        } catch {
            message = "备份失败：\(error.localizedDescription)"
        }
    }

    private func importBackup() async {
        guard backupBusy == nil else { return }
        let urls = await SystemFilePicker.pick(types: [.data, .json, .item])
        guard let url = urls.first else { return }
        backupBusy = "import"
        defer { backupBusy = nil }
        do {
            let loaded = try await Task.detached(priority: .userInitiated) {
                try SystemFilePicker.readAndClean(url, maxBytes: 128 << 20)
            }.value
            let summary = try await AppBackup.restore(from: loaded.data)
            AchievementCenter.shared.note("backup.used")
            refreshTick += 1
            message = summary.toastText
        } catch CocoaError.fileReadTooLarge {
            message = "备份文件过大（超过 128 MB）"
        } catch {
            message = error.localizedDescription
        }
    }
}

// Every block observes only what it shows: playback progress, plugin installs or a profile refresh re-render one block.

/// 「账号管理」：平台账号 + 片源插件账号合成一张卡，放在「我的收藏」下面、「外观与主题」上面。
private struct AccountManagementCard: View {
    @Binding var message: String?
    @Binding var loginPluginID: String?

    var body: some View {
        DSSection("账号管理", separatorInset: 58) {
            PlatformAccountsCard(rowStyle: true)
            PluginAccountsSection(message: $message, loginPluginID: $loginPluginID, rowStyle: true)
        }
    }
}

private struct PluginAccountsSection: View {
    @Binding var message: String?
    @Binding var loginPluginID: String?
    /// true = 只画「账号管理」卡里的一行（自带弹窗），不单独占一张卡。
    var rowStyle = false
    @State private var showAllSheet = false
    @ObservedObject private var store = PluginStore.shared
    @ObservedObject private var accounts = PluginAccountManager.shared

    /// Music plugin logins belong in the Music module's own account settings, not on the main Profile header.
    private var loginPlugins: [InstalledPlugin] {
        store.visiblePlugins.filter { $0.enabled && $0.manifest.allowsLogin && $0.manifest.type != .music }
    }

    private var pluginSubtitle: String {
        guard !loginPlugins.isEmpty else { return "暂无可登录的片源插件" }
        let logged = loginPlugins.filter { accounts.profile(for: $0.id) != nil }.count
        return logged > 0
            ? "已登录 \(logged)/\(loginPlugins.count) 个，点此管理与同步"
            : "可登录 \(loginPlugins.count) 个片源插件账号，同步观看进度与收藏"
    }

    var body: some View {
        if rowStyle {
            Button { showAllSheet = true } label: {
                DSRowLabel(title: "片源插件账号", icon: "person.2.circle", subtitle: pluginSubtitle, chevron: true).dsRow()
            }
            .buttonStyle(DSRowPress())
            .sheet(isPresented: $showAllSheet) { pluginSheet }
            .accessibilityIdentifier("profile.pluginAccounts")
        } else if loginPlugins.count == 1, let plugin = loginPlugins.first {
            accountCard(plugin)
                .padding(.horizontal, 16)
        } else if loginPlugins.count > 1 {
            let loggedCount = loginPlugins.filter { accounts.profile(for: $0.id) != nil }.count
            Button { showAllSheet = true } label: {
                HStack(spacing: 12) {
                    IconWell(systemName: "person.2.circle", size: 46)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("片源插件账号").dsFont(16, .semibold, relativeTo: .headline).foregroundStyle(STVTheme.text)
                        Text(loggedCount > 0 ? "已登录 \(loggedCount)/\(loginPlugins.count) 个，点此管理与同步" : "可登录 \(loginPlugins.count) 个片源插件账号，同步观看进度与收藏")
                            .dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.tertiary)
                }
                .padding(14)
                .dsCard(20)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .sheet(isPresented: $showAllSheet) { pluginSheet }
        }
    }

    private var pluginSheet: some View {
        AppModalContainer(
            title: "片源插件账号",
            cancelTitle: nil,
            confirmTitle: "完成",
            onConfirm: { showAllSheet = false }
        ) {
            Group {
                if loginPlugins.isEmpty {
                    Text("装一个需要登录的片源插件后，这里可以管理它的账号。")
                        .dsFont(13, relativeTo: .footnote, role: .body)
                        .foregroundStyle(STVTheme.textTertiary)
                        .padding(.horizontal, 4)
                        .padding(.top, 8)
                } else {
                    VStack(spacing: 12) {
                        ForEach(loginPlugins) { plugin in
                            accountCard(plugin)
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private func accountCard(_ plugin: InstalledPlugin) -> some View {
        let pid = plugin.id
        let prof = accounts.profile(for: pid)
        return HStack(spacing: 12) {
            if let prof {
                if !prof.avatarUrl.isEmpty {
                    CoverView(url: prof.avatarUrl, corner: 24, maxPixelSize: CoverPixels.thumb).frame(width: 48, height: 48)
                } else {
                    Circle().fill(STVTheme.accentSoft).frame(width: 48, height: 48)
                        .overlay(Text(String(prof.nickname.prefix(1))).font(.stv(17, weight: .semibold)).foregroundStyle(STVTheme.accent))
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(prof.nickname).dsFont(17, .semibold, relativeTo: .headline).foregroundStyle(STVTheme.text).lineLimit(1)
                        DSTag(text: plugin.manifest.name)
                    }
                    Text(accounts.lastSyncNote[pid] ?? (prof.subtitle.isEmpty ? "已连接，观看进度与收藏自动同步" : prof.subtitle))
                        .dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button {
                    Task {
                        await accounts.syncAccount(pid, force: true)
                        message = accounts.lastSyncNote[pid] ?? "同步完成"
                    }
                } label: {
                    MiniButtonLabel(title: accounts.syncing.contains(pid) ? "同步中" : "同步", tint: STVTheme.accent, ground: STVTheme.accentSoft)
                }
                .buttonStyle(PressScale())
                Button {
                    Task {
                        await accounts.logout(pid)
                        message = "已退出 \(plugin.manifest.name) 账号"
                    }
                } label: { MiniButtonLabel(title: "退出", tint: STVTheme.secondary, ground: STVTheme.glass) }
                .buttonStyle(PressScale())
            } else {
                IconWell(systemName: accounts.supportsQrLogin(pid) ? "qrcode.viewfinder" : "person.crop.circle", size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(plugin.manifest.name) 登录").dsFont(17, .semibold, relativeTo: .headline).foregroundStyle(STVTheme.text).lineLimit(1)
                    Text(accounts.supportsQrLogin(pid) ? "扫码连接账号，同步观看进度与收藏" : "登录插件账号，同步云端记录")
                        .dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button {
                    showAllSheet = false
                    loginPluginID = pid
                } label: {
                    PillButtonLabel(title: accounts.supportsQrLogin(pid) ? "去扫码" : "去登录", small: true)
                }
                .buttonStyle(PressScale())
            }
        }
        .padding(14)
        .dsCard(20)
        .task(id: pid) {
            if accounts.isLoggedIn(pid) { _ = await accounts.refreshProfile(pid, pullAfter: false) }
        }
    }
}

private struct ProfileLibrary: View {
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var theme = AppThemeStore.shared

    /// 数据模型无「已看完」标记（WatchProgress 只有集号/秒数/时长），按可推导口径判未看完：
    /// 当前集进度 <95% 视为未看完；≥95% 时若已知总集数且还没到最后一集，仍算未看完（还有下一集），
    /// 已到最后一集（或总集数未知、按单集/长视频算）则视为看完，不再进「继续观看」。
    private func isUnfinished(_ p: WatchProgress) -> Bool {
        guard p.duration > 0, p.fraction >= 0.95 else { return true }
        return p.series.episodeCount > 0 && p.episodeNumber < p.series.episodeCount
    }

    var body: some View {
        let watching = library.continueWatching
        let favorites = library.favorites
        // 去重口径：继续观看 = 未看完的前 10 条；观看历史 = 按时间全量，但排除已在继续观看
        // 展示的同 id 条目（继续观看关掉时不排除，历史恢复全量）。排除后为空则整行不显示，
        // 避免两行同卡重复；「全部 · N」仍是历史总数，点进去是完整列表。
        let continueItems = Array(watching.filter(isUnfinished).prefix(10))
        let shownContinueIDs = theme.showHomeContinue ? Set(continueItems.map(\.id)) : []
        let historyItems = Array(watching.filter { !shownContinueIDs.contains($0.id) }.prefix(10))
        VStack(alignment: .leading, spacing: 20) {
            // 「继续观看」「观看历史」「我的收藏」三组同级同款：标题 + 右侧入口 + 单行横滑，直接浮在背景上。
            if theme.showHomeContinue, !continueItems.isEmpty {
                ProfilePosterRow(title: "继续观看") {
                    NavigationLink(value: Route.history) { MoreLabel() }.buttonStyle(.plain)
                } content: {
                    ForEach(continueItems) { p in
                        WatchProgressCard(progress: p)
                    }
                }
            }

            if theme.showHomeHistory, !historyItems.isEmpty {
                ProfilePosterRow(title: "观看历史") {
                    NavigationLink(value: Route.history) {
                        MoreLabel(title: "全部 · \(watching.count)")
                    }.buttonStyle(.plain)
                } content: {
                    ForEach(historyItems) { p in
                        // 历史行不带进度条，与继续观看在视觉上也分开。
                        WatchProgressCard(progress: p, showProgressBar: false)
                    }
                }
            }

            if theme.showHomeFavorites {
            ProfilePosterRow(title: "我的收藏") {
                NavigationLink(value: Route.favorites) {
                    MoreLabel(title: favorites.isEmpty ? "管理" : "管理 · \(favorites.count)")
                }.buttonStyle(.plain)
            } content: {
                if favorites.isEmpty {
                    Text("在详情页或播放页点 ♥ 收藏")
                        .dsFont(13, relativeTo: .footnote, role: .body)
                        .foregroundStyle(STVTheme.textTertiary)
                        .padding(.horizontal, 16)
                        .frame(height: 60, alignment: .leading)
                } else {
                    ForEach(favorites.prefix(10)) { s in
                        FavoritePosterCard(series: s)
                    }
                }
            }
            }
        }
    }
}

/// 我的页三组共用的一行：标题（✦ + 手绘下划线，来自 DSSectionHeader）+ 右侧「全部 / 管理」，下面一条横向滚动。
private struct ProfilePosterRow<More: View, Content: View>: View {
    let title: String
    @ViewBuilder var more: More
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DSSectionHeader(title: title) { more }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    content
                }
                .padding(.horizontal, 16)
            }
            .compatScrollBounceBasedOnSize(axes: .horizontal)
        }
    }
}

/// 继续观看 / 观看历史用的小卡：竖版封面 + 进度 + 集数 + 标题，尺寸统一。
private struct WatchProgressCard: View {
    let progress: WatchProgress
    var showProgressBar = true
    @Environment(\.zoomNS) private var ns

    var body: some View {
        NavigationLink(value: Route.series(progress.series)) {
            VStack(alignment: .leading, spacing: 6) {
                CoverView(url: progress.series.cover, corner: 0, maxPixelSize: CoverPixels.poster)
                    .frame(width: 112, height: 150)
                    .overlay {
                        LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)
                            .allowsHitTesting(false)
                    }
                    .overlay(alignment: .bottom) {
                        VStack(spacing: 5) {
                            Text(progress.resumeLabel).font(.stv(11, weight: .semibold)).foregroundStyle(.white)
                            if showProgressBar {
                                DSProgressBar(value: progress.fraction, track: .white.opacity(0.25))
                            }
                        }
                        .padding(.horizontal, 8).padding(.bottom, 8)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .zoomSource(progress.series.id, ns)
                Text(progress.series.title)
                    .font(.stv(12, weight: .medium))
                    .foregroundStyle(STVTheme.text)
                    .lineLimit(1)
                    .frame(width: 112, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale(scale: 0.97))
        .contextMenu {
            Button("删除观看记录", systemImage: "trash", role: .destructive) {
                LibraryStore.shared.removeProgress(progress.series)
            }
        }
    }
}

/// 我的收藏用的小卡：同样 112×150 竖版海报 + 标题，圆角与间距和上面两组一致。
private struct FavoritePosterCard: View {
    let series: HGSeries
    @Environment(\.zoomNS) private var ns

    var body: some View {
        NavigationLink(value: Route.series(series)) {
            VStack(alignment: .leading, spacing: 6) {
                CoverView(url: series.cover, corner: 0, maxPixelSize: CoverPixels.poster)
                    .frame(width: 112, height: 150)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .zoomSource(series.id, ns)
                Text(series.title)
                    .font(.stv(12, weight: .medium))
                    .foregroundStyle(STVTheme.text)
                    .lineLimit(1)
                    .frame(width: 112, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale(scale: 0.97))
    }
}

private struct ProfileAppearanceSection: View {
    @ObservedObject private var theme = AppThemeStore.shared
    @ObservedObject private var fonts = AppFontStore.shared
    @ObservedObject private var accent = AppAccentStore.shared
    @ObservedObject private var background = AppBackgroundStore.shared
    @State private var showBackground = false
    @State private var showFonts = false
    @State private var showPalette = false
    @State private var showHomeToggles = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("外观与主题")
                .dsFont(13, .semibold, relativeTo: .footnote)
                .foregroundStyle(STVTheme.secondary)
                .padding(.horizontal, 20)

            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    ForEach(AppVisualTheme.allCases) { option in
                        themeTile(option)
                    }
                }

                SegmentedTabs(
                    items: AppAppearanceMode.allCases,
                    selection: $theme.appearance,
                    label: \.title,
                    idPrefix: "profile.appearance"
                )

                // 浅/深色分段控件正下方：返回顶部按钮开关（在「自定义高亮」上面一行）。
                Divider().overlay(STVTheme.hairline)
                HStack(spacing: 12) {
                    IconWell(systemName: "arrow.up.to.line", size: 32, corner: 10,
                             tint: STVTheme.accent, ground: STVTheme.accentSoft)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("返回顶部按钮")
                            .dsFont(16, .medium, role: .body)
                            .foregroundStyle(STVTheme.text)
                        Text("在「我的」页下滑后在右下角显示")
                            .dsFont(12, relativeTo: .caption, role: .body)
                            .foregroundStyle(STVTheme.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Toggle("", isOn: $theme.showScrollTopButton)
                        .labelsHidden()
                        .tint(STVTheme.accentPrimary)
                        .accessibilityLabel("返回顶部按钮")
                }
                .padding(.top, 2)
                .accessibilityIdentifier("profile.scrollTop.toggle")

                // 返回顶部按钮正下方一行：页面显示开关，点开弹窗分别设置三个开关。
                Divider().overlay(STVTheme.hairline)
                HStack(spacing: 12) {
                    IconWell(systemName: "rectangle.3.group", size: 32, corner: 10,
                             tint: STVTheme.accent, ground: STVTheme.accentSoft)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("页面显示开关")
                            .dsFont(16, .medium, role: .body)
                            .foregroundStyle(STVTheme.text)
                        Text("继续观看 / 观看历史 / 我的收藏 · 已开 \(homeTogglesOnCount)/3")
                            .dsFont(12, relativeTo: .caption, role: .body)
                            .foregroundStyle(STVTheme.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right")
                        .font(.stv(12, weight: .semibold))
                        .foregroundStyle(STVTheme.tertiary)
                }
                .padding(.top, 2)
                .contentShape(Rectangle())
                .onTapGesture {
                    DS.tick()
                    showHomeToggles = true
                }
                .accessibilityIdentifier("profile.homeToggles.row")
                .sheet(isPresented: $showHomeToggles) {
                    AppModalContainer(
                        title: "页面显示开关",
                        cancelTitle: nil,
                        confirmTitle: "完成",
                        onConfirm: { showHomeToggles = false }
                    ) {
                        VStack(spacing: 16) {
                            homeToggle("继续观看", scope: "影响首页与「我的」页", isOn: $theme.showHomeContinue, id: "profile.home.continue")
                            homeToggle("观看历史", scope: "影响「我的」页", isOn: $theme.showHomeHistory, id: "profile.home.history")
                            homeToggle("我的收藏", scope: "影响「我的」页", isOn: $theme.showHomeFavorites, id: "profile.home.favorites")
                        }
                        .padding(16)
                    }
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.hidden)
                }
            }
            .padding(14)
            .dsCard(20)
            .padding(.horizontal, 16)

            // 一张卡里按行排：自定义高亮 → 自定义背景 → 自定义字体。
            DSSection(separatorInset: 58) {
                // 标准设置行：图标 + 标题 + 当前色小圆点 + 色名 + 箭头（不再在卡片里铺整排色点）。
                DSRow(title: "自定义高亮", icon: "paintpalette") {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(accent.displayColor)
                            .frame(width: 14, height: 14)
                            .overlay(Circle().strokeBorder(STVTheme.cardBorder, lineWidth: 0.8))
                        Text(accent.title)
                            .dsFont(14, relativeTo: .subheadline, role: .body)
                            .foregroundStyle(STVTheme.secondary)
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.stv(12, weight: .semibold))
                            .foregroundStyle(STVTheme.tertiary)
                    }
                }
                .onTapGesture {
                    DS.tick()
                    showPalette = true
                }
                .accessibilityIdentifier("profile.accent.row")

                DSRow("自定义背景", icon: "photo.on.rectangle.angled",
                      value: background.enabled && background.hasImage ? "已开启" : "未开启", chevron: true,
                      action: {
                    DS.tick()
                    showBackground = true
                })
                .accessibilityIdentifier("profile.background")
                .sheet(isPresented: $showBackground) {
                    AppModalContainer(
                        title: "自定义背景",
                        cancelTitle: nil,
                        confirmTitle: "完成",
                        onConfirm: { showBackground = false }
                    ) {
                        AppBackgroundSettingsView()
                            .padding(16)
                    }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.hidden)
                }

                DSRow("自定义字体", icon: "textformat",
                      value: fonts.selectedID ?? "系统字体", chevron: true,
                      action: {
                    DS.tick()
                    showFonts = true
                })
                .accessibilityIdentifier("profile.fonts")
                .sheet(isPresented: $showFonts) {
                    AppModalContainer(
                        title: "自定义字体",
                        cancelTitle: nil,
                        confirmTitle: "完成",
                        onConfirm: { showFonts = false }
                    ) {
                        AppFontSettingsView()
                    }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.hidden)
                }

            }
        }
        .sheet(isPresented: $showPalette) { AccentPaletteSheet() }
    }

    private var homeTogglesOnCount: Int {
        [theme.showHomeContinue, theme.showHomeHistory, theme.showHomeFavorites].filter { $0 }.count
    }

    private func homeToggle(_ title: String, scope: String, isOn: Binding<Bool>, id: String) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .dsFont(14, role: .body)
                    .foregroundStyle(STVTheme.text)
                Text(scope)
                    .dsFont(12, relativeTo: .caption, role: .body)
                    .foregroundStyle(STVTheme.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(STVTheme.accentPrimary)
                .accessibilityLabel(title)
        }
        .accessibilityIdentifier(id)
    }

    private func themeTile(_ option: AppVisualTheme) -> some View {
        let on = theme.visualTheme == option
        let isGlass = option == .liquidGlass
        let previewAccent: Color = STVTheme.accent
        let previewBg: Color = scheme == .dark
            ? Color(red: 0.08, green: 0.08, blue: 0.095)
            : Color(red: 0.965, green: 0.955, blue: 0.925)

        return Button {
            guard !on else { return }
            DS.tick()
            withAnimation(DS.motion(DS.select, reduce: reduceMotion)) {
                theme.visualTheme = option
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .bottomLeading) {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(previewBg)
                        .frame(height: 52)
                        .overlay(alignment: .topTrailing) {
                            Circle()
                                .fill(previewAccent.opacity(isGlass ? 0.30 : 0.20))
                                .frame(width: 34, height: 34)
                                .blur(radius: 8)
                                .offset(x: 6, y: -6)
                        }
                        .overlay {
                            if isGlass {
                                HStack(spacing: 6) {
                                    Capsule()
                                        .fill(
                                            LinearGradient(
                                                colors: scheme == .dark
                                                    ? [Color.white.opacity(0.24), Color.white.opacity(0.08)]
                                                    : [Color.white.opacity(0.88), Color.white.opacity(0.45)],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            )
                                        )
                                        .overlay(Capsule().strokeBorder(Color.white.opacity(scheme == .dark ? 0.36 : 0.80), lineWidth: 0.9))
                                        .frame(width: 44, height: 18)
                                    YMDoodleSparkle()
                                        .fill(previewAccent)
                                        .frame(width: 14, height: 14)
                                }
                                .padding(.horizontal, 10)
                            } else {
                                HStack(spacing: 6) {
                                    Capsule()
                                        .fill(scheme == .dark ? Color.white.opacity(0.10) : Color.white.opacity(0.92))
                                        .overlay(
                                            Capsule().strokeBorder(
                                                scheme == .dark ? Color.white.opacity(0.28) : Color.black.opacity(0.20),
                                                style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [4, 3])
                                            )
                                        )
                                        .frame(width: 44, height: 18)
                                    YMDoodleSparkle()
                                        .fill(previewAccent)
                                        .frame(width: 14, height: 14)
                                }
                                .padding(.horizontal, 10)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }

                HStack(spacing: 4) {
                    Text(option.title)
                        .font(.stv(14, weight: .bold))
                        .foregroundStyle(on ? STVTheme.accent : STVTheme.text)
                    Spacer(minLength: 0)
                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                        .font(.stv(15, weight: .semibold))
                        .foregroundStyle(on ? STVTheme.accent : STVTheme.tertiary)
                }

                Text(option.subtitle)
                    .font(.stv(11))
                    .foregroundStyle(STVTheme.secondary)
                    .lineLimit(1)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(on ? STVTheme.accentSoft : STVTheme.glass)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(on ? STVTheme.accentLine : STVTheme.hairline, lineWidth: on ? 1.4 : 0.8)
            )
            .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .buttonStyle(PressScale(scale: 0.97))
        .accessibilityIdentifier("profile.theme.\(option.rawValue)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct ProfileLinks: View {
    var refreshTick: Int = 0
    @ObservedObject private var gate = SourceGate.shared
    /// Counts of stores that load from disk: read after the first frame instead of while 我的 is being built.
    @State private var counts = Counts()
    private struct Counts: Equatable { var music: String?; var downloads: String?; var sources: String?; var plugins: String? }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // 资源管理：下载管理 → 片源管理 → 音乐与音源管理 → 插件
            DSSection("资源管理", separatorInset: 58) {
                DSLinkRow("下载管理", route: Route.downloads, icon: "arrow.down.circle", value: counts.downloads)
                DSLinkRow("片源管理", route: Route.sources, icon: "square.stack.3d.down.right", value: counts.sources)
                DSLinkRow("音乐与音源管理", route: Route.musicSettings, icon: "music.note.list", value: counts.music)
                DSLinkRow("插件", route: Route.plugins, icon: "puzzlepiece.extension", value: counts.plugins)
            }
            // 与片源管理同一套卡片样式，单独一张卡。
            DSSection(separatorInset: 58) {
                DSLinkRow("内容过滤词表", route: Route.contentFilter, icon: "line.3.horizontal.decrease.circle", value: ContentFilterStore.shared.isDefault ? nil : "已自定义")
                DSLinkRow("开源许可", route: Route.licenses, icon: "doc.text")
            }
        }
        // gate.revision 进 task id：片源开关变化（经 SourceGate）后回本页能刷新右侧值。
        .task(id: "\(refreshTick)-\(gate.revision)") {
            await Task.yield()
            let visible = PluginStore.shared.visiblePlugins
            // 片源行 = 已启用的视频/短剧/直播类插件数（真实可播片源）；插件行 = 全部可见插件数（含音乐/小说/漫画与已停用）。
            // 两行都恒给数值，0 时统一「0 源已启用」/「0 个」，不再一空白一占位文案。
            let enabledSources = visible.filter { $0.enabled && [.video, .shortdrama, .live].contains($0.manifest.type) }.count
            let loggedInCount = MusicStore.shared.sourcePrefs.filter { $0.customCookie?.isEmpty == false }.count
            let musicSrc = MusicStore.shared.enabledOnlineSources.count + MusicStore.shared.nasConfigs.count
            counts = Counts(music: loggedInCount > 0 ? "已登录 \(loggedInCount) · \(musicSrc) 源" : "\(musicSrc) 源",
                            downloads: TGDownloads.shared.visible.isEmpty ? nil : "\(TGDownloads.shared.visible.count)",
                            sources: "\(enabledSources) 源已启用",
                            plugins: "\(visible.count) 个")
        }
    }
}
