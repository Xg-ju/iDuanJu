import SwiftUI

// MARK: - 片库汇聚（阶段 D）
//
// 各平台的收藏 / 历史汇到一页：本机片库（短剧/影视插件收藏与观看历史）、
// 抖音收藏/喜欢/历史、红果追剧、B站收藏/历史、聚合直播关注、喜马拉雅订阅/收听历史，
// 以及本机音乐收藏/最近播放、小说书架/阅读进度、漫画收藏/历史。
// 数据全部来自现有店与内核频道；某平台未登录/失败只在该分区显形，不影响其他分区。

enum UnifiedLibraryTab: String, CaseIterable, Hashable {
    case favorites
    case history
    var title: String { self == .favorites ? "收藏" : "历史" }
}

/// 内核平台分区状态（抖音/红果/B站/直播/喜马拉雅）。
struct UnifiedCoreSection: Identifiable {
    let key: String
    let title: String
    let platform: StageDPlatform
    var detail: String? = nil
    let tab: UnifiedLibraryTab
    /// 点开方式：抖音全屏流 / 详情页 / 直播间 / 喜马拉雅专辑。
    enum OpenKind { case douyin, series(DramaSource), liveRoom, ximalaya }
    let openKind: OpenKind
    var cards: [CoreMediaCard] = []
    var failure: StageDSourceFailure? = nil
    var loading = true
    var id: String { key }
}

@MainActor
final class UnifiedLibraryModel: ObservableObject {
    @Published private(set) var sections: [UnifiedCoreSection] = []
    private var generation = 0
    private var started = false

    func startIfNeeded() {
        guard !started else { return }
        started = true
        Task { await load() }
    }

    func refresh() async { await load() }

    func sections(for tab: UnifiedLibraryTab) -> [UnifiedCoreSection] {
        sections.filter { $0.tab == tab }
    }

    private struct Spec {
        var key: String
        var title: String
        var platform: StageDPlatform
        var detail: String? = nil
        var tab: UnifiedLibraryTab
        var openKind: UnifiedCoreSection.OpenKind
        var mode: String
        var channel: String
        var filter: String = ""
        var photos: Bool = false
        /// 非空时只取标题含关键词的 shelves（B站/喜马拉雅「我的」货架）。
        var shelfKeywords: [String] = []
        var loginMode: String? = nil
    }

    private static let specs: [Spec] = [
        Spec(key: "douyinCollect", title: "抖音收藏", platform: .douyin, tab: .favorites,
             openKind: .douyin, mode: "douyin", channel: "mine", filter: "tab=collect",
             photos: true, loginMode: "douyin"),
        Spec(key: "douyinLikes", title: "抖音喜欢", platform: .douyin, tab: .favorites,
             openKind: .douyin, mode: "douyin", channel: "mine", filter: "tab=likes",
             photos: true, loginMode: "douyin"),
        Spec(key: "hongguoTrack", title: "红果追剧", platform: .hongguo, tab: .favorites,
             openKind: .series(.hongguo), mode: "hongguo", channel: "track"),
        Spec(key: "biliFav", title: "B站收藏", platform: .filmTV, detail: "哔哩哔哩",
             tab: .favorites, openKind: .series(.bili), mode: "bili", channel: "mine",
             shelfKeywords: ["收藏"], loginMode: "bili"),
        Spec(key: "liveFollow", title: "直播关注", platform: .live, tab: .favorites,
             openKind: .liveRoom, mode: "live", channel: "all"),
        Spec(key: "ximalayaSub", title: "喜马拉雅订阅", platform: .music, detail: "喜马拉雅",
             tab: .favorites, openKind: .ximalaya, mode: "ximalaya", channel: "mine",
             shelfKeywords: ["订阅", "收藏"], loginMode: "ximalaya"),
        Spec(key: "douyinHistory", title: "抖音历史", platform: .douyin, tab: .history,
             openKind: .douyin, mode: "douyin", channel: "history",
             photos: true, loginMode: "douyin"),
        Spec(key: "biliHistory", title: "B站历史", platform: .filmTV, detail: "哔哩哔哩",
             tab: .history, openKind: .series(.bili), mode: "bili", channel: "mine",
             shelfKeywords: ["历史", "观看"], loginMode: "bili"),
        Spec(key: "ximalayaHistory", title: "喜马拉雅收听历史", platform: .music, detail: "喜马拉雅",
             tab: .history, openKind: .ximalaya, mode: "ximalaya", channel: "mine",
             shelfKeywords: ["历史", "收听"], loginMode: "ximalaya")
    ]

    private func load() async {
        generation += 1
        let gen = generation
        // 先铺骨架分区，逐路回来逐路填，不等最慢的一路。
        sections = Self.specs.map {
            UnifiedCoreSection(key: $0.key, title: $0.title, platform: $0.platform,
                               detail: $0.detail, tab: $0.tab, openKind: $0.openKind)
        }
        await withTaskGroup(of: (String, [CoreMediaCard], StageDSourceFailure?).self) { group in
            for spec in Self.specs {
                group.addTask { await Self.fetch(spec) }
            }
            for await (key, cards, failure) in group {
                guard gen == generation else { group.cancelAll(); return }
                if let index = sections.firstIndex(where: { $0.key == key }) {
                    sections[index].cards = cards
                    sections[index].failure = failure
                    sections[index].loading = false
                }
            }
        }
    }

    private static func fetch(_ spec: Spec) async -> (String, [CoreMediaCard], StageDSourceFailure?) {
        guard StageDCoreFeed.kernelLinked else {
            return (spec.key, [], StageDSourceFailure(
                sourceKey: spec.key, sourceLabel: spec.title,
                message: StageDErrorText.kernelUnavailable))
        }
        do {
            let page = try await StageDTimeout.run(seconds: 20) {
                try await CoreModeClient.shared.feed(
                    spec.mode, channel: spec.channel, cursor: "",
                    filter: spec.filter, photos: spec.photos)
            }
            var cards: [CoreMediaCard]
            if spec.shelfKeywords.isEmpty {
                cards = StageDCoreFeed.cards(from: page)
            } else {
                cards = StageDCoreFeed.shelfCards(from: page, titleContains: spec.shelfKeywords)
                // 货架没命中但 items 有内容时不猜语义：保持空分区并在 UI 说明可能需登录。
            }
            cards = cards.filter { StageDCardKind.of($0) != .user }
            return (spec.key, Array(cards.prefix(30)), nil)
        } catch {
            let described = StageDErrorText.describe(error)
            return (spec.key, [], StageDSourceFailure(
                sourceKey: spec.key, sourceLabel: spec.title,
                message: described.message, needLogin: described.needLogin))
        }
    }
}

struct UnifiedLibraryView: View {
    var initialTab: UnifiedLibraryTab = .favorites
    /// 侧栏「片库」根入口形态：无返回栏（侧栏已标明），收藏/历史分段即顶行；
    /// push 形态保留 dsNavigation 返回栏。
    var isRootTab = false
    @StateObject private var model = UnifiedLibraryModel()
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var musicStore = MusicStore.shared
    @ObservedObject private var novelStore = NovelStore.shared
    @ObservedObject private var mangaStore = MangaStore.shared
    @State private var tab: UnifiedLibraryTab
    @State private var expanded: Set<String> = []
    @State private var douyinRequest: DouyinPlayerRequest?
    @State private var liveRoomCard: CoreMediaCard?
    @State private var albumCard: CoreMediaCard?
    @State private var readingBook: NovelBook?
    @State private var loginPlatform: DiscoverPlatform?
    @Environment(\.layoutMetrics) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(initialTab: UnifiedLibraryTab = .favorites, isRootTab: Bool = false) {
        self.initialTab = initialTab
        self.isRootTab = isRootTab
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        VStack(spacing: 0) {
            SegmentedTabs(
                items: UnifiedLibraryTab.allCases,
                selection: $tab,
                label: { $0.title },
                idPrefix: "library.tab"
            )
            .padding(.horizontal, DS.Space.page)
            .padding(.top, DS.Space.pageTop)
            .padding(.bottom, DS.Space.sm)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if tab == .favorites {
                        localFavoritesSection
                    } else {
                        localHistorySection
                    }
                    ForEach(model.sections(for: tab)) { section in
                        coreSection(section)
                    }
                    if tab == .favorites {
                        musicSection(tracks: musicStore.favorites, title: "音乐收藏",
                                     emptyNote: "在音乐里收藏的歌会出现在这里")
                        novelShelfSection
                        mangaFavoritesSection
                    } else {
                        musicSection(tracks: musicStore.recents, title: "音乐最近播放",
                                     emptyNote: "听过的歌会出现在这里", deletableRecent: true)
                        novelProgressSection
                        mangaHistorySection
                    }
                }
                .padding(.top, 4)
                .padding(.bottom, DS.Space.pageBottom)
            }
            .scrollIndicators(.hidden)
            .refreshable {
                await PluginAccountManager.shared.syncAllLoggedIn(force: true)
                await model.refresh()
            }
        }
        .modifier(LibraryChrome(isRootTab: isRootTab))
        .task {
            model.startIfNeeded()
            await PluginAccountManager.shared.syncAllLoggedIn(force: false)
        }
        .fullScreenCover(item: $douyinRequest) { request in
            DouyinPlayerSheet(request: request)
        }
        .fullScreenCover(item: $liveRoomCard) { card in
            LiveHubRoomView(card: card) { liveRoomCard = nil }
        }
        .sheet(item: $albumCard) { card in
            XimalayaAlbumView(card: card)
                .dsSheetChrome([.fraction(0.8), .large])
        }
        .fullScreenCover(item: $readingBook) { book in
            NovelReaderView(book: novelStore.book(book.id) ?? book)
        }
        .sheet(item: $loginPlatform) { platform in
            CoreLoginSheet(platform: platform)
                .onDisappear { Task { await model.refresh() } }
        }
        .accessibilityIdentifier("screen.unifiedLibrary")
    }

    // MARK: 本机片库（短剧/影视插件收藏与观看历史）

    private var localFavoritesSection: some View {
        let favorites = library.favorites
        return sectionShell(
            key: "localFavorites", title: "本机收藏", platform: .local,
            detail: "短剧 · 影视", count: favorites.count,
            manageRoute: .favorites, manageTitle: "管理"
        ) {
            if favorites.isEmpty {
                emptyNote("在详情页或播放页点 ♥ 收藏的剧会出现在这里")
            } else {
                posterGrid(items: shown(favorites, key: "localFavorites")) { series in
                    NavigationLink(value: Route.series(series)) {
                        StageDPosterCard(
                            title: series.title, cover: series.cover,
                            platform: platform(for: series), detail: series.source.label,
                            meta: Fmt.meta(series),
                            subtitle: series.author ?? series.subtitle ?? "")
                    }
                    .buttonStyle(PressScale(scale: 0.97))
                }
            }
        }
    }

    private var localHistorySection: some View {
        let history = library.continueWatching
        return sectionShell(
            key: "localHistory", title: "观看历史", platform: .local,
            detail: "短剧 · 影视", count: history.count,
            manageRoute: .history, manageTitle: "全部"
        ) {
            if history.isEmpty {
                emptyNote("看过的剧会出现在这里，可继续观看")
            } else {
                posterGrid(items: shown(history, key: "localHistory")) { progress in
                    NavigationLink(value: Route.series(progress.series)) {
                        StageDPosterCard(
                            title: progress.series.title, cover: progress.series.cover,
                            platform: platform(for: progress.series),
                            detail: progress.series.source.label,
                            meta: Fmt.resume(progress),
                            subtitle: progress.series.author ?? "")
                    }
                    .buttonStyle(PressScale(scale: 0.97))
                }
            }
        }
    }

    private func platform(for series: HGSeries) -> StageDPlatform {
        switch series.source {
        case .hongguo: return .hongguo
        case .douyin: return .douyin
        case .live: return .live
        default:
            if let pid = series.source.pluginID,
               PluginStore.snapshot(pid)?.manifest.type == .shortdrama {
                return .shortDrama
            }
            if series.source.isLivePlugin { return .live }
            return .filmTV
        }
    }

    // MARK: 内核平台分区

    @ViewBuilder
    private func coreSection(_ section: UnifiedCoreSection) -> some View {
        sectionShell(
            key: section.key, title: section.title, platform: section.platform,
            detail: section.detail, count: section.cards.count
        ) {
            if section.loading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在拉取\(section.title)…")
                        .dsFont(12, relativeTo: .caption)
                        .foregroundStyle(STVTheme.tertiary)
                }
            } else if let failure = section.failure {
                StageDFailureRow(
                    failure: failure,
                    onRetry: { Task { await model.refresh() } },
                    onLogin: { openLogin(for: section) }
                )
            } else if section.cards.isEmpty {
                emptyNote(emptyNoteText(section))
            } else if case .liveRoom = section.openKind {
                LazyVGrid(columns: layout.wideGridItems(spacing: DS.Space.s10), spacing: 16) {
                    ForEach(shown(section.cards, key: section.key), id: \.id) { card in
                        Button {
                            DS.tick()
                            liveRoomCard = card
                        } label: {
                            StageDWideCard(
                                title: card.title ?? card.author ?? "直播间",
                                cover: CoreModeProvider.coverURL(card.cover) ?? "",
                                platform: .live, detail: card.livePlatformLabel,
                                meta: card.isRoomOnline ? "直播中" : "未开播",
                                subtitle: card.author ?? "",
                                liveNow: card.isRoomOnline)
                        }
                        .buttonStyle(PressScale(scale: 0.97))
                    }
                }
            } else {
                posterGrid(items: shown(section.cards, key: section.key)) { card in
                    coreCell(section: section, card: card)
                }
            }
        }
    }

    private func emptyNoteText(_ section: UnifiedCoreSection) -> String {
        switch section.key {
        case "douyinCollect", "douyinLikes", "douyinHistory":
            return "登录抖音后，这里的\(section.title)会出现；没登录或还没有内容时为空"
        case "hongguoTrack":
            return "在红果里追的剧会出现在这里"
        case "biliFav", "biliHistory":
            return "登录 B站后，\(section.title)会出现在这里"
        case "liveFollow":
            return "在聚合直播里关注的主播会出现在这里"
        case "ximalayaSub", "ximalayaHistory":
            return "登录喜马拉雅后，\(section.title)会出现在这里"
        default:
            return "还没有内容"
        }
    }

    @ViewBuilder
    private func coreCell(section: UnifiedCoreSection, card: CoreMediaCard) -> some View {
        let poster = StageDPosterCard(
            title: card.title?.isEmpty == false ? card.title! : "未命名",
            cover: CoreModeProvider.coverURL(card.cover) ?? "",
            platform: section.platform,
            detail: section.detail,
            meta: card.modeCoverBadge ?? DouyinCount.text(card.likeCount).map { "♥ \($0)" } ?? "",
            subtitle: card.modeMetaLine
        )
        switch section.openKind {
        case .douyin:
            Button {
                DS.tick()
                douyinRequest = DouyinPlayerRequest(
                    items: section.cards.filter { StageDCardKind.of($0) == .content },
                    startID: card.id,
                    title: section.title
                )
            } label: { poster }
                .buttonStyle(PressScale(scale: 0.97))
        case .series(let source):
            NavigationLink(value: Route.series(card.hgSeries(source: source))) { poster }
                .buttonStyle(PressScale(scale: 0.97))
        case .ximalaya:
            Button {
                DS.tick()
                albumCard = card
            } label: { poster }
                .buttonStyle(PressScale(scale: 0.97))
        case .liveRoom:
            poster
        }
    }

    private func openLogin(for section: UnifiedCoreSection) {
        let mode: String?
        switch section.key {
        case "douyinCollect", "douyinLikes", "douyinHistory": mode = "douyin"
        case "biliFav", "biliHistory": mode = "bili"
        case "ximalayaSub", "ximalayaHistory": mode = "ximalaya"
        case "hongguoTrack": mode = "hongguo"
        default: mode = nil
        }
        if let mode { loginPlatform = DiscoverPlatform.find(mode) }
    }

    // MARK: 本机音乐 / 小说 / 漫画

    private func musicSection(tracks: [MusicTrack], title: String, emptyNote note: String, deletableRecent: Bool = false) -> some View {
        sectionShell(key: "music-\(title)", title: title, platform: .music,
                     count: tracks.count, preview: 6) {
            if tracks.isEmpty {
                emptyNote(note)
            } else {
                VStack(spacing: 0) {
                    let list = shown(tracks, key: "music-\(title)", preview: 6)
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, track in
                        Button {
                            DS.tick()
                            MusicPlayerEngine.shared.play(track: track, in: tracks)
                        } label: {
                            HStack(spacing: 12) {
                                CoverView(url: track.coverURL, corner: DS.Radius.sm,
                                          maxPixelSize: CoverPixels.thumb)
                                    .dsPosterFrame(DS.Poster.Square.denseRow)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(track.title)
                                            .dsFont(15, .semibold, relativeTo: .subheadline)
                                            .foregroundStyle(STVTheme.text)
                                            .lineLimit(1)
                                        StageDPlatformBadge(platform: .music,
                                                            detail: track.sourceDisplayLabel)
                                    }
                                    Text([track.artist, track.album].filter { !$0.isEmpty }
                                        .joined(separator: " · "))
                                        .dsFont(12, relativeTo: .caption)
                                        .foregroundStyle(STVTheme.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Text(track.formattedDuration)
                                    .dsFont(12, relativeTo: .caption)
                                    .foregroundStyle(STVTheme.tertiary)
                                Image(systemName: "play.circle.fill")
                                    .font(.stv(20))
                                    .foregroundStyle(STVTheme.accent)
                            }
                            .padding(.horizontal, DS.Space.page)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(DSRowPress())
                        .contextMenu {
                            if deletableRecent {
                                Button("从最近播放删除", systemImage: "trash", role: .destructive) {
                                    musicStore.removeRecent(track)
                                }
                            }
                        }
                        if index < list.count - 1 { Hairline().padding(.leading, 72) }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                .dsCard(DS.Radius.lg)
            }
        }
    }

    private var novelShelfSection: some View {
        let books = novelStore.shelf
        return sectionShell(key: "novelShelf", title: "小说书架", platform: .novel,
                            count: books.count, preview: 6) {
            if books.isEmpty {
                emptyNote("加入书架的小说会出现在这里")
            } else {
                novelRows(books: shown(books, key: "novelShelf", preview: 6))
            }
        }
    }

    private var novelProgressSection: some View {
        let books = novelStore.shelf
            .filter { novelStore.progress[$0.id] != nil }
            .sorted {
                (novelStore.progress[$0.id]?.updatedAt ?? .distantPast)
                    > (novelStore.progress[$1.id]?.updatedAt ?? .distantPast)
            }
        return sectionShell(key: "novelProgress", title: "小说阅读进度", platform: .novel,
                            count: books.count, preview: 6) {
            if books.isEmpty {
                emptyNote("读过的小说会出现在这里，可继续阅读")
            } else {
                novelRows(books: shown(books, key: "novelProgress", preview: 6))
            }
        }
    }

    private func novelRows(books: [NovelBook]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(books.enumerated()), id: \.element.id) { index, book in
                Button {
                    DS.tick()
                    readingBook = book
                } label: {
                    HStack(spacing: 12) {
                        CoverView(url: book.coverURL ?? "", corner: DS.Radius.sm,
                                  maxPixelSize: CoverPixels.thumb)
                            .dsPosterFrame(DS.Poster.thumb)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(book.title)
                                    .dsFont(15, .semibold, relativeTo: .subheadline)
                                    .foregroundStyle(STVTheme.text)
                                    .lineLimit(1)
                                StageDPlatformBadge(platform: .novel)
                            }
                            Text(novelSubtitle(book))
                                .dsFont(12, relativeTo: .caption)
                                .foregroundStyle(STVTheme.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.stv(11, weight: .bold))
                            .foregroundStyle(STVTheme.tertiary)
                    }
                    .padding(.horizontal, DS.Space.page)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(DSRowPress())
                if index < books.count - 1 { Hairline().padding(.leading, 72) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .dsCard(DS.Radius.lg)
    }

    private func novelSubtitle(_ book: NovelBook) -> String {
        var parts: [String] = []
        if let author = book.author, !author.isEmpty { parts.append(author) }
        if let progress = novelStore.progress[book.id] {
            parts.append("读到第 \(progress.chapter + 1) 章")
        } else if !book.chapters.isEmpty {
            parts.append("共 \(book.chapters.count) 章")
        }
        return parts.joined(separator: " · ")
    }

    private var mangaFavoritesSection: some View {
        let favorites = mangaStore.favorites
            .filter { !$0.source.isAdult || SourceGate.shared.showAdultManga }
        return sectionShell(key: "mangaFavorites", title: "漫画收藏", platform: .manga,
                            count: favorites.count, manageRoute: .mangaLibrary,
                            manageTitle: "书架") {
            if favorites.isEmpty {
                emptyNote("收藏的漫画会出现在这里")
            } else {
                posterGrid(items: shown(favorites, key: "mangaFavorites")) { item in
                    NavigationLink(value: Route.manga(item)) {
                        StageDPosterCard(
                            title: item.title, cover: item.cover, platform: .manga,
                            subtitle: item.author)
                    }
                    .buttonStyle(PressScale(scale: 0.97))
                }
            }
        }
    }

    private var mangaHistorySection: some View {
        let recent = mangaStore.recent
            .filter { !$0.item.source.isAdult || SourceGate.shared.showAdultManga }
        return sectionShell(key: "mangaHistory", title: "漫画阅读历史", platform: .manga,
                            count: recent.count, manageRoute: .mangaLibrary,
                            manageTitle: "书架") {
            if recent.isEmpty {
                emptyNote("看过的漫画会出现在这里")
            } else {
                posterGrid(items: shown(recent, key: "mangaHistory")) { progress in
                    NavigationLink(value: Route.manga(progress.item)) {
                        StageDPosterCard(
                            title: progress.item.title, cover: progress.item.cover,
                            platform: .manga,
                            meta: progress.pageCount > 0
                                ? "第 \(progress.page + 1)/\(progress.pageCount) 页" : "",
                            subtitle: progress.chapterTitle)
                    }
                    .buttonStyle(PressScale(scale: 0.97))
                }
            }
        }
    }

    // MARK: 分区外壳

    private func shown<T>(_ items: [T], key: String, preview: Int? = nil) -> [T] {
        // 海报网格预览至少两整行（列数随标准海报宽变化，平板不再只露 9 张碎行）。
        let count = preview ?? max(9, layout.posterCols * 2)
        return expanded.contains(key) ? items : Array(items.prefix(count))
    }

    @ViewBuilder
    private func sectionShell<Content: View>(
        key: String,
        title: String,
        platform: StageDPlatform,
        detail: String? = nil,
        count: Int,
        preview: Int = 9,
        manageRoute: Route? = nil,
        manageTitle: String = "全部",
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                DSSectionHeader(title: title, note: count > 0 ? "\(count)" : nil, inset: 0)
                StageDPlatformBadge(platform: platform, detail: detail)
                Spacer(minLength: 0)
                if count > preview {
                    Button(expanded.contains(key) ? "收起" : "展开全部") {
                        DS.tick()
                        withAnimation(DS.motion(DS.select, reduce: reduceMotion)) {
                            if expanded.contains(key) { expanded.remove(key) }
                            else { expanded.insert(key) }
                        }
                    }
                    .font(.stv(13, weight: .semibold))
                    .foregroundStyle(STVTheme.accent)
                    .buttonStyle(.plain)
                }
                if let manageRoute {
                    NavigationLink(value: manageRoute) {
                        MoreLabel(title: manageTitle)
                    }
                    .buttonStyle(.plain)
                }
            }
            .lineLimit(1)
            content()
        }
        .padding(.horizontal, layout.pagePadding)
        .accessibilityIdentifier("library.section.\(key)")
    }

    private func posterGrid<T, Cell: View>(
        items: [T],
        @ViewBuilder cell: @escaping (T) -> Cell
    ) -> some View {
        LazyVGrid(columns: layout.posterGridItems(spacing: DS.Space.s10), spacing: 16) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                cell(item)
            }
        }
    }

    private func emptyNote(_ text: String) -> some View {
        Text(text)
            .dsFont(12, relativeTo: .caption)
            .foregroundStyle(STVTheme.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
    }
}

/// 片库 chrome：push 形态带返回栏；侧栏根形态只留分段顶行 + 页面边距。
private struct LibraryChrome: ViewModifier {
    let isRootTab: Bool
    @ViewBuilder
    func body(content: Content) -> some View {
        if isRootTab {
            content
                .background(STVTheme.bg.ignoresSafeArea())
                .toolbar(.hidden, for: .navigationBar)
        } else {
            content.dsNavigation("片库")
        }
    }
}
