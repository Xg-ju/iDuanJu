import SwiftUI
import AVFoundation

// MARK: - Detail（详情 + 目录 + 只读书评 + 加入书架）

struct PluginNovelDetailView: View {
    let pluginID: String
    let item: PluginNovelItem

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = NovelStore.shared
    @State private var detail: PluginNovelItem
    @State private var intro = ""
    @State private var supportsAudio = false
    @State private var chapters: [PluginNovelChapter] = []
    @State private var loading = true
    @State private var error: String?
    @State private var reading: NovelBook?
    @State private var showToc = false
    @State private var introOpen = false
    @State private var showReviews = false
    @State private var listeningBook: NovelBook?
    @State private var confirmRemoveShelf = false

    init(pluginID: String, item: PluginNovelItem) {
        self.pluginID = pluginID
        self.item = item
        _detail = State(initialValue: item)
    }

    private var provider: JSNovelProvider { JSNovelProvider(pluginID: pluginID) }
    private var supportsListen: Bool { supportsAudio && provider.supports("audioPlay") && !chapters.isEmpty }
    private var onShelf: NovelBook? { store.webBook(source: PluginNovelSource.key(pluginID), url: item.id) }
    private var pluginName: String { PluginStore.snapshot(pluginID)?.manifest.name ?? "插件" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                head
                if loading {
                    DSLoading()
                } else if let error {
                    VStack(alignment: .leading, spacing: DS.Space.s10) {
                        Label("目录加载失败", systemImage: "exclamationmark.triangle").dsFont(14, .semibold)
                        Text(error).font(.stv(12)).foregroundStyle(STVTheme.secondary).textSelection(.enabled)
                        Button { Task { await load() } } label: { MiniButtonLabel(title: "重试") }
                            .buttonStyle(PressScale())
                    }
                    .padding(.horizontal, DS.Space.page)
                } else {
                    if !intro.isEmpty { introBlock }
                    actions
                    tocBlock
                    if provider.supports("reviews") { reviewsEntry }
                }
            }
            .padding(.bottom, 88)
        }
        .dsAmbient(cool: true)
        .toolbar(.hidden, for: .navigationBar)
        .overlay(alignment: .topLeading) { DSBackButton { dismiss() }.padding(.leading, 12).padding(.top, 6) }
        .overlay(alignment: .bottom) { if !loading && error == nil { bottomBar } }
        .fullScreenCover(item: $reading) { b in NovelReaderView(book: store.book(b.id) ?? b) }
        .sheet(isPresented: $showToc) { tocSheet }
        .sheet(isPresented: $showReviews) { ReviewsSheet(pluginID: pluginID, bookID: item.id, bookTitle: detail.title) }
        .fullScreenCover(item: $listeningBook) { shelf in
            let saved = store.progress[shelf.id]
            let startIdx = saved?.chapter ?? 0
            let startPos = saved?.audioPositionSec ?? 0
            PluginNovelAudioView(
                pluginID: pluginID,
                book: detail,
                chapters: chapters,
                startIndex: startIdx,
                shelfBook: store.book(shelf.id) ?? shelf,
                startPositionSec: startPos
            )
        }
        .dsConfirm("移出书架？", isPresented: $confirmRemoveShelf,
                   message: "会同时删除阅读进度和本机保存的文件。", confirm: "移出书架") {
            if let book = onShelf { store.remove(book) }
        }
        .task { await load() }
    }

    private var head: some View {
        HStack(alignment: .top, spacing: DS.Space.s14) {
            WebCover(url: detail.cover, title: detail.title, author: detail.author, corner: DS.Radius.md)
                .dsPosterFrame(DS.Poster.Book.standard)
            VStack(alignment: .leading, spacing: 7) {
                Text(detail.title).dsFont(20, .heavy, relativeTo: .title3).foregroundStyle(STVTheme.text).lineLimit(2)
                if !detail.author.isEmpty {
                    Text(detail.author).font(.stv(13)).foregroundStyle(STVTheme.secondary).lineLimit(1)
                }
                let meta = [detail.status, detail.wordCount.isEmpty ? "" : "\(detail.wordCount) 字",
                            detail.chapterCount.map { "\($0) 章" } ?? "", detail.score.isEmpty ? "" : "评分 \(detail.score)"]
                    .filter { !$0.isEmpty }
                if !meta.isEmpty {
                    Text(meta.joined(separator: " · ")).font(.stv(12)).foregroundStyle(STVTheme.tertiary)
                }
                if !detail.tags.isEmpty {
                    HStack(spacing: 6) { ForEach(detail.tags.prefix(3), id: \.self) { DSTag(text: $0) } }
                }
                HStack(spacing: 6) {
                    DSTag(text: pluginName)
                    if supportsAudio { DSTag(text: "听书") }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Space.page)
        .padding(.top, 56)
    }

    private var hasProgress: Bool {
        guard let book = onShelf, let p = store.progress[book.id] else { return false }
        return p.chapter > 0 || p.offset > 0
    }
    private var readLabel: String {
        if onShelf == nil { return "加入并阅读" }
        return hasProgress ? "继续阅读" : "开始阅读"
    }

    private var introBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("简介").dsFont(15, .semibold)
            Text(intro).font(.stv(13)).foregroundStyle(STVTheme.secondary)
                .lineLimit(introOpen ? nil : 6)
                .fixedSize(horizontal: false, vertical: true)
            if intro.count > 160 {
                Button { withAnimation(DS.panel) { introOpen.toggle() } } label: {
                    Text(introOpen ? "收起" : "展开全部")
                        .font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.accent)
                        .contentShape(Rectangle().inset(by: -8))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("novel.plugin.introToggle")
            }
        }
        .padding(.horizontal, DS.Space.page)
    }

    private var actions: some View {
        HStack(spacing: DS.Space.s10) {
            Button {
                DS.tick()
                Task { await addAndRead() }
            } label: {
                Text(readLabel)
                    .font(.stv(15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 46)
                    .background(Capsule().fill(STVTheme.accent))
            }
            .buttonStyle(PressScale(scale: 0.98))
            .disabled(loading || chapters.isEmpty)
            .accessibilityIdentifier("novel.plugin.add")

            if supportsListen {
                Button {
                    DS.tick()
                    addAndListen()
                } label: { MiniButtonLabel(title: "听书") }
                    .buttonStyle(PressScale())
                    .disabled(loading || chapters.isEmpty)
                    .accessibilityIdentifier("novel.plugin.listen")
            }
            // 目录只留下方目录区、书评只留下方书评行，操作区不再重复。
        }
        .padding(.horizontal, DS.Space.page)
    }

    private var tocBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("目录").dsFont(15, .bold)
                Text("\(chapters.count) 章").font(.stv(12)).foregroundStyle(STVTheme.tertiary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DS.Space.page).padding(.top, 6).padding(.bottom, 6)
            ForEach(Array(chapters.prefix(30).enumerated()), id: \.element.id) { index, c in
                Button { Task { await read(chapter: index) } } label: {
                    HStack(spacing: 8) {
                        Text(c.title).font(.stv(14)).foregroundStyle(STVTheme.text).lineLimit(1)
                        if c.isVip { DSTag(text: "VIP") }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, DS.Space.page).frame(height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScale(scale: 0.99))
                .overlay(alignment: .top) { if index > 0 { Hairline().padding(.leading, 16) } }
            }
            if chapters.count > 30 {
                Button { showToc = true } label: { Text("查看全部 \(chapters.count) 章").font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.accent) }
                    .buttonStyle(PressScale())
                    .accessibilityIdentifier("novel.plugin.toc")
                    .padding(.horizontal, DS.Space.page).padding(.top, 8)
            }
        }
    }

    private var reviewsEntry: some View {
        Button { showReviews = true } label: {
            HStack {
                Label("书评（只读）", systemImage: "text.bubble")
                    .font(.stv(13)).foregroundStyle(STVTheme.secondary)
                Spacer()
                Image(systemName: "chevron.right").font(.stv(11, weight: .semibold)).foregroundStyle(STVTheme.tertiary)
            }
            .padding(.horizontal, DS.Space.page).frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale(scale: 0.99))
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            // 加入书架 toggle（收敛批6）：加入只入架不强制打开，移出要确认。
            Button {
                if onShelf != nil {
                    confirmRemoveShelf = true
                } else if !chapters.isEmpty {
                    _ = store.addPluginBook(pluginID: pluginID, item: detail, chapters: chapters)
                    PluginAccountManager.shared.syncNovelShelfItemAsync(pluginID: pluginID, bookID: detail.id, inShelf: true)
                }
            } label: {
                Label(onShelf == nil ? "加入书架" : "移出书架",
                      systemImage: onShelf == nil ? "bookmark" : "bookmark.fill")
                    .font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.accent)
            }
            .buttonStyle(.plain)
            Text(onShelf == nil ? "还没有加入书架" : "已在书架 · \(chapters.count) 章")
                .font(.stv(12)).foregroundStyle(STVTheme.secondary)
            Spacer()
            Button { Task { await addAndRead() } } label: { MiniButtonLabel(title: readLabel) }
                .buttonStyle(PressScale())
        }
        .padding(.horizontal, DS.Space.page)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private var tocSheet: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(chapters.enumerated()), id: \.element.id) { index, c in
                        Button {
                            showToc = false
                            Task { await read(chapter: index) }
                        } label: {
                            HStack(spacing: 8) {
                                Text(c.title).font(.stv(14)).foregroundStyle(STVTheme.text).lineLimit(1)
                                if c.isVip { DSTag(text: "VIP") }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, DS.Space.page).frame(height: 46)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressScale(scale: 0.99))
                        if index < chapters.count - 1 { Hairline().padding(.leading, 16) }
                    }
                }
            }
            .dsAmbient(cool: true)
            .navigationTitle("目录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("关闭") { showToc = false } } }
        }
    }

    // MARK: actions

    private func load() async {
        loading = true
        error = nil
        do {
            let d = try await provider.detail(id: item.id)
            var merged = item
            merged.title = d.item.title.isEmpty ? item.title : d.item.title
            if !d.item.author.isEmpty { merged.author = d.item.author }
            if !d.item.cover.isEmpty { merged.cover = d.item.cover }
            if !d.item.status.isEmpty { merged.status = d.item.status }
            if !d.item.wordCount.isEmpty { merged.wordCount = d.item.wordCount }
            if let c = d.item.chapterCount { merged.chapterCount = c }
            merged.tags = d.item.tags
            detail = merged
            intro = d.desc
            supportsAudio = d.supportsAudio
            if d.inlineChapters.isEmpty {
                chapters = try await provider.allChapters(bookID: item.id)
            } else {
                chapters = d.inlineChapters
            }
        } catch {
            self.error = userMessage(error)
        }
        loading = false
    }

    private func addAndRead() async {
        guard !chapters.isEmpty else { return }
        let book = store.addPluginBook(pluginID: pluginID, item: detail, chapters: chapters)
        // Local intent wins: mirror the add to the site bookshelf when the plugin supports it.
        PluginAccountManager.shared.syncNovelShelfItemAsync(pluginID: pluginID, bookID: detail.id, inShelf: true)
        reading = store.book(book.id) ?? book
    }

    private func addAndListen() {
        guard !chapters.isEmpty else { return }
        let book = store.addPluginBook(pluginID: pluginID, item: detail, chapters: chapters)
        PluginAccountManager.shared.syncNovelShelfItemAsync(pluginID: pluginID, bookID: detail.id, inShelf: true)
        listeningBook = store.book(book.id) ?? book
    }

    private func read(chapter index: Int) async {
        guard chapters.indices.contains(index) else { return }
        let book = store.addPluginBook(pluginID: pluginID, item: detail, chapters: chapters)
        store.record(book, chapter: index, offset: 0)
        PluginAccountManager.shared.syncNovelShelfItemAsync(pluginID: pluginID, bookID: detail.id, inShelf: true)
        reading = store.book(book.id) ?? book
    }
}

// MARK: - 只读书评 / 段评

struct ReviewsSheet: View {
    let pluginID: String
    let bookID: String
    let bookTitle: String
    var chapterID: String? = nil
    var paraIndex: Int? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var items: [PluginNovelReview] = []
    /// cursor+page 混合分页：pager 管 cursor/去重/失败保留，page 仍按
    /// 已加载条数推导（插件协议语义，不改）。
    @State private var pager = CursorPager()
    private var hasMore: Bool { pager.hasMore }
    private var loading: Bool { pager.isLoadingFirst || pager.isLoadingMore }
    @State private var error: String?

    private var provider: JSNovelProvider { JSNovelProvider(pluginID: pluginID) }
    private var title: String { chapterID == nil ? "书评" : "段评" }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if loading && items.isEmpty { DSLoading() }
                    else if let error, items.isEmpty {
                        DSEmptyState.error(subject: title, message: error) {
                            Task { await load(reset: true) }
                        }
                    } else if items.isEmpty {
                        DSEmptyState.empty(subject: title, systemImage: "text.bubble")
                    } else {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, r in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    Text(r.author.isEmpty ? "匿名" : r.author)
                                        .font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.text)
                                    if let rating = r.rating { Text(String(format: "%.1f", rating)).font(.stv(12)).foregroundStyle(STVTheme.tertiary) }
                                    Spacer(minLength: 0)
                                    if r.createdAtMs > 0 {
                                        Text(Self.dateText(r.createdAtMs)).font(.stv(11)).foregroundStyle(STVTheme.tertiary)
                                    }
                                }
                                Text(r.content).font(.stv(DS.FontSize.chip)).foregroundStyle(STVTheme.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                if r.likes > 0 {
                                    Label("\(r.likes)", systemImage: "hand.thumbsup").font(.stv(11)).foregroundStyle(STVTheme.tertiary)
                                }
                            }
                            .padding(.horizontal, DS.Space.page).padding(.vertical, 12)
                            .onAppear { if index == items.count - 1, hasMore, !loading { Task { await load(reset: false) } } }
                            if index < items.count - 1 { Hairline().padding(.leading, 16) }
                        }
                        if let failure = pager.loadMoreFailure {
                            VStack(spacing: 8) {
                                Text("加载更多失败：\(failure)")
                                    .font(.stv(12)).foregroundStyle(STVTheme.secondary)
                                Button("重试") { Task { await load(reset: false) } }
                                    .font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.accent)
                                    .buttonStyle(.plain)
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 16)
                        } else if !hasMore && !items.isEmpty {
                            Text("没有更多了")
                                .font(.stv(12)).foregroundStyle(STVTheme.tertiary)
                                .frame(maxWidth: .infinity).padding(.vertical, 16)
                        }
                    }
                }
            }
            .dsAmbient(cool: true)
            .navigationTitle("\(bookTitle) · \(title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("关闭") { dismiss() } } }
            .task { await load(reset: true) }
        }
    }

    private static func dateText(_ ms: Int64) -> String {
        let f = DateFormatter()
        f.dateFormat = "MM-dd"
        return f.string(from: Date(timeIntervalSince1970: Double(ms) / 1000.0))
    }

    private func load(reset: Bool) async {
        let gen: Int
        if reset {
            error = nil
            gen = pager.reset()
        } else {
            let start = pager.loadMoreFailure != nil ? pager.beginRetryLoadMore() : pager.beginLoadMore()
            guard let start else { return }
            gen = start.generation
        }
        var replacing = reset
        while true {
            do {
                let cursor: String? = replacing && reset ? nil : (pager.cursor.isEmpty ? nil : pager.cursor)
                let page: PluginNovelReviewPage
                if let chapterID {
                    page = try await provider.paragraphComments(bookID: bookID, chapterID: chapterID, paraIndex: paraIndex ?? 0, cursor: cursor)
                } else {
                    page = try await provider.reviews(bookID: bookID, page: replacing && reset ? 1 : max(2, items.count / 20 + 1), cursor: cursor)
                }
                guard gen == pager.generation else { return }
                let outcome = pager.apply(ids: page.items.map(\.id), nextCursor: page.nextCursor,
                                          pageHasMore: page.hasMore && !page.items.isEmpty,
                                          generation: gen, replacing: replacing)
                switch outcome {
                case .stale: return
                case .continueLoading:
                    replacing = false; continue
                case .duplicateLimit: return
                case .applied(let fresh):
                    let freshSet = Set(fresh)
                    let freshItems = page.items.filter { freshSet.contains($0.id) }
                    items = replacing ? freshItems : items + freshItems
                    error = nil
                    return
                }
            } catch {
                _ = pager.fail(error, generation: gen, replacing: replacing)
                if replacing || items.isEmpty { self.error = userMessage(error) }
                return
            }
        }
    }
}

// MARK: - 插图（`idjimg://` 引用走插件媒体白名单）

/// 插件章节里的插图：与书源插图分开取，因为 `PluginMedia.load` 需要校验该插件的 `permissions.media`。
struct PluginNovelImageView: View {
    let ref: String
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
            } else if failed {
                HStack(spacing: 8) {
                    Image(systemName: "photo.badge.exclamationmark")
                    Text("插图加载失败").font(.stv(12))
                    Spacer()
                    Button("重试") { failed = false; Task { await load() } }
                        .font(.stv(12, weight: .semibold))
                }
                .foregroundStyle(STVTheme.secondary)
                .padding(14)
                .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous).fill(STVTheme.glass).frame(height: 180)
                    DSSpinner(size: 18, tint: STVTheme.accent)
                }
            }
        }
        .task(id: ref) { await load() }
    }

    private func load() async {
        guard image == nil else { return }
        do {
            let data = try await PluginMedia.load(ref)
            guard let img = UIImage(data: data) else { throw PluginError.runtime(code: "E_PARSE", message: "插图无法解码") }
            image = img
        } catch {
            failed = true
        }
    }
}

// MARK: - 听书（插件 `audioPlay`，有声书 / AI 音色）

/// 插件小说的听书播放器：按章向插件要音频地址（`audioPlay`），AVPlayer 串起"上一章/下一章"。
/// 与书源听书不同的只有取址路径；播放、进度条、后台播放仍由系统播放器负责。
struct PluginNovelAudioView: View {
    let pluginID: String
    let book: PluginNovelItem
    let chapters: [PluginNovelChapter]
    let startIndex: Int
    let shelfBook: NovelBook?
    let startPositionSec: Double

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var engine = NovelAudioEngine.shared

    init(
        pluginID: String,
        book: PluginNovelItem,
        chapters: [PluginNovelChapter],
        startIndex: Int,
        shelfBook: NovelBook? = nil,
        startPositionSec: Double = 0
    ) {
        self.pluginID = pluginID
        self.book = book
        self.chapters = chapters
        self.startIndex = startIndex
        self.shelfBook = shelfBook
        self.startPositionSec = startPositionSec
    }

    private var activeIndex: Int {
        if case let .plugin(pid, b, _, _) = engine.session, pid == pluginID, b.id == book.id {
            return engine.chapterIndex
        }
        return max(0, min(startIndex, max(0, chapters.count - 1)))
    }

    private var chapter: PluginNovelChapter? { chapters.indices.contains(activeIndex) ? chapters[activeIndex] : nil }

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Spacer(minLength: 12)
                WebCover(url: book.cover, title: book.title, author: book.author, corner: DS.Radius.lg)
                    .dsPosterFrame(DS.Poster.Book.large)
                Text(book.title).dsFont(20, .bold, relativeTo: .title3).foregroundStyle(STVTheme.text).lineLimit(1)
                Text(chapter?.title ?? "—").font(.stv(13)).foregroundStyle(STVTheme.secondary).lineLimit(1)
                if engine.isLoading {
                    DSSpinner(tint: STVTheme.accent)
                } else if let error = engine.error {
                    VStack(spacing: 8) {
                        Text(error).font(.stv(12)).foregroundStyle(STVTheme.accentWarm)
                            .multilineTextAlignment(.center).padding(.horizontal, DS.Space.xxl)
                        Button("重试") { engine.retry() }
                            .font(.stv(13, weight: .semibold))
                            .foregroundStyle(STVTheme.accent)
                    }
                } else {
                    PluginNovelAudioScrubber(engine: engine, clock: engine.clock)
                        .padding(.horizontal, DS.Space.xxxl)
                }
                HStack(spacing: 30) {
                    Button { engine.previousChapter() } label: { Image(systemName: "backward.end.fill").font(.stv(20)) }
                        .disabled(!engine.hasPrevious)
                    Button { engine.togglePlayPause() } label: {
                        Image(systemName: engine.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.stv(54))
                    }
                    .disabled(engine.isLoading)
                    Button { engine.nextChapter() } label: { Image(systemName: "forward.end.fill").font(.stv(20)) }
                        .disabled(!engine.hasNext)
                }
                .foregroundStyle(STVTheme.text)
                .padding(.top, 4)
                if engine.tones.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(engine.tones, id: \.id) { tone in
                                Button { engine.selectTone(tone.id) } label: { Text(tone.name) }
                                    .buttonStyle(ToneChipStyle(on: engine.toneID == tone.id, small: true))
                            }
                        }.padding(.horizontal, DS.Space.page)
                    }
                }
                Text("音频由插件提供，仅当前账号有权访问的章节可播放")
                    .font(.stv(11)).foregroundStyle(STVTheme.tertiary)
                Spacer(minLength: 12)
            }
            .frame(maxWidth: .infinity)
            .dsAmbient(cool: true)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("收起") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("停止") {
                        engine.stop()
                        dismiss()
                    }
                    .foregroundStyle(STVTheme.secondary)
                }
            }
            .navigationTitle("听书")
            .presentationDragIndicator(.hidden)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                engine.isFullViewVisible = true
                engine.miniBarDismissed = false
                engine.openPlugin(
                    pluginID: pluginID,
                    book: book,
                    chapters: chapters,
                    startIndex: startIndex,
                    shelfBook: shelfBook,
                    startPositionSec: startPositionSec
                )
            }
            .onDisappear {
                engine.isFullViewVisible = false
                engine.persistCurrentProgress(forceSync: true)
            }
        }
    }

    private static func formatTime(_ sec: Double) -> String {
        guard sec.isFinite && sec > 0 else { return "00:00" }
        let s = Int(sec.rounded())
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

private struct PluginNovelAudioScrubber: View {
    let engine: NovelAudioEngine
    @ObservedObject var clock: NovelAudioClock
    @State private var dragProgress: Double?

    private static func formatTime(_ sec: Double) -> String {
        guard sec.isFinite && sec > 0 else { return "00:00" }
        let s = Int(sec.rounded())
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    var body: some View {
        VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { min(max(0, dragProgress ?? clock.elapsed), max(1, clock.duration)) },
                    set: { dragProgress = $0 }
                ),
                in: 0...max(1, clock.duration),
                onEditingChanged: { editing in
                    engine.isScrubbing = editing
                    if !editing, let target = dragProgress {
                        engine.seek(to: target)
                        dragProgress = nil
                    }
                }
            )
            .tint(STVTheme.accent)
            .disabled(clock.duration <= 0)
            HStack {
                Text(Self.formatTime(dragProgress ?? clock.elapsed)).font(.stv(11).monospacedDigit()).foregroundStyle(STVTheme.tertiary)
                Spacer()
                Text(Self.formatTime(clock.duration)).font(.stv(11).monospacedDigit()).foregroundStyle(STVTheme.tertiary)
            }
        }
    }
}
