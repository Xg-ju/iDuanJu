import SwiftUI
import UIKit

struct ProfileView: View {
    @State private var message: String?
    @State private var loginPluginID: String?
    @State private var backupBusy: String?
    @State private var refreshTick = 0
    @State private var showUpdateMirror = false
    @State private var showCacheManagement = false
    @State private var showReleaseList = false

    @ObservedObject private var webdav = WebDAVSync.shared
    @ObservedObject private var theme = AppThemeStore.shared
    @ObservedObject private var updater = AppUpdater.shared
    @ObservedObject private var coreStatus = DiscoverStatusStore.shared
    @Environment(\.layoutMetrics) private var layout
    @Environment(\.sideNavigationTabIDs) private var sideNavigationTabIDs

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if layout.tier == .expanded {
                    // 两栏严格等宽：宽度由布局给，不由内容 ideal 宽决定（右栏内容不再挤窄左栏）。
                    EqualHSplit(spacing: 20) {
                        VStack(alignment: .leading, spacing: 18) {
                            profileCardBlock
                            WatchReportSummaryCard()
                            ProfileLibrary(showLibraryEntry: false)
                            // 插件账号：只留片源插件账号（平台账号回各平台页内管理）。
                            AccountManagementCard(message: $message, loginPluginID: $loginPluginID)
                            ProfileAISection()
                            ProfileLinks(refreshTick: refreshTick)
                            ProfilePlatformSection()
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
                        profileCardBlock
                        WatchReportSummaryCard()
                        ProfileLibrary(showLibraryEntry: true)
                        AccountManagementCard(message: $message, loginPluginID: $loginPluginID)
                        ProfileAISection()
                        ProfileAppearanceSection()
                        ProfileLinks(refreshTick: refreshTick)
                        ProfilePlatformSection()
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
        // 悬浮顶栏：大标题浮在内容之上（侧边栏同名时标题隐藏、占位塌缩，
        // 只留状态栏渐变带，替代原 dsStatusFade）。
        .floatingTopBar(estimatedHeight: sideNavigationTabIDs.contains(RootTabView.profileTabId) ? 0 : 64) {
            if !sideNavigationTabIDs.contains(RootTabView.profileTabId) {
                DSRootHeader(title: "我的", tabID: RootTabView.profileTabId)
                    .padding(.horizontal, layout.pagePadding)
                    .padding(.top, 8)
                    .padding(.bottom, 6)
            }
        }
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
        .sheet(isPresented: $showCacheManagement) {
            CacheManagementView()
        }
        .dsToast($message, icon: "checkmark.circle.fill")
    }

    private struct LoginTarget: Identifiable { let id: String }

    /// 「资料卡」一级分区标题（25pt 星星+波浪线，高于 19pt 的「观看历史」等分区标题、
    /// 低于 32pt 页大标题「我的」）+ 资料卡。标题左缘与卡片左缘对齐（卡自带 16pt 外边距）。
    private var profileCardBlock: some View {
        VStack(alignment: .leading, spacing: DS.Space.s10) {
            DSPageTitle(title: "资料卡", fontSize: DS.FontSize.display)
                .padding(.horizontal, DS.Space.page)
            ProfileAccountSection()
        }
    }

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
            DSToggleRow("自动检查更新", isOn: Binding(get: { updater.autoCheckEnabled }, set: { updater.setAutoCheckEnabled($0) }),
                        icon: "arrow.triangle.2.circlepath", subtitle: "启动时自动检查新版本（最多每 6 小时一次）；关闭后只能手动检查")
            DSRow(
                updater.checking ? "正在检查更新…" : "检查更新",
                icon: "arrow.down.app",
                subtitle: "立即向 GitHub 查询是否有新版本",
                chevron: true
            ) {
                Task {
                    if let toast = await updater.manualCheck() { message = toast }
                }
            }
            .disabled(updater.checking)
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
            footer: "支持 WebDAV 多端同步进度与插件；换证书自签或换机前也可导出本地备份，退到后台会自动写入系统「文件 → 我的 iPhone → i短剧 → AutoBackup」防掉签。备份不含登录凭据（Cookie/密码），换机后各平台重新登录即可。",
            separatorInset: 58
        ) {
            DSLinkRow("WebDAV 多端同步", route: Route.webdav, icon: "icloud.and.arrow.up", value: webdav.statusBadge)
            DSRow(
                backupBusy == "export" ? "正在打包备份…" : "导出全量备份",
                icon: "square.and.arrow.up",
                subtitle: "插件、片源、观看历史、收藏、书源与小说"
            ) { Task { await exportBackup() } }
            .disabled(backupBusy != nil)
            DSRow(
                backupBusy == "import" ? "正在恢复备份…" : "从备份文件恢复",
                icon: "arrow.down.doc",
                subtitle: "导入 .idjbackup 无损合并恢复"
            ) { Task { await importBackup() } }
            .disabled(backupBusy != nil)
        }
        CompanionSettingsSection()
        DSSection("维护", separatorInset: 58) {
            maintenance("重启插件运行时", "arrow.counterclockwise") {
                PluginRuntime.unloadAll()
                message = "已重载所有插件运行时"
            }
            DSRow("缓存管理", icon: "externaldrive", subtitle: "封面 / 播放 / 预缓冲 / 音乐 / 频道消息，分项看大小与清空", chevron: true) {
                showCacheManagement = true
            }
            .accessibilityIdentifier("profile.cacheManagement")
            maintenance("复制诊断信息", "doc.on.doc") {
                UIPasteboard.general.string = diagnosticsText
                message = "诊断信息已复制，可粘贴给开发者"
            }
            maintenance("复制崩溃日志", "exclamationmark.triangle") {
                UIPasteboard.general.string = CrashDiagnostics.summaryText
                message = "崩溃日志已复制"
            }
            maintenance("清空崩溃日志", "trash") {
                CrashDiagnostics.clear()
                message = "崩溃日志已清空"
            }
        }
    }

    private var versionFooter: some View {
        Text("所有数据由本机直连上游，观看历史和收藏只保存在本机。\n\(Self.versionText)")
            .dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.tertiary).lineSpacing(3).padding(.horizontal, DS.Space.page)
            .contentShape(Rectangle())
            .onTapGesture { AchievementCenter.shared.bump("version.tap", threshold: 7) }
    }

    static var versionText: String {
        let i = Bundle.main.infoDictionary
        return "AidenK \(i?["CFBundleShortVersionString"] as? String ?? "") (\(i?["CFBundleVersion"] as? String ?? ""))"
    }

    /// 对照 MyDouyin「关于与诊断 · 复制诊断信息」：只拼本机可读状态，
    /// 不含代理地址、账号与任何凭证（代理只报已设置/未设置）。
    private var diagnosticsText: String {
        let kernel: String
        if !coreStatus.isLinked { kernel = "未内置" }
        else if let failure = coreStatus.failure { kernel = "连接异常（\(failure)）" }
        else if let modes = coreStatus.modeInfos { kernel = "可用 · \(modes.count) 个平台" }
        else { kernel = "待检测" }
        let proxy: String
        if !coreStatus.isLinked { proxy = "此版本暂不支持" }
        else if let url = coreStatus.proxyUrl { proxy = url.isEmpty ? "未设置" : "已设置" }
        else { proxy = "未知" }
        let plugins = PluginStore.shared.visiblePlugins
        return """
        \(Self.versionText)
        系统：\(UIDevice.current.systemName) \(UIDevice.current.systemVersion) · \(UIDevice.current.model)
        内核：\(kernel)
        代理：\(proxy)
        插件：\(plugins.count) 个（已启用 \(plugins.filter(\.enabled).count) 个）
        外观：\(theme.appearance.title)
        性能：\(CrashDiagnostics.performanceText)
        崩溃：\(CrashDiagnostics.summaryText.prefix(200))
        """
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
            message = "备份失败：\(userMessage(error))"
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
            message = userMessage(error)
        }
    }
}

// Every block observes only what it shows: playback progress, plugin installs or a profile refresh re-render one block.

/// 「插件账号」：只留片源插件账号（平台账号回各平台页内管理）。
/// 平台账号不在「我的」页汇总，回各平台页内（抖音「我的」/各模式账号入口）管理。
private struct AccountManagementCard: View {
    @Binding var message: String?
    @Binding var loginPluginID: String?

    var body: some View {
        DSSection("插件账号", separatorInset: 58) {
            PluginAccountsSection(message: $message, loginPluginID: $loginPluginID, rowStyle: true)
        }
    }
}

private struct PluginAccountsSection: View {
    @Binding var message: String?
    @Binding var loginPluginID: String?
    /// true = 只画「插件账号」卡里的一行（自带弹窗），不单独占一张卡。
    var rowStyle = false
    @State private var showAllSheet = false
    @State private var pluginSheetHeight: CGFloat = ContentSizedSheet.initialHeight
    @ObservedObject private var store = PluginStore.shared
    @ObservedObject private var accounts = PluginAccountManager.shared

    /// Music plugin logins belong in the Music module's own account settings, not on the main Profile header.
    private var loginPlugins: [InstalledPlugin] {
        store.visiblePlugins.filter { $0.enabled && $0.manifest.allowsLogin && $0.manifest.type != .music }
    }

    private var pluginSubtitle: String {
        guard !loginPlugins.isEmpty else { return "还没有可登录的片源插件" }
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
                .padding(.horizontal, DS.Space.page)
        } else if loginPlugins.count > 1 {
            let loggedCount = loginPlugins.filter { accounts.profile(for: $0.id) != nil }.count
            Button { showAllSheet = true } label: {
                HStack(spacing: 12) {
                    IconWell(systemName: "person.2.circle", size: 46)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("片源插件账号").dsFont(15, .semibold, relativeTo: .headline).foregroundStyle(STVTheme.text)
                        Text(loggedCount > 0 ? "已登录 \(loggedCount)/\(loginPlugins.count) 个，点此管理与同步" : "可登录 \(loginPlugins.count) 个片源插件账号，同步观看进度与收藏")
                            .dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.tertiary)
                }
                .padding(14)
                .dsCard(DS.Radius.lg)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, DS.Space.page)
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
                        .padding(.horizontal, DS.Space.xs)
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
            // 内容高度：账号少时不撑大半屏，多时钳到 92% 屏高内滚（保留 .large 可拖满）。
            .contentSizedSheetHeight($pluginSheetHeight, chrome: 97)
        }
        .presentationDetents([.height(pluginSheetHeight), .large])
    }

    private func accountCard(_ plugin: InstalledPlugin) -> some View {
        let pid = plugin.id
        let prof = accounts.profile(for: pid)
        return HStack(spacing: 12) {
            if let prof {
                if !prof.avatarUrl.isEmpty {
                    CoverView(url: prof.avatarUrl, corner: DS.Radius.xxl, maxPixelSize: CoverPixels.thumb).frame(width: 48, height: 48)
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
        .dsCard(DS.Radius.lg)
        .task(id: pid) {
            if accounts.isLoggedIn(pid) { _ = await accounts.refreshProfile(pid, pullAfter: false) }
        }
    }
}

private struct ProfileLibrary: View {
    /// iPhone 无侧栏片库入口，在此补一行；iPad 侧栏已有，不重复。
    var showLibraryEntry = true
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var theme = AppThemeStore.shared

    var body: some View {
        let watching = library.continueWatching
        let favorites = library.favorites
        // 我的页不再单列继续观看行（首页已有）；历史行直接取最近 10 条，
        // 「全部」进片库历史 tab 看全量。
        let historyItems = Array(watching.prefix(10))
        VStack(alignment: .leading, spacing: DS.Space.s14) {
            if showLibraryEntry {
                DSSection(separatorInset: 58) {
                    NavigationLink {
                        UnifiedLibraryView().pushedPageGround()
                    } label: {
                        DSRowLabel(title: "片库", icon: "rectangle.stack",
                                   subtitle: "收藏与观看历史全量",
                                   value: favorites.isEmpty && watching.isEmpty
                                       ? nil : "\(favorites.count) 收藏 · \(watching.count) 历史",
                                   chevron: true).dsRow()
                    }
                    .buttonStyle(DSRowPress())
                    .accessibilityIdentifier("profile.library")
                }
            }

            if theme.showHomeHistory, !historyItems.isEmpty {
                ProfilePosterRow(title: "观看历史") {
                    NavigationLink {
                        UnifiedLibraryView(initialTab: .history).pushedPageGround()
                    } label: {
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
                NavigationLink {
                    UnifiedLibraryView(initialTab: .favorites).pushedPageGround()
                } label: {
                    MoreLabel(title: favorites.isEmpty ? "管理" : "管理 · \(favorites.count)")
                }.buttonStyle(.plain)
            } content: {
                if favorites.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "heart")
                            .font(.stv(20))
                            .foregroundStyle(STVTheme.textTertiary)
                        Text("在详情页或播放页点 ♥ 收藏")
                            .dsFont(13, relativeTo: .footnote, role: .body)
                            .foregroundStyle(STVTheme.textTertiary)
                    }
                    .frame(width: DS.Poster.standard.width, height: DS.Poster.standard.height)
                    .dsCard(DS.Radius.md)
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

/// 我的页历史/收藏共用的一行：分区标题（DSSectionHeader 纯文字）+ 右侧「全部 / 管理」，下面一条横向滚动。
private struct ProfilePosterRow<More: View, Content: View>: View {
    let title: String
    @ViewBuilder var more: More
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: title) { more }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: DS.Space.s10) {
                    content
                }
                .padding(.horizontal, DS.Space.page)
            }
            .compatScrollBounceBasedOnSize(axes: .horizontal)
        }
    }
}

/// 观看历史用的卡：DS.Poster.standard 竖版封面（直播网格档，与网格/货架同宽） + 进度 + 集数 + 标题。
private struct WatchProgressCard: View {
    let progress: WatchProgress
    var showProgressBar = true
    @Environment(\.zoomNS) private var ns

    var body: some View {
        NavigationLink(value: Route.series(progress.series)) {
            DSPosterCard(
                variant: .portrait,
                aspect: DS.Poster.aspect,
                title: progress.series.title,
                titleSize: 11,
                titleWeight: .medium,
                fixedWidth: DS.Poster.standard.width
            ) {
                CoverView(url: progress.series.cover, corner: 0, maxPixelSize: CoverPixels.poster)
                    .zoomSource(progress.series.id, ns)
            } coverOverlay: {
                ZStack(alignment: .bottom) {
                    LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)
                        .allowsHitTesting(false)
                    VStack(spacing: 4) {
                        Text(progress.resumeLabel).font(.stv(10, weight: .semibold)).foregroundStyle(.white)
                        if showProgressBar {
                            DSProgressBar(value: progress.fraction, track: .white.opacity(0.25))
                        }
                    }
                    .padding(.horizontal, 6).padding(.bottom, 6)
                }
            } footer: {
                EmptyView()
            }
        }
        .buttonStyle(PressScale(scale: 0.97))
        .contextMenu {
            Button("删除观看历史", systemImage: "trash", role: .destructive) {
                LibraryStore.shared.removeProgress(progress.series)
            }
        }
    }
}

/// 我的收藏用的卡：同样 DS.Poster.standard 竖版海报（直播网格档） + 标题，圆角与间距和上面两组一致。
private struct FavoritePosterCard: View {
    let series: HGSeries
    @Environment(\.zoomNS) private var ns

    var body: some View {
        NavigationLink(value: Route.series(series)) {
            DSPosterCard(
                variant: .portrait,
                aspect: DS.Poster.aspect,
                title: series.title,
                titleSize: 11,
                titleWeight: .medium,
                fixedWidth: DS.Poster.standard.width
            ) {
                CoverView(url: series.cover, corner: 0, maxPixelSize: CoverPixels.poster)
                    .zoomSource(series.id, ns)
            } coverOverlay: {
                EmptyView()
            } footer: {
                EmptyView()
            }
        }
        .buttonStyle(PressScale(scale: 0.97))
    }
}

/// 「外观」单一入口（收敛批5瘦身）：只剩主题 / 深浅色 / 背景 / 字体 / 高亮 / 显示。
/// 头像（形状 / 框）归头像页，会员状态与资料卡显示归资料编辑页，不再挤在外观里。
private struct ProfileAppearanceSection: View {
    @ObservedObject private var theme = AppThemeStore.shared
    @ObservedObject private var accent = AppAccentStore.shared
    @State private var showAppearance = false

    private var summary: String {
        let themeTitle = theme.visualTheme == .doodleGold ? "手绘金" : "默认主题"
        return "\(themeTitle) · \(theme.appearance.title) · \(accent.title)"
    }

    var body: some View {
        DSSection(separatorInset: 58) {
            DSRow("外观", icon: "paintbrush.pointed",
                  subtitle: "主题 / 深浅色 / 背景 / 字体 / 高亮 / 显示",
                  value: summary, chevron: true,
                  action: {
                DS.tick()
                showAppearance = true
            })
            .accessibilityIdentifier("profile.appearance")
            .sheet(isPresented: $showAppearance) {
                AppearanceSheet()
            }
        }
    }
}

/// 外观页：顶部实时预览（背景 / 主题 / 高亮当场可见），下面主题与深浅色同页切换，
/// 背景 / 字体 / 高亮 / 显示点行进各自次级页（单 sheet(item:) 避免叠弹窗失效）。
private struct AppearanceSheet: View {
    @ObservedObject private var theme = AppThemeStore.shared
    @ObservedObject private var fonts = AppFontStore.shared
    @ObservedObject private var accent = AppAccentStore.shared
    @ObservedObject private var background = AppBackgroundStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    private enum AppearanceSubSheet: Identifiable {
        case background, fonts, palette, display
        var id: Self { self }
    }
    @State private var activeSheet: AppearanceSubSheet?

    var body: some View {
        AppModalContainer(
            title: "外观",
            cancelTitle: nil,
            confirmTitle: "完成",
            onConfirm: { dismiss() }
        ) {
            VStack(alignment: .leading, spacing: 18) {
                livePreview
                    .padding(.horizontal, DS.Space.page)

                group("主题") {
                    // 默认 ⇄ 手绘金（深色金 + 手绘描边）。切回默认恢复之前的材质与高亮。
                    SegmentedTabs(
                        items: [false, true],
                        selection: Binding(
                            get: { theme.visualTheme == .doodleGold },
                            set: { theme.setDoodleGold($0) }
                        ),
                        label: { $0 ? "手绘金" : "默认" },
                        idPrefix: "appearance.theme"
                    )
                    Text(theme.visualTheme == .doodleGold
                         ? "深色金底 + 金色手绘描边，高亮已由主题接管为鎏金；切回默认会恢复之前的高亮。"
                         : "手绘金是深色金底 + 金色手绘虚线描边，星星与波浪线随之变金，高亮随之接管为鎏金。")
                        .font(.stv(11))
                        .foregroundStyle(STVTheme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                group("深浅色") {
                    SegmentedTabs(
                        items: AppAppearanceMode.allCases,
                        selection: $theme.appearance,
                        label: \.title,
                        idPrefix: "appearance.mode"
                    )
                }

                group("更多", inset: false) {
                    DSSection(separatorInset: 58) {
                        DSRow("背景", icon: "photo.on.rectangle.angled",
                              value: background.enabled && background.hasImage ? "已开启" : "未开启",
                              chevron: true,
                              action: { DS.tick(); activeSheet = .background })
                        .accessibilityIdentifier("appearance.background")

                        DSRow("字体", icon: "textformat",
                              value: fonts.selectedID ?? "系统字体", chevron: true,
                              action: { DS.tick(); activeSheet = .fonts })
                        .accessibilityIdentifier("appearance.fonts")

                        // 标准设置行：图标 + 标题 + 当前色小圆点 + 色名 + 箭头。
                        // 手绘金接管时副标题明示，不让人以为高亮设置失效。
                        DSRow(title: "高亮", icon: "paintpalette",
                              subtitle: theme.visualTheme == .doodleGold ? "手绘金主题接管中（鎏金）" : nil) {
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
                            activeSheet = .palette
                        }
                        .accessibilityIdentifier("appearance.accent.row")

                        DSRow("显示", icon: "eye",
                              subtitle: "首页继续观看 / 观看历史 / 我的收藏", chevron: true,
                              action: { DS.tick(); activeSheet = .display })
                        .accessibilityIdentifier("appearance.display.row")
                    }
                }
            }
            .padding(.top, 14)
        }
        .presentationDetents([.fraction(0.8), .large])
        .presentationDragIndicator(.hidden)
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .background:
                AppModalContainer(
                    title: "背景",
                    cancelTitle: nil,
                    confirmTitle: "完成",
                    onConfirm: { activeSheet = nil }
                ) {
                    AppBackgroundSettingsView()
                }
                .presentationDetents([.fraction(0.8), .large])
                .presentationDragIndicator(.hidden)
            case .fonts:
                AppModalContainer(
                    title: "字体",
                    cancelTitle: nil,
                    confirmTitle: "完成",
                    onConfirm: { activeSheet = nil }
                ) {
                    AppFontSettingsView()
                }
                .presentationDetents([.fraction(0.8), .large])
                .presentationDragIndicator(.hidden)
            case .palette:
                AccentPaletteSheet()
            case .display:
                AppModalContainer(
                    title: "显示",
                    cancelTitle: nil,
                    confirmTitle: "完成",
                    onConfirm: { activeSheet = nil }
                ) {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("页面显示")
                            .font(.stv(12, weight: .semibold))
                            .foregroundStyle(STVTheme.textSecondary)
                        homeToggle("首页继续观看", scope: "影响首页", isOn: $theme.showHomeContinue, id: "profile.home.continue")
                        homeToggle("观看历史", scope: "影响「我的」页", isOn: $theme.showHomeHistory, id: "profile.home.history")
                        homeToggle("我的收藏", scope: "影响「我的」页", isOn: $theme.showHomeFavorites, id: "profile.home.favorites")
                        Text("资料卡上的生日 / 星座 / MBTI / 徽章等显示开关在资料编辑页里。")
                            .font(.stv(11))
                            .foregroundStyle(STVTheme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(16)
                }
                .presentationDetents([.height(400), .large])
                .presentationDragIndicator(.hidden)
            }
        }
    }

    /// 顶部实时预览：当前背景（已含模糊压暗）或主题底色 + 样本卡 + 高亮按钮，
    /// 切主题 / 深浅色 / 高亮 / 背景时当场跟随，不用退出去看。
    private var livePreview: some View {
        ZStack(alignment: .bottomLeading) {
            if background.enabled, let image = background.renderedImage(for: scheme) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                LinearGradient(colors: [STVTheme.bgElevated, STVTheme.bgBase],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("预览")
                        .font(.stv(15, weight: .semibold))
                        .foregroundStyle(STVTheme.text)
                    Text(background.enabled && background.hasImage ? "背景已开启" : "背景未开启")
                        .font(.stv(11))
                        .foregroundStyle(STVTheme.textSecondary)
                    Spacer(minLength: 0)
                    Text("立即播放")
                        .font(.stv(12, weight: .semibold))
                        .foregroundStyle(STVTheme.accentOnPrimary)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(STVTheme.accentPrimary, in: Capsule())
                }
                Text("\(theme.visualTheme == .doodleGold ? "手绘金" : "默认主题") · \(theme.appearance.title) · 高亮 \(accent.title)")
                    .font(.stv(12))
                    .foregroundStyle(STVTheme.textSecondary)
                    .lineLimit(1)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(STVTheme.card(opacity: background.cardOpacity),
                        in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                .stroke(STVTheme.cardBorder, lineWidth: 0.7))
            .padding(12)
        }
        .frame(height: 132)
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
            .stroke(STVTheme.glassBorderLine, lineWidth: 0.7))
        .accessibilityIdentifier("appearance.preview")
    }

    /// inset=true 时内容补页面边距；DSSection 自带边距的组传 false，避免双层内缩与上方分段条不对齐。
    private func group<Content: View>(_ title: String, inset: Bool = true,
                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.stv(12, weight: .semibold))
                .foregroundStyle(STVTheme.textSecondary)
                .padding(.horizontal, DS.Space.xl)
            VStack(alignment: .leading, spacing: DS.Space.s10) {
                content()
            }
            .padding(.horizontal, inset ? DS.Space.page : 0)
        }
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
}

/// 「AI」独立分区：聊天 / 工具 / 插件工厂 / 接口设置成组，不再藏在外观页。
private struct ProfileAISection: View {
    private enum AISheet: Identifiable {
        case chat, tools, factory, interface
        var id: Self { self }
    }
    @State private var activeSheet: AISheet?

    var body: some View {
        DSSection("AI", separatorInset: 58) {
            DSRow("AI 聊天", icon: "bubble.left.and.text.bubble.right",
                  subtitle: "可命名人格 / 记忆 / 找剧 / 看图 / 语音说话", chevron: true,
                  action: { DS.tick(); activeSheet = .chat })
            .accessibilityIdentifier("profile.ai.chat")
            DSRow("AI 工具", icon: "sparkles",
                  subtitle: "背景 / 徽章 / 配色 / 弹幕 / 推荐 / 总结 / 翻译 / 封面", chevron: true,
                  action: { DS.tick(); activeSheet = .tools })
            .accessibilityIdentifier("profile.ai.tools")
            DSRow("AI 插件工厂", icon: "wand.and.stars",
                  subtitle: "填网址，自备 key 生成插件", chevron: true,
                  action: { DS.tick(); activeSheet = .factory })
            .accessibilityIdentifier("profile.ai.factory")
            DSRow("AI 接口设置", icon: "key",
                  subtitle: "接口地址 / 文本与生图模型 / key，全套共用", chevron: true,
                  action: { DS.tick(); activeSheet = .interface })
            .accessibilityIdentifier("profile.ai.interface")
        }
        .sheet(item: $activeSheet) { sheet in
            // AI 页不默认全屏：0.8 档起、可拖满。
            Group {
                switch sheet {
                case .chat: AIChatView()
                case .tools: AISuiteView()
                case .factory: AIPluginFactoryView()
                case .interface: AIInterfaceSettingsView()
                }
            }
            .presentationDetents([.fraction(0.8), .large])
        }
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
            // 资源管理：下载管理 → 设置 → 音乐与音源 → 插件管理 → 漫画 → 频道
            // （漫画/频道原在首页频道，现只留片源，入口收进这里）。
            DSSection("资源管理", separatorInset: 58) {
                DSLinkRow("下载管理", route: Route.downloads, icon: "arrow.down.circle", value: counts.downloads)
                DSLinkRow("设置", route: Route.sources, icon: "gearshape", value: counts.sources)
                DSLinkRow("音乐与音源", route: Route.musicSettings, icon: "music.note.list", value: counts.music)
                DSLinkRow("插件管理", route: Route.plugins, icon: "puzzlepiece.extension", value: counts.plugins)
                NavigationLink {
                    MangaHomeView().pushedPageGround()
                } label: {
                    DSRowLabel(title: "漫画", icon: "book.pages", chevron: true).dsRow()
                }
                .buttonStyle(DSRowPress())
                .accessibilityIdentifier("profile.manga")
                NavigationLink {
                    ChannelFeedView().pushedPageGround()
                } label: {
                    DSRowLabel(title: "频道", icon: "paperplane", chevron: true).dsRow()
                }
                .buttonStyle(DSRowPress())
                .accessibilityIdentifier("profile.channels")
            }
            // 与设置同一套卡片样式，单独一张卡。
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

/// 「平台与服务」状态行（收敛批7）：平台插件与代理设置只在发现页一处，
/// 我的页只显示状态、点按跳到发现页打开对应工具，不再重复一份设置入口。
private struct ProfilePlatformSection: View {
    @ObservedObject private var status = DiscoverStatusStore.shared

    private var proxySubtitle: String {
        guard status.isLinked else { return "此版本暂不支持" }
        guard let proxy = status.proxyUrl else { return "未设置 · TikTok / YouTube 需要" }
        if proxy.isEmpty { return "未设置 · TikTok / YouTube 需要" }
        if let host = URL(string: proxy)?.host {
            let port = URL(string: proxy)?.port.map { ":\($0)" } ?? ""
            return "已设置 \(host)\(port)"
        }
        return "已设置"
    }

    private var kernelValue: String {
        guard status.isLinked else { return "未内置" }
        if status.refreshing { return "检测中" }
        if status.failure != nil { return "连接异常" }
        if let modes = status.modeInfos { return "可用 · \(modes.count) 平台" }
        return "待检测"
    }

    private func jumpToDiscover(tool: String) {
        DS.tick()
        NotificationCenter.default.post(name: .stvOpenRootTab, object: NSNumber(value: RootTabView.platformsTabId))
        // 等切 tab 落定再打开工具弹窗，避免弹窗挂在还没切过来的页面上。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            NotificationCenter.default.post(name: .stvOpenPlatformTools, object: tool)
        }
    }

    var body: some View {
        DSSection("平台与服务", separatorInset: 58) {
            DSRow(
                "平台插件",
                icon: "shippingbox",
                subtitle: "在发现页安装 / 更新，装好即成为一个平台入口",
                value: status.market.isEmpty ? nil : "\(status.market.count) 个",
                chevron: true
            ) { jumpToDiscover(tool: "market") }
            .accessibilityIdentifier("profile.pluginMarket")
            DSRow(
                "代理",
                icon: "network",
                subtitle: proxySubtitle + " · 在发现页设置",
                chevron: true
            ) { jumpToDiscover(tool: "proxy") }
            .accessibilityIdentifier("profile.proxy")
            DSRow(
                "平台状态",
                icon: "cpu",
                subtitle: "点按重新检测平台、登录与插件状态",
                value: kernelValue
            ) { Task { await status.refresh() } }
            .accessibilityIdentifier("profile.kernelStatus")
        }
        .task { await status.refreshIfStale() }
    }
}

/// 缓存管理（收敛批7）：全部可自动清理的缓存合并一页，分项列大小、逐项清空。
/// 下载（小说/漫画/频道文件）不是缓存，不在这里删，去「下载管理」。
struct CacheManagementView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var musicStore = MusicStore.shared
    @State private var sizes: [String: Int64] = [:]
    @State private var loaded = false
    @State private var message: String?
    @State private var pendingClear: Item?

    private enum Item: String, CaseIterable, Identifiable {
        case cover, playback, prebuffer, music, channel
        var id: String { rawValue }
        var title: String {
            switch self {
            case .cover: return "封面缓存"
            case .playback: return "播放缓存"
            case .prebuffer: return "预缓冲缓存"
            case .music: return "音乐离线缓存"
            case .channel: return "频道消息缓存"
            }
        }
        var icon: String {
            switch self {
            case .cover: return "photo.stack"
            case .playback: return "play.square.stack"
            case .prebuffer: return "arrow.down.circle"
            case .music: return "music.note"
            case .channel: return "paperplane"
            }
        }
        var subtitle: String {
            switch self {
            case .cover: return "海报与封面图，下次打开重新加载"
            case .playback: return "已缓存的剧集片段，下次播放重新加载"
            case .prebuffer: return "长视频向后预下载的片段（上限 2GB）"
            case .music: return "播放时自动缓存的歌曲，断网可听"
            case .channel: return "频道消息列表，频道订阅与规则不受影响"
            }
        }
    }

    private var totalBytes: Int64 { sizes.values.reduce(0, +) }

    var body: some View {
        AppModalContainer("缓存管理",
                          subtitle: loaded ? "共 \(Self.format(totalBytes))，清空不影响收藏、历史与下载" : "正在统计…",
                          onClose: { dismiss() }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    DSSection(separatorInset: 58) {
                        ForEach(Item.allCases) { item in
                            DSRow(title: item.title, icon: item.icon, subtitle: subtitle(for: item)) {
                                HStack(spacing: 10) {
                                    Text(loaded ? Self.format(sizes[item.rawValue] ?? 0) : "…")
                                        .dsFont(14, relativeTo: .subheadline, role: .body)
                                        .foregroundStyle(STVTheme.secondary)
                                        .monospacedDigit()
                                    Button("清空") { pendingClear = item }
                                        .font(.stv(13, weight: .semibold))
                                        .foregroundStyle(DSTone.danger)
                                        .padding(.horizontal, 12).frame(height: 30)
                                        .background(Capsule().fill(DSTone.dangerSoft))
                                        .buttonStyle(PressScale())
                                        .disabled(!loaded || (sizes[item.rawValue] ?? 0) == 0)
                                        .opacity(!loaded || (sizes[item.rawValue] ?? 0) == 0 ? 0.4 : 1)
                                        .accessibilityIdentifier("cache.clear.\(item.rawValue)")
                                }
                            }
                        }
                    }
                    if loaded && totalBytes > 0 {
                        Button {
                            Task { await clearAll() }
                        } label: {
                            PillButtonPlain(title: "全部清空（\(Self.format(totalBytes))）", expand: true)
                        }
                        .buttonStyle(PressScale(scale: 0.98))
                        .padding(.horizontal, DS.Space.page)
                    }
                    Text("小说、漫画与频道下载的文件不是缓存，在「下载管理」里删除；验证 Cookie 在「设置 → 隐私」里清除。")
                        .font(.stv(12))
                        .foregroundStyle(STVTheme.tertiary)
                        .lineSpacing(3)
                        .padding(.horizontal, DS.Space.page)
                }
                .padding(.top, 14).padding(.bottom, 28)
            }
        }
        .dsSheetChrome([.fraction(0.8), .large])
        .dsToast($message, icon: "checkmark.circle.fill")
        .dsConfirm("清空\(pendingClear?.title ?? "")？",
                   isPresented: Binding(get: { pendingClear != nil }, set: { if !$0 { pendingClear = nil } }),
                   message: "只删除本机缓存，收藏、历史、下载与登录不受影响。",
                   confirm: "清空") {
            if let item = pendingClear {
                Task { await clear(item) }
            }
            pendingClear = nil
        }
        .task { await reloadSizes() }
    }

    private func subtitle(for item: Item) -> String {
        if item == .music && musicStore.cachedCount > 0 {
            return "\(item.subtitle) · 已缓存 \(musicStore.cachedCount) 首"
        }
        return item.subtitle
    }

    private static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private nonisolated static func directoryBytes(_ dir: URL) -> Int64 {
        let fm = FileManager.default
        guard let files = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in files {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
        }
        return total
    }

    private func reloadSizes() async {
        let playbackDir = EpisodePlaybackLoader.cacheDir
        let computed = await Task.detached(priority: .utility) {
            [
                Item.cover.rawValue: CoverStore.diskBytes(),
                Item.playback.rawValue: Self.directoryBytes(playbackDir),
                Item.prebuffer.rawValue: PrefetchStore.shared.totalBytes(),
            ]
        }.value
        var next = computed
        next[Item.music.rawValue] = musicStore.cacheBytes
        next[Item.channel.rawValue] = TGStore.shared.cacheBytes()
        sizes = next
        loaded = true
    }

    private func clear(_ item: Item) async {
        switch item {
        case .cover:
            await CoverStore.shared.clear()
        case .playback:
            let dir = EpisodePlaybackLoader.cacheDir
            await Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: dir)
            }.value
        case .prebuffer:
            PrefetchStore.shared.clearAll()
        case .music:
            musicStore.clearAudioCache()
        case .channel:
            TGStore.shared.clearCache()
        }
        message = "\(item.title)已清空"
        await reloadSizes()
    }

    private func clearAll() async {
        for item in Item.allCases {
            switch item {
            case .cover: await CoverStore.shared.clear()
            case .playback:
                let dir = EpisodePlaybackLoader.cacheDir
                await Task.detached(priority: .utility) {
                    try? FileManager.default.removeItem(at: dir)
                }.value
            case .prebuffer: PrefetchStore.shared.clearAll()
            case .music: musicStore.clearAudioCache()
            case .channel: TGStore.shared.clearCache()
            }
        }
        message = "全部缓存已清空"
        await reloadSizes()
    }
}
