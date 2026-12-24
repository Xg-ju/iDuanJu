import SwiftUI

/// 发现页的搜索状态：搜索框画在「发现」页顶部（切换平台按钮右侧），
/// 具体平台的内容页只负责按这个状态取数，所以换平台不会丢输入法焦点。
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

/// 单个平台的内容页：频道 chip + 网格 + 平台内搜索，列表项进现有详情页与播放器。
struct PlatformHomeView: View {
    let platform: DiscoverPlatform
    @ObservedObject private var search: PlatformSearchModel
    private let showsOwnSearch: Bool
    private let reloadToken: Int

    @State private var categories: [SiteCategory] = []
    @State private var selected: SiteCategory?
    @State private var items: [HGSeries] = []
    @State private var page = 0
    @State private var hasMore = false
    @State private var loading = false
    @State private var error: Error?
    @State private var didBootstrap = false
    /// Bumped on every reload; stale responses never overwrite a newer channel/search.
    @State private var generation = 0
    @State private var signedIn = false
    @State private var showLogin = false
    @State private var showMe = false

    init(platform: DiscoverPlatform,
         search: PlatformSearchModel = PlatformSearchModel(),
         showsOwnSearch: Bool = true,
         reloadToken: Int = 0) {
        self.platform = platform
        self._search = ObservedObject(wrappedValue: search)
        self.showsOwnSearch = showsOwnSearch
        self.reloadToken = reloadToken
    }

    private var provider: SiteProvider? { Sites.provider(platform.source) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if showsOwnSearch {
                    HStack(spacing: 8) {
                        searchField
                        Spacer(minLength: 0)
                        if platform.supportsCookieLogin && !signedIn && MyDouyinCoreBuiltin.isLinked {
                            Button {
                                showLogin = true
                            } label: {
                                Text("登录")
                                    .dsFont(14, .semibold, relativeTo: .subheadline)
                                    .foregroundStyle(STVTheme.accent)
                                    .padding(.horizontal, 14)
                                    .frame(height: DS.Metric.menuHeight)
                                    .background(STVTheme.accentSoft, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 8)
                    .padding(.trailing, 16)
                }
                chipBar
                content
            }
            .padding(.bottom, 120)
        }
        .scrollIndicators(.hidden)
        .background(STVTheme.bg.ignoresSafeArea())
        .sheet(isPresented: $showLogin) {
            CoreLoginSheet(platform: platform)
                .onDisappear {
                    Task {
                        await refreshAuth()
                        reload()
                    }
                }
        }
        .task {
            guard !didBootstrap else { return }
            didBootstrap = true
            await bootstrap()
        }
        .onChange(of: search.term) { _ in reload() }
        .onChange(of: reloadToken) { _ in reload() }
        .refreshable { reload() }
        .accessibilityIdentifier("screen.platform")
    }

    // MARK: Header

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
                    reload()
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(STVTheme.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: DS.Metric.menuHeight)
        .background(STVTheme.glass, in: Capsule())
        .overlay(Capsule().stroke(STVTheme.glassBorder, lineWidth: 0.7))
        .padding(.leading, 16)
        .searchBarWidth()
    }

    private var chipBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(categories, id: \.id) { category in
                    let active = search.term == nil && (selected?.id ?? categories.first?.id) == category.id
                    Button {
                        selected = category
                        search.term = nil
                        reload()
                    } label: {
                        // 高度随字号自适应，放大字号不再裁字 / 撑破胶囊。
                        AdaptiveChip(active: active) {
                            Text(category.title)
                                .font(.stv(14, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? STVTheme.accent : STVTheme.text)
                        }
                    }
                    .buttonStyle(.plain)
                }
                if platform.supportsCookieLogin && MyDouyinCoreBuiltin.isLinked {
                    Button {
                        DS.tick()
                        showMe = true
                    } label: {
                        AdaptiveChip {
                            Text("我的")
                                .font(.stv(14, weight: .regular))
                                .foregroundStyle(STVTheme.text)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("platform.me")
                }
            }
            .padding(.horizontal, 16)
        }
        .sheet(isPresented: $showMe) {
            PlatformMeSheet(platform: platform, signedIn: signedIn) {
                showMe = false
                showLogin = true
            }
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if let error, items.isEmpty {
            ErrorStateView(error: error) { reload() }
                .padding(.top, 40)
        } else if items.isEmpty && loading {
            DSSpinner(tint: STVTheme.accent)
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
        } else if items.isEmpty {
            DSEmptyState(
                search.term == nil ? "这个频道还没有内容" : "没搜到相关结果",
                systemImage: "film.stack",
                message: "换一个频道或关键词；已登录的账号能拿到更多内容。"
            )
            .padding(.top, 40)
        } else {
            NumberedGrid(items: items, numbered: false, hasMore: hasMore, loading: loading) { loadMore() }
                .padding(.top, 4)
        }
    }

    // MARK: Loading

    private func bootstrap() async {
        if let provider {
            categories = provider.categories
            selected = categories.first
            if MyDouyinCoreBuiltin.isLinked, (try? await MyDouyinCoreRuntime.shared.info()) != nil,
               let channels = try? await CoreModeClient.shared.channels(platform.mode) {
                // 视频平台只留能铺成网格的频道；书和笔记平台把内核给的频道全留下（书架 / 榜单 / 分区）。
                let visible = platform.kind == .video
                    ? channels.filter { ["short_feed", "grid", "shelves"].contains($0.kind ?? "grid") }
                    : channels
                if !visible.isEmpty {
                    CoreChannelCache.shared.store(platform.mode, channels: visible)
                    categories = visible.map { SiteCategory(id: $0.id, title: $0.title, path: $0.id) }
                    selected = categories.first
                }
            }
        }
        await refreshAuth()
        reload()
    }

    private func refreshAuth() async {
        guard MyDouyinCoreBuiltin.isLinked,
              (try? await MyDouyinCoreRuntime.shared.info()) != nil,
              let state = try? await CoreModeClient.shared.authState(platform.mode),
              let value = state.signedIn else { return }
        signedIn = value
    }

    private func reload() {
        generation += 1
        page = 0
        hasMore = true
        items = []
        error = nil
        loading = false
        fetch(next: 1, generation: generation)
    }

    private func loadMore() {
        guard hasMore, !loading else { return }
        fetch(next: page + 1, generation: generation)
    }

    private func fetch(next: Int, generation gen: Int) {
        guard let provider else {
            error = ProviderError.unsupported(platform.name)
            return
        }
        loading = true
        let category = selected ?? provider.categories.first ?? SiteCategory(id: "home", title: "精选", path: "home")
        let term = search.term
        Task {
            do {
                let result: HGPage
                if let term {
                    result = try await provider.search(term, page: next)
                } else {
                    result = try await provider.list(category, page: next)
                }
                await MainActor.run {
                    guard gen == generation else { return }
                    page = next
                    items = next == 1 ? result.items : items + result.items
                    hasMore = result.hasMore && !result.items.isEmpty
                    loading = false
                    error = nil
                }
            } catch {
                await MainActor.run {
                    guard gen == generation, !error.isStaleAccount else {
                        if gen == generation { loading = false }
                        return
                    }
                    self.error = error
                    hasMore = false
                    loading = false
                }
            }
        }
    }
}


/// 频道末尾的「我的」：显示该平台在本机的登录状态，并提供登录 / 重新登录入口。
struct PlatformMeSheet: View {
    let platform: DiscoverPlatform
    let signedIn: Bool
    var onLogin: () -> Void
    @Environment(\.dismiss) private var dismiss
    /// 高度按内容收（与各模式账号页同一规格），不再固定 340 留空白。
    @State private var contentHeight: CGFloat = ContentSizedSheet.initialHeight

    var body: some View {
        AppModalContainer(
            title: "我的",
            cancelTitle: nil,
            confirmTitle: "完成",
            onConfirm: { dismiss() }
        ) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: platform.symbol)
                        .font(.stv(20, weight: .semibold))
                        .foregroundStyle(STVTheme.accentOnPrimary)
                        .frame(width: 44, height: 44)
                        .background(STVTheme.accentPrimary, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(platform.name).font(.stv(16, weight: .semibold))
                            .foregroundStyle(STVTheme.textPrimary)
                        HStack(spacing: 4) {
                            Circle().fill(signedIn ? STVTheme.success : STVTheme.textTertiary)
                                .frame(width: 6, height: 6)
                            Text(signedIn ? "已登录" : "未登录")
                                .font(.stv(12)).foregroundStyle(STVTheme.textSecondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
                .dsCard(DS.Radius.lg)

                Button {
                    onLogin()
                } label: {
                    Text(signedIn ? "重新登录" : "登录\(platform.name)")
                        .font(.stv(15, weight: .semibold))
                        .foregroundStyle(STVTheme.accentOnPrimary)
                        .frame(maxWidth: .infinity).frame(height: DS.Metric.pillButtonHeight)
                        .background(STVTheme.accentPrimary, in: Capsule())
                }
                .buttonStyle(.plain)

                Text("登录信息只保存在本机，并会随 .idjbackup 一起备份。")
                    .font(.stv(11)).foregroundStyle(STVTheme.textTertiary)
            }
            .padding(16)
            // chrome = AppModalContainer 标题栏 52 + 分隔线 + 底部留白 28 + 外边距 16。
            .contentSizedSheetHeight($contentHeight, chrome: 97)
        }
        .presentationDetents([.height(contentHeight), .large])
        .presentationDragIndicator(.hidden)
    }
}
