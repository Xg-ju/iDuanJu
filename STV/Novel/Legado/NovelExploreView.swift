import SwiftUI

/// Unified STVTheme novel rankings: compact source header, 2-tier horizontal board/category tabs (no cramped rail),
/// 0-card Top 3 visual podium + full-width open hairline list.
struct NovelExploreView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("novel.rank.source") private var sourceID = ""
    @State private var categories: [LegadoClient.ExploreCategory] = []
    @State private var group = ""
    @State private var categoryID = ""
    @State private var items: [ExploreItem] = []
    @State private var page = 1
    @State private var pluginNextOffset: String? = nil
    @State private var pluginSessionID: String? = nil
    @State private var hasMore = true
    /// 整页重复自动续拉计数（上限 3，与 CursorPager 同语义；本页是
    /// page+offset/session 混合分页，不硬套 cursor 状态机）。
    @State private var duplicatePages = 0
    @State private var busy = false
    @State private var error: String?
    @State private var managing = false
    @State private var choosingSource = false
    @State private var generation = UUID()
    @State private var controlHeight: CGFloat = 0
    @State private var adoptingID: String?
    /// 计算属性：`let` 在视图初始化时冻结当时强调色，换色后本页不跟随。
    private var accent: Color { STVTheme.accent }
    @ObservedObject private var sourceStore = LegadoSourceStore.shared
    @ObservedObject private var pluginStore = PluginStore.shared
    @ObservedObject private var novelStore = NovelStore.shared
    @ObservedObject private var accounts = PluginAccountManager.shared

    private enum ExploreSource: Identifiable {
        case plugin(InstalledPlugin)
        case legado(LegadoSource)

        var id: String {
            switch self {
            case .plugin(let p): return PluginNovelSource.key(p.id)
            case .legado(let s): return s.id
            }
        }
        var name: String {
            switch self {
            case .plugin(let p): return p.manifest.name
            case .legado(let s): return s.bookSourceName
            }
        }
        var note: String? {
            switch self {
            case .plugin: return "插件书源"
            case .legado(let s): return s.bookSourceGroup
            }
        }
        var pluginID: String? {
            if case .plugin(let p) = self { return p.id }
            return nil
        }
    }

    private struct ExploreItem: Hashable, Identifiable {
        enum Kind: Hashable {
            case legado(LegadoSearchItem)
            case plugin(pluginID: String, item: PluginNovelItem)
        }
        let kind: Kind

        var id: String {
            switch kind {
            case .legado(let it): return "legado|" + it.id
            case .plugin(let pid, let it): return "plugin|\(pid)|\(it.id)"
            }
        }
        var name: String {
            switch kind {
            case .legado(let it): return it.name
            case .plugin(_, let it): return it.title
            }
        }
        var author: String {
            switch kind {
            case .legado(let it): return it.author
            case .plugin(_, let it): return it.author
            }
        }
        var cover: String {
            switch kind {
            case .legado(let it): return it.cover
            case .plugin(_, let it): return it.cover
            }
        }
        var tagsText: String {
            switch kind {
            case .legado(let it): return it.kind
            case .plugin(_, let it): return it.tags.joined(separator: "·")
            }
        }
        var intro: String {
            switch kind {
            case .legado(let it): return it.intro
            case .plugin(_, let it): return it.desc
            }
        }
        var latest: String {
            switch kind {
            case .legado(let it): return it.latest
            case .plugin(_, let it):
                return [it.status, it.latestChapter].filter { !$0.isEmpty }.joined(separator: " · ")
            }
        }
    }

    private var legadoSources: [LegadoSource] {
        sourceStore.sources.filter { $0.isOn && $0.supported && ($0.isRSS || !($0.exploreUrl ?? "").isEmpty) }
    }
    private var sources: [ExploreSource] {
        PluginStore.novelPlugins().map(ExploreSource.plugin) + legadoSources.map(ExploreSource.legado)
    }
    private var activeSource: ExploreSource? { sources.first(where: { $0.id == sourceID }) }
    private var activePluginID: String? { activeSource?.pluginID }
    private var cloudRows: [PluginNovelShelfItem] {
        guard let pid = activePluginID else { return [] }
        return novelStore.cloudShelfRows(pluginID: pid)
    }
    private var syncNote: String? {
        guard let pid = activePluginID, let n = accounts.lastSyncNote[pid], !n.isEmpty else { return nil }
        return n
    }
    private var groups: [String] { categories.reduce(into: [String]()) { if !$0.contains($1.group) { $0.append($1.group) } } }
    private var groupCategories: [LegadoClient.ExploreCategory] { categories.filter { $0.group == group && !$0.isControl } }
    private var currentSourceName: String { activeSource?.name ?? "选择书源" }

    @State private var searching = false
    private let podiumCols = Array(repeating: GridItem(.flexible(), spacing: 11, alignment: .top), count: 3)

    var body: some View {
        let sources = self.sources
        NavigationStack {
            Group {
                if sources.isEmpty {
                    ScrollView {
                        DSEmptyState("先添加书源或插件", systemImage: "books.vertical", message: "排行榜支持小说插件与「阅读」书源提供的分类与榜单。", actionTitle: "管理书源") { managing = true }
                            .padding(.top, 80)
                    }
                } else {
                    results
                }
            }
            .liquidTopBar { header(sources) }
            .dsAmbient(cool: true)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: ExploreItem.self) { item in
                Group {
                    switch item.kind {
                    case .legado(let legado): NovelWebDetailView(items: [legado])
                    case .plugin(let pid, let novel): PluginNovelDetailView(pluginID: pid, item: novel)
                    }
                }
                .pushedPageGround()
            }
            .fullScreenCover(isPresented: $managing) { NovelSourcesView() }
            .fullScreenCover(isPresented: $searching) { NovelSearchView() }
            .sheet(isPresented: $choosingSource) { sourceSheet }
            .task(id: sources.map(\.id)) { if !sources.contains(where: { $0.id == sourceID }) { sourceID = sources.first?.id ?? "" } }
            .task(id: sourceID) {
                await refreshCategories()
                if let pid = activePluginID {
                    await PluginAccountManager.shared.syncNovelShelf(pid)
                }
            }
            .tint(accent)
        }
    }

    /// Floating header: glass actions, board / category tabs, the source's own filters.
    private func header(_ sources: [ExploreSource]) -> some View {
        VStack(spacing: 0) {
            LiquidGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    DSBackButton { dismiss() }
                    Text("排行榜").dsFont(20, .bold, relativeTo: .title3).foregroundStyle(STVTheme.text).lineLimit(1).minimumScaleFactor(0.8)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 4)
                    if !sources.isEmpty {
                        Button { choosingSource = true } label: {
                            CapsuleLabel(title: currentSourceName, trailingIcon: "chevron.down")
                        }
                        .buttonStyle(GlassPress())
                        .accessibilityIdentifier("novel.rank.source")
                    }
                    RoundIconButton(systemName: "magnifyingglass", size: 44) { searching = true }
                        .accessibilityLabel("搜书")
                        .accessibilityIdentifier("novel.rank.search")
                }
            }
            .padding(.horizontal, DS.Space.page)
            .padding(.top, 2).padding(.bottom, 6)
            if !sources.isEmpty {
                if groups.count > 1 {
                    groupBar.padding(.top, 4)
                    if !groupCategories.isEmpty { categoryChipsBar.padding(.top, 6) }
                } else if !groupCategories.isEmpty {
                    singleGroupCategoryTabs.padding(.top, 4)
                }
                if categories.contains(where: { $0.group == group && $0.isControl }) { sourceControls.padding(.top, 4) }
            }
        }
        .padding(.bottom, 6)
    }

    private var groupBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            UnderlineTabs(items: groups, selection: Binding(get: { group }, set: { title in
                guard title != group, !busy else { return }
                group = title
                categoryID = categories.first { $0.group == title && !$0.isControl && !$0.url.isEmpty }?.id ?? ""
                Task { await resetAndLoad() }
            }), label: { $0 }, small: true, idPrefix: "novel.rank.group")
            .padding(.horizontal, DS.Space.page)
        }
        .compatScrollBounceBasedOnSize(axes: .horizontal)
        .mask(FadeMask())
    }

    private var categoryChipsBar: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(groupCategories) { cat in
                        let on = cat.id == categoryID
                        Button { DS.tick(); withAnimation(DS.select) { select(cat) } } label: { Text(cat.title) }
                            .buttonStyle(ToneChipStyle(on: on, small: true))
                            .disabled(busy)
                            .id(cat.id)
                            .accessibilityIdentifier("novel.rank.category.\(cat.title)")
                            .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .padding(.leading, 16).padding(.trailing, 24)
                .padding(.vertical, 4)
            }
            .compatScrollBounceBasedOnSize(axes: .horizontal)
            .mask(FadeMask())
            .compatOnChange(of: categoryID) { id in withAnimation(DS.select) { proxy.scrollTo(id, anchor: .center) } }
        }
    }

    private var singleGroupCategoryTabs: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .lastTextBaseline, spacing: 22) {
                    ForEach(groupCategories) { cat in
                        let on = cat.id == categoryID
                        Button { withAnimation(DS.select) { select(cat) } } label: {
                            UnderlineTabLabel(title: cat.title, on: on, small: true)
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)
                        .id(cat.id)
                        .accessibilityIdentifier("novel.rank.category.\(cat.title)")
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .frame(height: 34)
                .padding(.horizontal, DS.Space.page)
            }
            .compatScrollBounceBasedOnSize(axes: .horizontal)
            .mask(FadeMask())
            .compatOnChange(of: categoryID) { id in withAnimation(DS.select) { proxy.scrollTo(id, anchor: .center) } }
        }
    }

    private var results: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let syncNote {
                    HStack(spacing: 6) {
                        Image(systemName: syncNote.contains("未生效") || syncNote.contains("未同步") ? "exclamationmark.icloud" : "checkmark.icloud")
                            .font(.stv(12, weight: .semibold))
                            .foregroundStyle(syncNote.contains("未生效") || syncNote.contains("未同步") ? STVTheme.accentWarm : STVTheme.accent)
                        Text(syncNote).font(.stv(DS.FontSize.footnote)).foregroundStyle(STVTheme.secondary).lineLimit(2)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, DS.Space.page).padding(.top, 6).padding(.bottom, 6)
                }
                if let pid = activePluginID, !cloudRows.isEmpty {
                    cloudShelfSection(pluginID: pid)
                }
                if items.count >= 3 {
                    podiumView(Array(items.prefix(3)))
                    Hairline().padding(.horizontal, DS.Space.page)
                    ForEach(Array(items.dropFirst(3).enumerated()), id: \.element.id) { offset, item in
                        let index = offset + 3
                        NavigationLink(value: item) { bookRow(item, rank: index + 1) }
                            .buttonStyle(PressScale(scale: 0.985))
                            .overlay(alignment: .top) {
                                if offset > 0 { Hairline().padding(.leading, 52).padding(.trailing, 16) }
                            }
                            .accessibilityIdentifier("novel.rank.book.\(index)")
                            .onAppear { if index == items.count - 1, hasMore, !busy, error == nil { Task { await load(generation) } } }
                    }
                } else {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        NavigationLink(value: item) { bookRow(item, rank: index + 1) }
                            .buttonStyle(PressScale(scale: 0.985))
                            .overlay(alignment: .top) {
                                if index > 0 { Hairline().padding(.leading, 52).padding(.trailing, 16) }
                            }
                            .accessibilityIdentifier("novel.rank.book.\(index)")
                            .onAppear { if index == items.count - 1, hasMore, !busy, error == nil { Task { await load(generation) } } }
                    }
                }

                if busy { DSLoading() }
                else if let error {
                    VStack(alignment: .leading, spacing: DS.Space.s10) {
                        Label(items.isEmpty ? "排行榜加载失败" : "加载更多失败", systemImage: "wifi.exclamationmark").font(.stv(14, weight: .semibold)).foregroundStyle(STVTheme.text)
                        Text(error).font(.stv(12)).foregroundStyle(STVTheme.secondary).textSelection(.enabled)
                        HStack(spacing: 8) {
                            Button { Task { await retry() } } label: { MiniButtonLabel(title: "重试") }
                            Button { choosingSource = true } label: { MiniButtonLabel(title: "换个书源") }
                        }
                        .buttonStyle(PressScale())
                    }.padding(16)
                } else if items.isEmpty {
                    Text(categoryID.isEmpty ? "选择上方分类，或切换其他书源" : "书源没有返回书籍，请尝试其他分类")
                        .font(.stv(13)).foregroundStyle(STVTheme.secondary)
                        .frame(maxWidth: .infinity).padding(32)
                } else if !hasMore {
                    Text("没有更多了").font(.stv(12)).foregroundStyle(STVTheme.tertiary).frame(maxWidth: .infinity).padding(20)
                }
            }
            .padding(.bottom, DS.Space.pageBottom)
        }
        .id(categoryID)
        .transition(.opacity)
    }

    private func podiumView(_ topThree: [ExploreItem]) -> some View {
        LazyVGrid(columns: podiumCols, spacing: 12) {
            ForEach(Array(topThree.enumerated()), id: \.element.id) { index, item in
                let firstTag = item.tagsText.components(separatedBy: CharacterSet(charactersIn: "·/,，|"))
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .first { !$0.isEmpty } ?? ""
                let sub = [item.author, firstTag].filter { !$0.isEmpty }.joined(separator: " · ")
                NavigationLink(value: item) {
                    VStack(alignment: .leading, spacing: 0) {
                        WebCover(url: item.cover, title: item.name, author: item.author, corner: DS.Radius.sm, rank: index + 1)
                            .aspectRatio(DS.Poster.Book.aspect, contentMode: .fit)
                        Text(item.name)
                            .font(.stv(DS.FontSize.chip, weight: .bold))
                            .foregroundStyle(STVTheme.text)
                            .lineLimit(1)
                            .padding(.top, 7)
                        if !sub.isEmpty {
                            Text(sub)
                                .font(.stv(DS.FontSize.footnote))
                                .foregroundStyle(STVTheme.secondary)
                                .lineLimit(1)
                                .padding(.top, 2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScale(scale: 0.97))
                .accessibilityIdentifier("novel.rank.book.\(index)")
                .onAppear { if index == items.count - 1, hasMore, !busy, error == nil { Task { await load(generation) } } }
            }
        }
        .padding(.horizontal, DS.Space.page)
        .padding(.top, 6)
        .padding(.bottom, 14)
    }

    private func bookRow(_ item: ExploreItem, rank: Int) -> some View {
        let tags = Array(
            item.tagsText.components(separatedBy: CharacterSet(charactersIn: "·/,，|"))
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .prefix(2)
        )
        let intro = item.intro.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        let meta = [item.author, item.latest].filter { !$0.isEmpty }.joined(separator: " · ")
        return HStack(spacing: 12) {
            Text("\(rank)")
                .font(.stv(20, weight: .heavy).italic())
                .foregroundStyle(STVTheme.rankColor(rank))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .frame(width: 24)
            WebCover(url: item.cover, title: item.name, author: item.author, corner: DS.Radius.sm)
                .dsPosterFrame(DS.Poster.Book.thumb)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text(item.name)
                        .font(.stv(15, weight: .bold))
                        .foregroundStyle(STVTheme.text)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if !tags.isEmpty {
                        HStack(spacing: 4) { ForEach(tags, id: \.self) { DSTag(text: $0) } }
                    }
                }
                if !intro.isEmpty {
                    Text(intro)
                        .font(.stv(12))
                        .foregroundStyle(STVTheme.secondary)
                        .lineLimit(1)
                        .padding(.top, 4)
                }
                if !meta.isEmpty {
                    Text(meta)
                        .font(.stv(DS.FontSize.footnote))
                        .foregroundStyle(STVTheme.tertiary)
                        .lineLimit(1)
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, DS.Space.page)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    private var sourceSheet: some View {
        let list = sources
        return AppModalContainer("切换榜单来源", subtitle: "共 \(list.count) 个书源") {
            DSOptionList(options: list.map(\.id), selected: sourceID, label: { id in list.first { $0.id == id }?.name ?? id },
                         note: { id in list.first { $0.id == id }?.note }) { id in
                sourceID = id
                choosingSource = false
            }
        }
        .dsSheetChrome()
    }

    private func cloudShelfSection(pluginID: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "icloud.and.arrow.down").font(.stv(12, weight: .semibold)).foregroundStyle(STVTheme.accent)
                Text("云端书架").font(.stv(DS.FontSize.chipSmall, weight: .semibold)).foregroundStyle(STVTheme.secondary)
                Text("\(cloudRows.count) 本待加入").font(.stv(11)).foregroundStyle(STVTheme.tertiary)
            }
            .padding(.horizontal, DS.Space.page)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(cloudRows, id: \.id) { row in
                        Button { Task { await adoptCloudRow(row, pluginID: pluginID) } } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                WebCover(url: row.cover, title: row.title, author: row.author, corner: DS.Radius.sm)
                                    .dsPosterFrame(DS.Poster.Book.small)
                                Text(row.title).font(.stv(12, weight: .semibold))
                                    .foregroundStyle(STVTheme.text).lineLimit(1).frame(width: DS.Poster.Book.small.width, alignment: .leading)
                                Text(row.chapterIndex != nil ? "第 \((row.chapterIndex ?? 0) + 1) 章" : "未开始")
                                    .font(.stv(11)).foregroundStyle(STVTheme.tertiary).frame(width: DS.Poster.Book.small.width, alignment: .leading)
                            }
                            .opacity(adoptingID == row.id ? 0.5 : 1)
                        }
                        .buttonStyle(PressScale(scale: 0.97))
                        .disabled(adoptingID != nil)
                    }
                }
                .padding(.horizontal, DS.Space.page)
            }
        }
        .padding(.top, 8).padding(.bottom, 12)
    }

    private func adoptCloudRow(_ row: PluginNovelShelfItem, pluginID: String) async {
        guard adoptingID == nil else { return }
        adoptingID = row.id
        error = nil
        defer { adoptingID = nil }
        do {
            let chapters = try await JSNovelProvider(pluginID: pluginID).allChapters(bookID: row.id)
            guard !chapters.isEmpty else { throw PluginError.runtime(code: "E_PARSE", message: "云端书籍没有返回目录") }
            let item = PluginNovelItem(id: row.id, title: row.title, author: row.author, cover: row.cover)
            let book = novelStore.addPluginBook(
                pluginID: pluginID, item: item, chapters: chapters,
                group: row.groupName, pinned: row.pinned, sortOrder: row.sortOrder
            )
            let targetIdx: Int? = {
                if let idx = row.chapterIndex, chapters.indices.contains(idx) { return idx }
                if let cid = row.chapterID { return chapters.firstIndex { $0.id == cid } }
                return nil
            }()
            if let idx = targetIdx, idx > 0 {
                novelStore.record(book, chapter: idx, offset: 0)
            }
            PluginAccountManager.shared.syncNovelShelfItemAsync(pluginID: pluginID, bookID: row.id, inShelf: true, groupID: row.groupID)
        } catch {
            self.error = userMessage(error)
        }
    }

    private var sourceControls: some View {
        ScrollView(.vertical) {
            ExploreControlsLayout(spacing: 6) {
                ForEach(categories.filter { $0.group == group && $0.isControl }) { c in
                    Group {
                        if c.type == "text" {
                            ExploreTextControl(category: c, enabled: !busy) { performControl(c, value: $0) }
                        } else if c.type == "select" {
                            Menu { ForEach(c.chars, id: \.self) { value in Button(value) { performControl(c, value: value) } } } label: {
                                ControlChip(title: (c.displayTitle.isEmpty ? c.title : c.displayTitle) + "：" + c.value + " ▾")
                            }
                        } else {
                            let on = (c.type == "toggle" ? c.value : "").contains("●") || c.title.hasPrefix("●")
                            Button { DS.tick(); performControl(c) } label: { ControlChip(title: (c.type == "toggle" ? c.value : "") + (c.displayTitle.isEmpty ? c.title : c.displayTitle), on: on) }
                                .buttonStyle(PressScale())
                        }
                    }
                    .disabled(busy)
                    .layoutValue(key: ExploreBasisKey.self, value: c.flexBasis)
                    .layoutValue(key: ExploreGrowKey.self, value: c.flexGrow)
                    .layoutValue(key: ExploreWrapKey.self, value: c.wrapBefore)
                    .accessibilityIdentifier("novel.rank.filter." + c.title)
                }
            }
            .compatOnSize { controlHeight = $0.height }
            .padding(.horizontal, DS.Space.page)
        }
        .frame(height: min(240, controlHeight))
        .accessibilityIdentifier("novel.rank.controls")
        .compatScrollBounceBasedOnSize()
    }

    private func select(_ category: LegadoClient.ExploreCategory) {
        guard !busy else { return }
        if category.isControl { performControl(category) }
        else { categoryID = category.id; Task { await resetAndLoad() } }
    }
    private func performControl(_ category: LegadoClient.ExploreCategory, value: String? = nil) {
        guard !busy, case .legado(let source) = activeSource else { return }
        let previous = categories.first { $0.id == categoryID }
        generation = UUID(); let token = generation
        items = []; page = 1; pluginNextOffset = nil; pluginSessionID = nil; hasMore = false; error = nil; busy = true
        Task {
            do {
                try await LegadoClient.run { try LegadoClient.exploreAction(source, category: category, value: value) }
                guard token == generation, sourceID == source.id, !Task.isCancelled else { return }
                await refreshCategories(previous: previous)
            } catch { if token == generation { self.error = userMessage(error); busy = false } }
        }
    }
    private func refreshCategories(previous: LegadoClient.ExploreCategory? = nil) async {
        generation = UUID(); categories = []; categoryID = ""; items = []; pluginNextOffset = nil; pluginSessionID = nil; error = nil
        guard let source = activeSource else { return }
        let token = generation; busy = true
        do {
            switch source {
            case .plugin(let plugin):
                let home = try await JSNovelProvider(pluginID: plugin.id).home()
                guard token == generation, !Task.isCancelled else { return }
                let result = home.categories.map { cat in
                    LegadoClient.ExploreCategory(title: cat.name, url: cat.id, group: cat.group ?? "榜单")
                }
                categories = result
                if !result.contains(where: { $0.group == group }) { group = result.first?.group ?? "" }
                busy = false
                let chosen = LegadoClient.refreshedCategory(previous, in: result, group: group)
                categoryID = chosen?.id ?? ""
                if let chosen { group = chosen.group }
                if !home.items.isEmpty {
                    items = home.items.map { ExploreItem(kind: .plugin(pluginID: plugin.id, item: $0)) }
                    hasMore = false
                    return
                }
                if result.isEmpty { error = "插件书源没有提供分类或榜单" }
                await resetAndLoad()
            case .legado(let legado):
                let result = try await LegadoClient.run { try LegadoClient.exploreCategories(legado) }
                guard token == generation, !Task.isCancelled else { return }
                categories = result
                if !result.contains(where: { $0.group == group }) { group = result.first?.group ?? "" }
                busy = false
                let chosen = LegadoClient.refreshedCategory(previous, in: result, group: group)
                categoryID = chosen?.id ?? ""
                if let chosen { group = chosen.group }
                if result.isEmpty { error = "书源没有可用的发现配置" }
                await resetAndLoad()
            }
        } catch { if token == generation { self.error = userMessage(error); busy = false } }
    }
    private func resetAndLoad() async {
        guard !categoryID.isEmpty else { items = []; hasMore = false; busy = false; return }
        generation = UUID(); items = []; page = 1; pluginNextOffset = nil; pluginSessionID = nil; hasMore = true; busy = false; error = nil; duplicatePages = 0
        await load(generation)
    }
    /// 错误区重试（收敛批6 修假重试）：分类没拉到就重拉分类，首屏没书就
    /// 整页重拉，分页失败才续拉当前页——此前一律 load()，前两种情况
    /// guard 直接 return，点重试毫无反应。
    private func retry() async {
        guard !busy else { return }
        if categories.isEmpty || categoryID.isEmpty {
            await refreshCategories()
        } else if items.isEmpty {
            await resetAndLoad()
        } else {
            error = nil
            await load(generation)
        }
    }

    private func load(_ token: UUID) async {
        guard token == generation, !busy, hasMore, let source = activeSource,
              let category = categories.first(where: { $0.id == categoryID }), !category.url.isEmpty else { return }
        busy = true; error = nil
        defer { if token == generation { busy = false } }
        while token == generation, hasMore {
            let requestedPage = page
            do {
                switch source {
                case .plugin(let plugin):
                    let res = try await JSNovelProvider(pluginID: plugin.id).category(
                        id: category.url, page: requestedPage, offset: pluginNextOffset, sessionID: pluginSessionID
                    )
                    guard token == generation, !Task.isCancelled else { return }
                    var seen = Set(items.map(\.id))
                    let fresh = res.items.map { ExploreItem(kind: .plugin(pluginID: plugin.id, item: $0)) }.filter { seen.insert($0.id).inserted }
                    items += fresh
                    pluginNextOffset = res.nextOffset
                    if let sid = res.sessionID { pluginSessionID = sid }
                    page += 1
                    if fresh.isEmpty, res.hasMore {
                        duplicatePages += 1
                        if duplicatePages > 3 {
                            error = "加载更多失败：书源一直返回重复内容"
                            return
                        }
                        continue
                    }
                    duplicatePages = 0
                    hasMore = res.hasMore && !fresh.isEmpty
                    return
                case .legado(let legado):
                    let result = try await LegadoClient.run { try LegadoClient.explore(legado, category: category, page: requestedPage) }
                    guard token == generation, !Task.isCancelled else { return }
                    var seen = Set(items.map(\.id))
                    let fresh = result.map { ExploreItem(kind: .legado($0)) }.filter { seen.insert($0.id).inserted }
                    items += fresh
                    page += 1
                    if fresh.isEmpty, !result.isEmpty {
                        duplicatePages += 1
                        if duplicatePages > 3 {
                            error = "加载更多失败：书源一直返回重复内容"
                            return
                        }
                        continue
                    }
                    duplicatePages = 0
                    hasMore = !fresh.isEmpty
                    return
                }
            } catch {
                if token == generation { self.error = userMessage(error) }
                return
            }
        }
    }
}

private struct ExploreBasisKey: LayoutValueKey { static let defaultValue: Double = -1 }
private struct ExploreGrowKey: LayoutValueKey { static let defaultValue: Double = 0 }
private struct ExploreWrapKey: LayoutValueKey { static let defaultValue = false }

/// Generic source flex widths/wrapping; not tied to any site's labels or URL formats.
private struct ExploreControlsLayout: Layout {
    var spacing: CGFloat = 6
    private func rows(_ subviews: Subviews, _ width: CGFloat) -> [[(Int, CGFloat)]] {
        var rows: [[(Int, CGFloat)]] = []; var row: [(Int, CGFloat)] = []; var used: CGFloat = 0
        for (i, v) in subviews.enumerated() {
            let basis = v[ExploreBasisKey.self]
            let w = min(width, basis > 0 ? width * min(1, basis) : v.sizeThatFits(.unspecified).width)
            if !row.isEmpty && (v[ExploreWrapKey.self] || used + spacing + w > width) { rows.append(row); row = []; used = 0 }
            row.append((i, w)); used += w + (row.count > 1 ? spacing : 0)
        }
        if !row.isEmpty { rows.append(row) }
        return rows.map { row in
            let extra = max(0, width - row.reduce(0) { $0 + $1.1 } - CGFloat(max(0, row.count - 1)) * spacing)
            let grow = row.reduce(0) { $0 + max(0, subviews[$1.0][ExploreGrowKey.self]) }
            return row.map { (i, w) in (i, w + (grow > 0 ? extra * max(0, subviews[i][ExploreGrowKey.self]) / grow : 0)) }
        }
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        let rows = rows(subviews, width)
        let height = rows.reduce(CGFloat.zero) { height, row in height + (row.map { subviews[$0.0].sizeThatFits(.init(width: $0.1, height: nil)).height }.max() ?? 0) } + CGFloat(max(0, rows.count - 1)) * spacing
        return CGSize(width: width, height: height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews, bounds.width) {
            var x = bounds.minX
            let height = row.map { subviews[$0.0].sizeThatFits(.init(width: $0.1, height: nil)).height }.max() ?? 0
            for (i, width) in row { subviews[i].place(at: CGPoint(x: x, y: y), proposal: .init(width: width, height: height)); x += width + spacing }
            y += height + spacing
        }
    }
}

/// Full-cell chip: source filters are laid out by flex basis, so the chip fills the width it is given.
/// 规格与 ToneChipStyle 统一（h32 / chip 字号 / accentSoft+accentLine 选中态），
/// 仅保留满宽填充——ToneChipStyle 是 ButtonStyle，Menu label 场景用不了，故保留此 View 壳。
private struct ControlChip: View {
    let title: String
    var on = false
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Text(title).font(.stv(DS.FontSize.chip, weight: on ? .bold : .medium)).lineLimit(1).minimumScaleFactor(0.8)
            .foregroundStyle(on ? STVTheme.accent : STVTheme.secondary)
            .padding(.horizontal, DS.Space.page).frame(minHeight: DS.Metric.chipHeight).frame(maxWidth: .infinity)
            .background(Capsule().fill(on ? STVTheme.accentSoft : STVTheme.glass))
            .overlay(Capsule().strokeBorder(on ? STVTheme.accentLine : STVTheme.hairline, lineWidth: on ? 1.0 : 0.8))
            .contentShape(Capsule())
            .opacity(enabled ? 1 : 0.5)
    }
}

private struct ExploreTextControl: View {
    let category: LegadoClient.ExploreCategory
    let enabled: Bool
    let onValue: (String) -> Void
    @State private var text: String
    @State private var pending: Task<Void, Never>?
    init(category: LegadoClient.ExploreCategory, enabled: Bool, onValue: @escaping (String) -> Void) {
        self.category = category; self.enabled = enabled; self.onValue = onValue; _text = State(initialValue: category.value)
    }
    var body: some View {
        DSTextField(category.displayTitle.isEmpty ? category.title : category.displayTitle, text: $text)
            .frame(minWidth: 160).disabled(!enabled)
            .compatOnChange(of: text) { value in
                pending?.cancel()
                guard value != category.value else { return }
                pending = Task { do { try await Task.sleep(for: .milliseconds(450)); onValue(value) } catch {} }
            }
            .compatOnChange(of: enabled) { value in
                pending?.cancel()
                if value && text != category.value { pending = Task { do { try await Task.sleep(for: .milliseconds(450)); onValue(text) } catch {} } }
            }
            .compatOnChange(of: category.value) { value in text = value }
            .onDisappear { pending?.cancel() }
    }
}
