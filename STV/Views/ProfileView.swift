import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers

struct ProfileView: View {
    @State private var message: String?
    @State private var loginPluginID: String?
    @State private var backupBusy: String?
    @State private var refreshTick = 0
    @State private var showUpdateMirror = false
    @State private var confirmClearPlaybackCache = false
    @State private var showReleaseList = false

    @ObservedObject private var webdav = WebDAVSync.shared
    @ObservedObject private var theme = AppThemeStore.shared
    @ObservedObject private var updater = AppUpdater.shared
    @ObservedObject private var coreStatus = DiscoverStatusStore.shared
    @Environment(\.layoutMetrics) private var layout
    @Environment(\.sideNavigationTitles) private var sideNavigationTitles

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if layout.tier == .expanded {
                    // 两栏严格等宽：宽度由布局给，不由内容 ideal 宽决定（右栏内容不再挤窄左栏）。
                    EqualHSplit(spacing: 20) {
                        VStack(alignment: .leading, spacing: 18) {
                            profileCardBlock
                            ProfileLibrary()
                            // 账号管理：只留片源插件账号（平台账号回各平台页内管理）。
                            AccountManagementCard(message: $message, loginPluginID: $loginPluginID)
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
                        ProfileLibrary()
                        AccountManagementCard(message: $message, loginPluginID: $loginPluginID)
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
        .floatingTopBar(estimatedHeight: sideNavigationTitles.contains("我的") ? 0 : 64) {
            if !sideNavigationTitles.contains("我的") {
                DSPageTitle(title: "我的")
                    .padding(.horizontal, layout.pagePadding)
                    .padding(.top, 8)
                    .padding(.bottom, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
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
        .confirmationDialog("清空播放缓存？", isPresented: $confirmClearPlaybackCache, titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                Task {
                    await Task.detached { try? FileManager.default.removeItem(at: EpisodePlaybackLoader.cacheDir) }.value
                    message = "播放缓存已清空"
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("已缓存的剧集片段会被删除，下次播放需重新加载；收藏与观看记录不受影响。")
        }
        .dsToast($message, icon: "checkmark.circle.fill")
    }

    private struct LoginTarget: Identifiable { let id: String }

    /// 「资料卡」一级分区标题（25pt 星星+波浪线，高于 19pt 的「观看历史」等分区标题、
    /// 低于 32pt 页大标题「我的」）+ 资料卡。标题左缘与卡片左缘对齐（卡自带 16pt 外边距）。
    private var profileCardBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            DSPageTitle(title: "资料卡", fontSize: 25)
                .padding(.horizontal, 16)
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
            footer: "支持 WebDAV 多端同步进度与插件；换证书自签或换机前也可导出本地备份，退到后台会自动写入系统「文件 → 我的 iPhone → i短剧 → AutoBackup」防掉签。备份不含登录凭据（cookie/密码），换机后各平台重新登录即可。",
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
            maintenance("清空封面缓存", "photo.stack") { await CoverStore.shared.clear(); message = "封面缓存已清空" }
            maintenance("清空播放缓存", "trash") { confirmClearPlaybackCache = true }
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
        Text("所有数据由本机直连上游，观看记录和收藏只保存在本机。\n\(Self.versionText)")
            .dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.tertiary).lineSpacing(3).padding(.horizontal, DS.Space.page)
            .contentShape(Rectangle())
            .onTapGesture { AchievementCenter.shared.bump("version.tap", threshold: 7) }
    }

    static var versionText: String {
        let i = Bundle.main.infoDictionary
        return "i短剧 \(i?["CFBundleShortVersionString"] as? String ?? "") (\(i?["CFBundleVersion"] as? String ?? ""))"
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
        if !coreStatus.isLinked { proxy = "内核未内置" }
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

/// 「账号管理」：只留片源插件账号，放在「我的收藏」下面、「外观与主题」上面。
/// 平台账号不在「我的」页汇总，回各平台页内（抖音「我的」/各模式账号入口）管理。
private struct AccountManagementCard: View {
    @Binding var message: String?
    @Binding var loginPluginID: String?

    var body: some View {
        DSSection("账号管理", separatorInset: 58) {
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
    @State private var pluginSheetHeight: CGFloat = ContentSizedSheet.initialHeight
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
                .padding(.horizontal, DS.Space.page)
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
                .dsCard(DS.Radius.xl)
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
        .dsCard(DS.Radius.xl)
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
        let shownContinueIDs = theme.showProfileContinue ? Set(continueItems.map(\.id)) : []
        let historyItems = Array(watching.filter { !shownContinueIDs.contains($0.id) }.prefix(10))
        VStack(alignment: .leading, spacing: 14) {
            // 「继续观看」「观看历史」「我的收藏」三组同级同款：标题 + 右侧入口 + 单行横滑，直接浮在背景上。
            if theme.showProfileContinue, !continueItems.isEmpty {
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

/// 我的页三组共用的一行：标题（✦ + 手绘下划线，来自 DSSectionHeader）+ 右侧「全部 / 管理」，下面一条横向滚动。
private struct ProfilePosterRow<More: View, Content: View>: View {
    let title: String
    @ViewBuilder var more: More
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: title) { more }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 10) {
                    content
                }
                .padding(.horizontal, DS.Space.page)
            }
            .compatScrollBounceBasedOnSize(axes: .horizontal)
        }
    }
}

/// 继续观看 / 观看历史用的卡：DS.Poster.standard 竖版封面（直播网格档，与网格/货架同宽） + 进度 + 集数 + 标题。
private struct WatchProgressCard: View {
    let progress: WatchProgress
    var showProgressBar = true
    @Environment(\.zoomNS) private var ns

    var body: some View {
        NavigationLink(value: Route.series(progress.series)) {
            VStack(alignment: .leading, spacing: 5) {
                CoverView(url: progress.series.cover, corner: 0, maxPixelSize: CoverPixels.poster)
                    .dsPosterFrame(DS.Poster.standard)
                    .overlay {
                        LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)
                            .allowsHitTesting(false)
                    }
                    .overlay(alignment: .bottom) {
                        VStack(spacing: 4) {
                            Text(progress.resumeLabel).font(.stv(10, weight: .semibold)).foregroundStyle(.white)
                            if showProgressBar {
                                DSProgressBar(value: progress.fraction, track: .white.opacity(0.25))
                            }
                        }
                        .padding(.horizontal, 6).padding(.bottom, 6)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                    .zoomSource(progress.series.id, ns)
                Text(progress.series.title)
                    .font(.stv(11, weight: .medium))
                    .foregroundStyle(STVTheme.text)
                    .lineLimit(1)
                    .frame(width: DS.Poster.standard.width, alignment: .leading)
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

/// 我的收藏用的卡：同样 DS.Poster.standard 竖版海报（直播网格档） + 标题，圆角与间距和上面两组一致。
private struct FavoritePosterCard: View {
    let series: HGSeries
    @Environment(\.zoomNS) private var ns

    var body: some View {
        NavigationLink(value: Route.series(series)) {
            VStack(alignment: .leading, spacing: 5) {
                CoverView(url: series.cover, corner: 0, maxPixelSize: CoverPixels.poster)
                    .dsPosterFrame(DS.Poster.standard)
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                    .zoomSource(series.id, ns)
                Text(series.title)
                    .font(.stv(11, weight: .medium))
                    .foregroundStyle(STVTheme.text)
                    .lineLimit(1)
                    .frame(width: DS.Poster.standard.width, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale(scale: 0.97))
    }
}

/// 「自定义外观」单一入口：和外观 / 背景有关的全部收进一个页面——主题（默认/手绘金）、
/// 头像形状与头像框、会员状态、自定义背景、自定义字体、自定义高亮、跟随系统/浅色/深色、
/// 页面与资料卡显示开关，不再散落在资料编辑等各处。
private struct ProfileAppearanceSection: View {
    @ObservedObject private var theme = AppThemeStore.shared
    @ObservedObject private var accent = AppAccentStore.shared
    @State private var showCustomAppearance = false

    private var summary: String {
        let themeTitle = theme.visualTheme == .doodleGold ? "手绘金" : "默认主题"
        return "\(themeTitle) · \(theme.appearance.title) · \(accent.title)"
    }

    var body: some View {
        DSSection("外观与主题", separatorInset: 58) {
            DSRow("自定义外观", icon: "paintbrush.pointed",
                  subtitle: "主题 / 头像 / 会员 / 背景 / 字体 / 高亮 / 深浅色 / 显示",
                  value: summary, chevron: true,
                  action: {
                DS.tick()
                showCustomAppearance = true
            })
            .accessibilityIdentifier("profile.customAppearance")
            .sheet(isPresented: $showCustomAppearance) {
                CustomAppearanceSheet()
            }
        }
    }
}

/// 自定义外观页：所有外观 / 背景相关设置一页收齐。主题、深浅色、头像形状、头像框在本页直接切换；
/// 会员状态 / 背景 / 字体 / 高亮 / 显示开关点行进各自的子弹窗（单 sheet(item:) 避免叠弹窗失效）。
private struct CustomAppearanceSheet: View {
    @ObservedObject private var theme = AppThemeStore.shared
    @ObservedObject private var fonts = AppFontStore.shared
    @ObservedObject private var accent = AppAccentStore.shared
    @ObservedObject private var background = AppBackgroundStore.shared
    @ObservedObject private var profile = LocalProfileStore.shared
    @Environment(\.dismiss) private var dismiss

    private enum AppearanceSheet: Identifiable {
        case background, fonts, palette, homeToggles, member, cardToggles, aiSuite, aiChat
        var id: Self { self }
    }
    @State private var activeSheet: AppearanceSheet?
    @State private var framePickerItem: PhotosPickerItem?
    @State private var showFrameImporter = false
    @State private var showAIFrame = false
    @State private var confirmDeleteFrame = false
    @State private var frameMessage: String?
    @State private var frameIsError = false

    var body: some View {
        AppModalContainer(
            title: "自定义外观",
            cancelTitle: nil,
            confirmTitle: "完成",
            onConfirm: { dismiss() }
        ) {
            VStack(alignment: .leading, spacing: 18) {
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
                         ? "深色金底 + 金色手绘描边，高亮已切鎏金；切回默认会恢复之前的高亮。"
                         : "手绘金是深色金底 + 金色手绘虚线描边，星星与波浪线随之变金。")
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

                group("头像") {
                    // 形状只剩圆形 / 圆角方形；改形状走 store 重渲染成品图。
                    HStack(spacing: 10) {
                        ForEach(AvatarShape.allCases) { item in
                            avatarChoice(title: item.title, selected: profile.avatarShape == item) {
                                AvatarTile(image: profile.avatarThumb ?? profile.avatar,
                                           shape: item, frame: .none, size: 44)
                            } action: {
                                profile.setAvatarShape(item)
                            }
                            .accessibilityIdentifier("appearance.avatarShape.\(item.rawValue)")
                        }
                        Spacer(minLength: 0)
                    }
                    // 头像框：无边框 / 彩虹 / 自定义（上传过才出现自定义选项）。
                    HStack(spacing: 10) {
                        ForEach(AvatarFrame.allCases.filter { $0 != .custom || profile.customFrameImage != nil }) { item in
                            avatarChoice(title: item.title, selected: profile.avatarFrame == item) {
                                AvatarTile(image: profile.avatarThumb ?? profile.avatar,
                                           shape: profile.avatarShape, frame: item, size: 44)
                            } action: {
                                profile.avatarFrame = item
                            }
                            .accessibilityIdentifier("appearance.avatarFrame.\(item.rawValue)")
                        }
                        Spacer(minLength: 0)
                    }
                    customFrameBlock
                }

                group("自定义", inset: false) {
                    DSSection(separatorInset: 58) {
                        DSRow("自定义背景", icon: "photo.on.rectangle.angled",
                              value: background.enabled && background.hasImage ? "已开启" : "未开启",
                              chevron: true,
                              action: { DS.tick(); activeSheet = .background })
                        .accessibilityIdentifier("appearance.background")

                        DSRow("自定义字体", icon: "textformat",
                              value: fonts.selectedID ?? "系统字体", chevron: true,
                              action: { DS.tick(); activeSheet = .fonts })
                        .accessibilityIdentifier("appearance.fonts")

                        // 标准设置行：图标 + 标题 + 当前色小圆点 + 色名 + 箭头。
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
                            activeSheet = .palette
                        }
                        .accessibilityIdentifier("appearance.accent.row")

                        DSRow("页面显示开关", icon: "eye",
                              subtitle: "继续观看 / 观看历史 / 我的收藏", chevron: true,
                              action: { DS.tick(); activeSheet = .homeToggles })
                        .accessibilityIdentifier("appearance.homeToggles.row")

                        DSRow(title: "会员状态", icon: "crown") {
                            HStack(spacing: 8) {
                                if profile.memberEnabled {
                                    MemberStatusPill(text: profile.memberText,
                                                     icon: profile.memberIcon,
                                                     color: profile.memberColor)
                                } else {
                                    Text("已隐藏")
                                        .dsFont(14, relativeTo: .subheadline, role: .body)
                                        .foregroundStyle(STVTheme.secondary)
                                }
                                Image(systemName: "chevron.right")
                                    .font(.stv(12, weight: .semibold))
                                    .foregroundStyle(STVTheme.tertiary)
                            }
                        }
                        .onTapGesture {
                            DS.tick()
                            activeSheet = .member
                        }
                        .accessibilityIdentifier("appearance.member.row")

                        DSRow("资料卡显示", icon: "person.text.rectangle",
                              subtitle: "连续天数 / 生日 / 星座 / MBTI / 佩戴徽章", chevron: true,
                              action: { DS.tick(); activeSheet = .cardToggles })
                        .accessibilityIdentifier("appearance.cardToggles.row")

                        DSRow("AI 全套", icon: "sparkles",
                              subtitle: "背景 / 徽章 / 配色 / 弹幕 / 推荐 / 总结 / 翻译 / 封面", chevron: true,
                              action: { DS.tick(); activeSheet = .aiSuite })
                        .accessibilityIdentifier("appearance.aiSuite.row")

                        DSRow("AI 聊天", icon: "bubble.left.and.text.bubble.right",
                              subtitle: "可命名人格 / 记忆 / 找剧 / 看图 / 语音说话", chevron: true,
                              action: { DS.tick(); activeSheet = .aiChat })
                        .accessibilityIdentifier("appearance.aiChat.row")
                    }
                }
            }
            .padding(.top, 14)
        }
        .presentationDetents([.fraction(0.64), .large])
        .presentationDragIndicator(.hidden)
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .background:
                AppModalContainer(
                    title: "自定义背景",
                    cancelTitle: nil,
                    confirmTitle: "完成",
                    onConfirm: { activeSheet = nil }
                ) {
                    AppBackgroundSettingsView()
                        .padding(16)
                }
                .presentationDetents([.fraction(0.56), .large])
                .presentationDragIndicator(.hidden)
            case .fonts:
                AppModalContainer(
                    title: "自定义字体",
                    cancelTitle: nil,
                    confirmTitle: "完成",
                    onConfirm: { activeSheet = nil }
                ) {
                    AppFontSettingsView()
                }
                .presentationDetents([.fraction(0.56), .large])
                .presentationDragIndicator(.hidden)
            case .palette:
                AccentPaletteSheet()
            case .homeToggles:
                AppModalContainer(
                    title: "页面显示开关",
                    cancelTitle: nil,
                    confirmTitle: "完成",
                    onConfirm: { activeSheet = nil }
                ) {
                    VStack(spacing: 16) {
                        homeToggle("首页继续观看", scope: "影响首页", isOn: $theme.showHomeContinue, id: "profile.home.continue")
                        homeToggle("我的页继续观看", scope: "影响「我的」页", isOn: $theme.showProfileContinue, id: "profile.profile.continue")
                        homeToggle("观看历史", scope: "影响「我的」页", isOn: $theme.showHomeHistory, id: "profile.home.history")
                        homeToggle("我的收藏", scope: "影响「我的」页", isOn: $theme.showHomeFavorites, id: "profile.home.favorites")
                    }
                    .padding(16)
                }
                .presentationDetents([.height(360), .large])
                .presentationDragIndicator(.hidden)
            case .member:
                MemberStatusEditorSheet()
            case .aiSuite:
                AISuiteView()
            case .aiChat:
                AIChatView()
            case .cardToggles:
                AppModalContainer(
                    title: "资料卡显示",
                    cancelTitle: nil,
                    confirmTitle: "完成",
                    onConfirm: { activeSheet = nil }
                ) {
                    VStack(spacing: 16) {
                        homeToggle("显示连续天数", scope: "观影报告行里的「连续打卡 N 天」", isOn: $profile.showStreak, id: "appearance.card.streak")
                        homeToggle("显示生日日期", scope: "账号卡标签行里的 YYYY-MM-DD", isOn: $profile.showBirthdayDate, id: "appearance.card.birthday")
                        homeToggle("显示星座", scope: "账号卡标签行；关掉日期后只留星座", isOn: $profile.showZodiac, id: "appearance.card.zodiac")
                        homeToggle("显示 MBTI", scope: "账号卡标签行里的 16 型", isOn: $profile.showMBTI, id: "appearance.card.mbti")
                        homeToggle("显示已佩戴徽章", scope: "账号卡中间的佩戴徽章；关掉后只留成就入口", isOn: $profile.showBadgeRow, id: "appearance.card.badges")
                    }
                    .padding(16)
                }
                .presentationDetents([.height(430), .large])
                .presentationDragIndicator(.hidden)
            }
        }
    }

    /// 自定义头像框：大预览 + 上传（相册/文件）+ 删除。PNG 透明图，头像居中约占 80%。
    private var customFrameBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                // 预览用真实头像 + 当前形状；没上传时按当前框展示，上传后切自定义实时看效果。
                AvatarView(size: 72,
                           shapeOverride: profile.avatarShape,
                           frameOverride: profile.customFrameImage == nil ? profile.avatarFrame : .custom)
                    .frame(width: 80, height: 80)
                VStack(alignment: .leading, spacing: 4) {
                    Text(profile.customFrameImage == nil ? "自定义头像框" : "自定义头像框 · 已上传")
                        .font(.stv(14, weight: .semibold))
                        .foregroundStyle(STVTheme.text)
                    Text("上传透明底 PNG，中间镂空；头像居中约占 80%，框图会按圆形 / 圆角方形自动适配裁切。")
                        .font(.stv(11))
                        .foregroundStyle(STVTheme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                PhotosPicker(selection: $framePickerItem, matching: .images, photoLibrary: .shared()) {
                    Label(profile.customFrameImage == nil ? "从相册上传" : "更换头像框",
                          systemImage: "photo.on.rectangle.angled")
                        .font(.stv(13, weight: .medium))
                        .foregroundStyle(STVTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(STVTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("appearance.customFrame.photos")

                Button {
                    DS.tick()
                    showFrameImporter = true
                } label: {
                    Label("从文件导入", systemImage: "folder")
                        .font(.stv(13, weight: .medium))
                        .foregroundStyle(STVTheme.text)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(STVTheme.glass, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("appearance.customFrame.files")

                if profile.customFrameImage != nil {
                    Button(role: .destructive) {
                        DS.tick()
                        confirmDeleteFrame = true
                    } label: {
                        Label("删除", systemImage: "trash")
                            .font(.stv(13, weight: .medium))
                            .foregroundStyle(STVTheme.accentWarm)
                            .frame(width: 84)
                            .frame(height: 40)
                            .background(STVTheme.glass, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("appearance.customFrame.delete")
                }
            }
            Button {
                DS.tick()
                showAIFrame = true
            } label: {
                Label("AI 帮我做头像框（按当前形状自动适配）", systemImage: "sparkles")
                    .font(.stv(13, weight: .medium))
                    .foregroundStyle(STVTheme.text)
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .background(STVTheme.glass, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("appearance.customFrame.ai")
            if let frameMessage {
                Text(frameMessage)
                    .font(.stv(11))
                    .foregroundStyle(frameIsError ? STVTheme.accentWarm : STVTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
            .stroke(STVTheme.glassBorderLine, lineWidth: 0.7))
        .onChange(of: framePickerItem) { item in
            guard let item else { return }
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                await MainActor.run {
                    framePickerItem = nil
                    if let data {
                        applyCustomFrame(data: data)
                    } else {
                        frameMessage = "这张图读不出来，换一张试试。"
                        frameIsError = true
                    }
                }
            }
        }
        .fileImporter(isPresented: $showFrameImporter,
                      allowedContentTypes: [.png],
                      allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    applyCustomFrame(data: data)
                } else {
                    frameMessage = "这个文件读不出来，换一个试试。"
                    frameIsError = true
                }
            case .failure(let error):
                frameMessage = "打开文件失败：\(error.localizedDescription)"
                frameIsError = true
            }
        }
        .sheet(isPresented: $showAIFrame) { AIAvatarFrameView() }
        .confirmationDialog("删除自定义头像框？", isPresented: $confirmDeleteFrame, titleVisibility: .visible) {
            Button("删除头像框", role: .destructive) {
                profile.removeCustomFrame()
                frameMessage = "已删除自定义头像框。"
                frameIsError = false
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删掉后头像恢复无边框，之后可以重新上传。")
        }
    }

    private func applyCustomFrame(data: Data) {
        if let error = profile.setCustomFrame(data: data) {
            frameMessage = error
            frameIsError = true
        } else {
            frameMessage = "已应用自定义头像框。"
            frameIsError = false
        }
    }

    /// 头像形状 / 头像框选择块：真实头像预览 + 名称，选中外圈高亮。
    private func avatarChoice<Preview: View>(title: String, selected: Bool,
                                             @ViewBuilder preview: () -> Preview,
                                             action: @escaping () -> Void) -> some View {
        Button {
            DS.tick()
            withAnimation(DS.motion(DS.select, reduce: false)) { action() }
        } label: {
            VStack(spacing: 5) {
                preview()
                    .frame(width: 52, height: 52)
                Text(title)
                    .font(.stv(11, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? STVTheme.accentPrimary : STVTheme.textSecondary)
                    .lineLimit(1)
            }
            .frame(width: 72)
            .padding(.vertical, 8)
            .background(selected ? STVTheme.accentSoft : STVTheme.glass,
                        in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                .stroke(selected ? STVTheme.accentPrimary : STVTheme.glassBorderLine,
                        lineWidth: selected ? 1.6 : 0.7))
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// inset=true 时内容补页面边距；DSSection 自带边距的组传 false，避免双层内缩与上方分段条不对齐。
    private func group<Content: View>(_ title: String, inset: Bool = true,
                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.stv(12, weight: .semibold))
                .foregroundStyle(STVTheme.textSecondary)
                .padding(.horizontal, DS.Space.xl)
            VStack(alignment: .leading, spacing: 10) {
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

/// 「平台与内核」：对照 MyDouyin 设置「平台与账号 / 关于与诊断」补齐——
/// 插件市场与代理设置此前只在发现页平台切换器里，内核状态此前无处可看；
/// 三者都直连现有内核店/弹窗，不新造入口逻辑。平台账号汇总此前已明确
/// 从「我的」移除（回各平台页内管理），不在此恢复。
private struct ProfilePlatformSection: View {
    @ObservedObject private var status = DiscoverStatusStore.shared
    @State private var showMarket = false
    @State private var showProxy = false

    private var proxySubtitle: String {
        guard status.isLinked else { return "内核未内置" }
        guard let proxy = status.proxyUrl else { return "TikTok / YouTube 需要" }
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

    var body: some View {
        DSSection("平台与内核", separatorInset: 58) {
            DSRow(
                "插件市场",
                icon: "shippingbox",
                subtitle: "安装 / 更新发现页平台插件，装好即成为一个平台入口",
                value: status.market.isEmpty ? nil : "\(status.market.count) 个",
                chevron: true
            ) { showMarket = true }
            .accessibilityIdentifier("profile.pluginMarket")
            DSRow(
                "代理设置",
                icon: "network",
                subtitle: proxySubtitle,
                chevron: true
            ) { showProxy = true }
            .accessibilityIdentifier("profile.proxy")
            DSRow(
                "内核状态",
                icon: "cpu",
                subtitle: "点按重新检测平台、登录与市场状态",
                value: kernelValue
            ) { Task { await status.refresh() } }
            .accessibilityIdentifier("profile.kernelStatus")
        }
        .task { await status.refreshIfStale() }
        .sheet(isPresented: $showMarket) {
            // 从「我的」进来：安装后留在市场里（可继续装/更新）；
            // 点已装插件「打开」只关市场，不在此跨页跳转平台。
            PluginMarketplaceSheet(onOpen: { _ in showMarket = false })
        }
        .sheet(isPresented: $showProxy) {
            CoreProxySettingsSheet()
        }
    }
}
