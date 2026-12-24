import SwiftUI

/// 平台切换的分组（参考 MyDouyin 侧栏）：按内容类型而非形态粗分。
/// 只列内核内置/预装的静态目录平台；已装插件动态生成的入口不在这里出现
/// （插件只在插件市场/片源里），市场未装插件也不再占行。
enum PlatformSwitcherGroup: CaseIterable {
    case shortVideo
    case hongguo
    case videoCommunity
    case drama
    case live
    case readListen

    var title: String {
        switch self {
        case .shortVideo: return "短视频"
        case .hongguo: return "红果短剧"
        case .videoCommunity: return "视频社区"
        case .drama: return "影视剧集"
        case .live: return "聚合直播"
        case .readListen: return "阅读听书"
        }
    }

    var symbol: String {
        switch self {
        case .shortVideo: return "play.rectangle.fill"
        case .hongguo: return "flame.fill"
        case .videoCommunity: return "play.tv.fill"
        case .drama: return "tv.fill"
        case .live: return "dot.radiowaves.left.and.right"
        case .readListen: return "books.vertical.fill"
        }
    }

    var platformIDs: [String] {
        switch self {
        case .shortVideo: return ["douyin", "tiktok"]
        case .hongguo: return ["hongguo"]
        case .videoCommunity: return ["bili", "youtube"]
        case .drama: return ["renren", "tvbox", "dongpian"]
        case .live: return ["live"]
        case .readListen: return ["fanqie", "ximalaya", "weread"]
        }
    }

    static var allIDs: Set<String> { Set(allCases.flatMap(\.platformIDs)) }
}

/// 切换弹窗的预计算快照：分组行 + 常用在打开前算好缓存，
/// 点开即呈现；状态灯/登录态在呈现后异步刷新，不阻塞首帧。
@MainActor
final class PlatformSwitcherCache {
    static let shared = PlatformSwitcherCache()

    struct Snapshot {
        var recents: [DiscoverPlatform]
        var groups: [(group: PlatformSwitcherGroup, rows: [DiscoverPlatform])]
        var recentsKey: String
    }

    private(set) var snapshot: Snapshot?

    /// 预热：发现页/抖音顶栏出现时调用，打开弹窗时直接用。
    func warm() {
        _ = current()
    }

    func current() -> Snapshot {
        let recentsKey = PlatformRecents.ids.joined(separator: ",")
        if let snapshot, snapshot.recentsKey == recentsKey {
            return snapshot
        }
        let byID = Dictionary(uniqueKeysWithValues: DiscoverPlatform.all.map { ($0.id, $0) })
        let groups = PlatformSwitcherGroup.allCases.compactMap { group -> (PlatformSwitcherGroup, [DiscoverPlatform])? in
            let rows = group.platformIDs.compactMap { byID[$0] }
            return rows.isEmpty ? nil : (group, rows)
        }
        // 常用置顶保留，但只留分组内的内置平台（插件动态入口不进切换弹窗）。
        var seen = Set<String>()
        var recents: [DiscoverPlatform] = []
        for id in PlatformRecents.ids + ["douyin", "hongguo", "bili"] {
            guard PlatformSwitcherGroup.allIDs.contains(id),
                  seen.insert(id).inserted, let platform = byID[id] else { continue }
            recents.append(platform)
            if recents.count >= 3 { break }
        }
        let built = Snapshot(recents: recents, groups: groups, recentsKey: recentsKey)
        snapshot = built
        return built
    }
}

/// 平台切换 sheet（参考 MyDouyin 切换平台弹窗）：顶部固定搜索框（按平台名过滤）
/// + 片库 + 设置三个入口，插件市场固定在标题区；下方常用置顶 + 分组列表。
/// 平台再多也能搜、不用滑到底。行状态（状态灯/登录/安装）呈现后异步刷新。
///
/// 两个状态不直接进入：预装插件未装 → 引导去插件市场安装（装好直接进入）；
/// 需代理且未配 → 先弹代理设置（保存或「仍然进入」后进入）。
/// 其余状态（含未登录、内核未内置）照常进入，页面内有对应空态。
struct PlatformSwitcherSheet: View {
    let currentID: String
    var onSelect: (DiscoverPlatform) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var status = DiscoverStatusStore.shared
    @State private var snapshot = PlatformSwitcherCache.shared.current()
    @State private var marketFocusID: String?
    @State private var showMarket = false
    @State private var proxyFor: DiscoverPlatform?
    @State private var loginFor: DiscoverPlatform?
    @State private var showLibrary = false
    @State private var showPlatformSettings = false
    @State private var pendingSelect: DiscoverPlatform?
    @State private var query = ""

    var body: some View {
        DSSheet(
            title: "切换平台",
            trailing: { marketButton },
            content: {
                VStack(spacing: 0) {
                    topBar
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            if !status.isLinked {
                                notice("内核未内置：平台内容暂时打不开，先看看都有哪些。")
                            }
                            if filteredGroups.isEmpty && filteredRecents.isEmpty {
                                DSEmptyState("没有找到「\(trimmedQuery)」",
                                             systemImage: "magnifyingglass",
                                             message: "换个平台名试试，或清空搜索看全部平台。")
                                    .padding(.top, 40)
                            } else {
                                if !filteredRecents.isEmpty { recentsRow }
                                ForEach(filteredGroups, id: \.group) { entry in
                                    section(group: entry.group, rows: entry.rows)
                                }
                            }
                        }
                        .padding(.horizontal, DS.Space.page)
                        .padding(.top, 6)
                        .padding(.bottom, 24)
                    }
                    .scrollDismissesKeyboard(.interactively)
                }
            },
            footer: { EmptyView() }
        )
        .dsSheetChrome([.large])
        // 打开即呈现预计算快照；状态异步刷新（新鲜则跳过），不阻塞首帧。
        .task { await status.refreshIfStale() }
        .sheet(isPresented: $showMarket, onDismiss: {
            // 装好直接进入该平台：等市场 sheet 退场后再切换+关闭本 sheet。
            if let pending = pendingSelect {
                pendingSelect = nil
                select(pending)
            }
        }) {
            PluginMarketplaceSheet(
                focusID: marketFocusID,
                onInstalled: { id in
                    pendingSelect = DiscoverPlatform.find(id)
                },
                onOpen: { platform in pendingSelect = platform }
            )
        }
        .sheet(item: $proxyFor) { platform in
            CoreProxySettingsSheet(
                onSaved: { _ in select(platform) },
                forPlatform: platform
            )
        }
        .sheet(item: $loginFor) { platform in
            CoreLoginSheet(platform: platform)
                .onDisappear { Task { await status.refresh() } }
        }
        .sheet(isPresented: $showLibrary) {
            PlatformLibrarySheet()
        }
        .sheet(isPresented: $showPlatformSettings) {
            PlatformSettingsSheet(proxySubtitle: proxySubtitle)
        }
        .accessibilityIdentifier("screen.platformSwitcher")
    }

    /// 插件市场入口固定在顶部标题区（不随列表滚动）。
    private var marketButton: some View {
        Button {
            DS.tick()
            marketFocusID = nil
            showMarket = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "shippingbox.fill")
                    .font(.stv(12, weight: .semibold))
                Text("插件市场")
                    .font(.stv(13, weight: .semibold))
            }
            .foregroundStyle(STVTheme.accent)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(STVTheme.accentSoft, in: Capsule())
            .overlay(Capsule().stroke(STVTheme.accentLine, lineWidth: 0.7))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("switcher.pluginMarket")
        .accessibilityLabel("打开插件市场，\(marketSubtitle)")
    }

    // MARK: Top bar（搜索 + 片库 + 设置，固定不随列表滚动）

    private var topBar: some View {
        HStack(spacing: 8) {
            searchField
            entryButton(icon: "play.square.stack.fill", title: "片库",
                        id: "switcher.library") { showLibrary = true }
            entryButton(icon: "gearshape.fill", title: "设置",
                        id: "switcher.platformSettings") { showPlatformSettings = true }
        }
        .padding(.horizontal, DS.Space.page)
        .padding(.bottom, 10)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.stv(14, weight: .semibold))
                .foregroundStyle(STVTheme.tertiary)
            TextField("搜平台", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.stv(15))
                .foregroundStyle(STVTheme.text)
                .submitLabel(.search)
            if !query.isEmpty {
                Button {
                    query = ""
                    DS.tick()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(STVTheme.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .frame(maxWidth: .infinity)
        .background(STVTheme.glass, in: Capsule())
        .overlay(Capsule().stroke(STVTheme.glassBorder, lineWidth: 0.7))
        .accessibilityIdentifier("switcher.search")
    }

    private func entryButton(icon: String, title: String, id: String,
                             action: @escaping () -> Void) -> some View {
        Button {
            DS.tick()
            action()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.stv(13, weight: .semibold))
                Text(title).font(.stv(14, weight: .semibold))
            }
            .foregroundStyle(STVTheme.text)
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(STVTheme.glass, in: Capsule())
            .overlay(Capsule().stroke(STVTheme.glassBorder, lineWidth: 0.7))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityIdentifier(id)
    }

    // MARK: Search filtering

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func matches(_ platform: DiscoverPlatform, groupTitle: String? = nil) -> Bool {
        let q = trimmedQuery
        guard !q.isEmpty else { return true }
        let haystacks = [platform.name, platform.subtitle, platform.id, platform.mode,
                         groupTitle ?? ""]
        return haystacks.contains { $0.localizedCaseInsensitiveContains(q) }
    }

    private var filteredRecents: [DiscoverPlatform] {
        snapshot.recents.filter { matches($0) }
    }

    private var filteredGroups: [(group: PlatformSwitcherGroup, rows: [DiscoverPlatform])] {
        snapshot.groups.compactMap { entry in
            let rows = entry.rows.filter { matches($0, groupTitle: entry.group.title) }
            return rows.isEmpty ? nil : (entry.group, rows)
        }
    }

    // MARK: Sections

    private var recentsRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("常用", symbol: "clock.arrow.circlepath")
            HStack(spacing: 8) {
                ForEach(filteredRecents) { platform in
                    Button {
                        DS.tick()
                        tap(platform)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: platform.symbol).font(.stv(12, weight: .semibold))
                            Text(platform.name).font(.stv(13, weight: .medium))
                        }
                        .foregroundStyle(platform.id == currentID ? STVTheme.accent : STVTheme.text)
                        .padding(.horizontal, 12)
                        .frame(height: DS.Metric.chipHeight)
                        .background(platform.id == currentID ? STVTheme.accentSoft : STVTheme.glass,
                                    in: Capsule())
                        .overlay(Capsule().stroke(
                            platform.id == currentID ? STVTheme.accentLine : STVTheme.glassBorder,
                            lineWidth: 0.7))
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func section(group: PlatformSwitcherGroup, rows: [DiscoverPlatform]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(group.title, symbol: group.symbol)
            VStack(spacing: 0) {
                ForEach(rows) { platform in
                    if platform.id != rows.first?.id {
                        Rectangle().fill(STVTheme.divider).frame(height: 0.6)
                            .padding(.leading, 52)
                    }
                    row(platform)
                }
            }
            .background(STVTheme.bgCard, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                .stroke(STVTheme.borderSubtle, lineWidth: 0.7))
        }
    }

    private func sectionTitle(_ title: String, symbol: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.stv(12, weight: .semibold))
                .foregroundStyle(STVTheme.accent)
            Text(title).font(.stv(13, weight: .bold)).foregroundStyle(STVTheme.text)
        }
        .accessibilityAddTraits(.isHeader)
    }

    private func row(_ platform: DiscoverPlatform) -> some View {
        PlatformSwitcherRow(
            platform: platform,
            isCurrent: platform.id == currentID,
            state: status.state(platform.mode),
            signedIn: status.info(platform.mode)?.signedIn == true,
            needsLogin: status.info(platform.mode)?.needsLogin == true,
            installed: status.isInstalled(platform),
            isLinked: status.isLinked,
            onTap: { tap(platform) },
            onInstall: {
                marketFocusID = platform.mode
                showMarket = true
            },
            onLogin: { loginFor = platform }
        )
        .equatable()
    }

    private var marketSubtitle: String {
        if !status.isLinked { return "内核未内置" }
        let installed = status.market.filter(\.isInstalled).count
        return status.market.isEmpty ? "小红书 / 知乎等插件在这里装"
            : "已装 \(installed) 个 · 共 \(status.market.count) 个"
    }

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

    private func notice(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "minus.circle").font(.stv(13)).foregroundStyle(STVTheme.tertiary)
            Text(text).font(.stv(12)).foregroundStyle(STVTheme.secondary)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
    }

    // MARK: Tap routing

    private func tap(_ platform: DiscoverPlatform) {
        if status.isLinked && !status.isInstalled(platform) {
            marketFocusID = platform.mode
            showMarket = true
            return
        }
        if platform.requiresProxy && status.isLinked
            && (status.proxyUrl ?? "").isEmpty && status.proxyUrl != nil {
            proxyFor = platform
            return
        }
        select(platform)
    }

    private func select(_ platform: DiscoverPlatform) {
        onSelect(platform)
        dismiss()
    }
}

/// 单行平台（Equatable：状态刷新时未变化的行不重绘，弹窗呈现/滚动更跟手）。
private struct PlatformSwitcherRow: View, Equatable {
    let platform: DiscoverPlatform
    let isCurrent: Bool
    let state: DiscoverStatusStore.State
    let signedIn: Bool
    let needsLogin: Bool
    let installed: Bool
    let isLinked: Bool
    var onTap: () -> Void
    var onInstall: () -> Void
    var onLogin: () -> Void

    static func == (lhs: PlatformSwitcherRow, rhs: PlatformSwitcherRow) -> Bool {
        lhs.platform.id == rhs.platform.id
            && lhs.isCurrent == rhs.isCurrent
            && lhs.state == rhs.state
            && lhs.signedIn == rhs.signedIn
            && lhs.needsLogin == rhs.needsLogin
            && lhs.installed == rhs.installed
            && lhs.isLinked == rhs.isLinked
    }

    var body: some View {
        HStack(spacing: 12) {
            Button {
                DS.tick()
                onTap()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: platform.symbol)
                        .font(.stv(16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(platform.tint.opacity(installed ? 1 : 0.45),
                                    in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(platform.name)
                                .font(.stv(15, weight: .semibold))
                                .foregroundStyle(STVTheme.text)
                                .lineLimit(1)
                            if isCurrent {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.stv(13)).foregroundStyle(STVTheme.accent)
                            }
                            if platform.requiresProxy {
                                Text("需代理")
                                    .font(.stv(10, weight: .medium))
                                    .foregroundStyle(STVTheme.accentWarm)
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(STVTheme.warmSoft, in: Capsule())
                            }
                        }
                        Text(platform.subtitle)
                            .font(.stv(12)).foregroundStyle(STVTheme.tertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            trailing
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .accessibilityIdentifier("switcher.platform.\(platform.id)")
    }

    @ViewBuilder
    private var trailing: some View {
        if isLinked && !installed {
            Button {
                DS.tick()
                onInstall()
            } label: {
                Text("安装")
                    .font(.stv(12, weight: .semibold))
                    .foregroundStyle(STVTheme.onAccent)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(STVTheme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("安装\(platform.name)插件")
        } else {
            VStack(alignment: .trailing, spacing: 3) {
                HStack(spacing: 4) {
                    Circle().fill(state.color).frame(width: 6, height: 6)
                    Text(state.text)
                        .font(.stv(11)).foregroundStyle(STVTheme.tertiary)
                        .lineLimit(1)
                }
                loginTrailing
            }
        }
    }

    @ViewBuilder
    private var loginTrailing: some View {
        if signedIn {
            Text("已登录").font(.stv(11)).foregroundStyle(STVTheme.ok)
        } else if platform.supportsCookieLogin && isLinked {
            Button {
                DS.tick()
                onLogin()
            } label: {
                Text("去登录")
                    .font(.stv(11, weight: .semibold))
                    .foregroundStyle(STVTheme.accent)
            }
            .buttonStyle(.plain)
        } else if needsLogin {
            Text("需登录").font(.stv(11)).foregroundStyle(STVTheme.tertiary)
        }
    }
}

/// 片库：收藏 / 观看历史枢纽（复用现有 LibraryListView，详情走全局 routes）。
private struct PlatformLibrarySheet: View {
    @State private var kind: LibraryListView.Kind = .favorites

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                SegmentedTabs(items: [.favorites, .history], selection: $kind,
                              label: { $0 == .favorites ? "我的收藏" : "观看历史" },
                              idPrefix: "switcher.library")
                    .padding(.horizontal, DS.Space.page)
                    .padding(.vertical, 10)
                LibraryListView(kind: kind)
                    .id(kind)
            }
            .background(STVTheme.bg.ignoresSafeArea())
            .routes()
        }
        .dsSheetChrome([.large])
        .accessibilityIdentifier("screen.platformLibrary")
    }
}

/// 平台设置：代理 + 客厅伴侣（从切换弹窗「设置」进入）。
private struct PlatformSettingsSheet: View {
    let proxySubtitle: String
    @State private var showProxy = false
    @State private var showCompanion = false

    var body: some View {
        DSSheet(title: "平台设置") {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    row(icon: "network", title: "代理设置", subtitle: proxySubtitle) {
                        showProxy = true
                    }
                    Rectangle().fill(STVTheme.divider).frame(height: 0.6)
                        .padding(.leading, 64)
                    row(icon: "desktopcomputer.and.macbook", title: "客厅伴侣",
                        subtitle: "与电脑端 MyDouyin 配对，点赞/收藏等写操作借电脑签名") {
                        showCompanion = true
                    }
                }
                .background(STVTheme.bgCard,
                            in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                    .stroke(STVTheme.borderSubtle, lineWidth: 0.7))
                .padding(.horizontal, DS.Space.page)
                .padding(.top, 6)
                .padding(.bottom, 24)
            }
        }
        .dsSheetChrome([.medium, .large])
        .sheet(isPresented: $showProxy) {
            CoreProxySettingsSheet()
        }
        .sheet(isPresented: $showCompanion) {
            CompanionPairingSheet()
        }
        .accessibilityIdentifier("screen.platformSettings")
    }

    private func row(icon: String, title: String, subtitle: String,
                     action: @escaping () -> Void) -> some View {
        Button {
            DS.tick()
            action()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.stv(16, weight: .semibold))
                    .foregroundStyle(STVTheme.accent)
                    .frame(width: 40, height: 40)
                    .background(STVTheme.accentSoft,
                                in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.stv(15, weight: .semibold)).foregroundStyle(STVTheme.text)
                    Text(subtitle).font(.stv(12)).foregroundStyle(STVTheme.tertiary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.stv(12, weight: .semibold)).foregroundStyle(STVTheme.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
