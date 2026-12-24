import SwiftUI

// MARK: - 下载页统一（阶段 D）
//
// 现有下载入口汇到一页：内核离线下载（MyDouyin downloads，抖音/红果/
// B站/喜马拉雅等模式）、频道下载（TGDownloads 队列）、小说离线缓存
// （NovelDownloadView 按书下载）、漫画已下载章节（MangaStore.offline）、
// 音乐离线缓存（MusicStore LRU）。各分区直接操作原店，不复制状态。

struct UnifiedDownloadsView: View {
    @ObservedObject private var tgDownloads = TGDownloads.shared
    @ObservedObject private var novelStore = NovelStore.shared
    @ObservedObject private var novelLoader = NovelWebLoader.shared
    @ObservedObject private var mangaStore = MangaStore.shared
    @ObservedObject private var musicStore = MusicStore.shared
    @ObservedObject private var coreDownloads = CoreDownloadsStore.shared
    @State private var message: String?
    @State private var photoViewer: PhotoViewerBox?
    @State private var downloadBook: NovelBook?
    @State private var deletingManga: MangaOffline?
    @State private var confirmClearMusic = false
    @State private var novelCachedCounts: [String: Int] = [:]
    @State private var expanded: Set<String> = []
    @Environment(\.layoutMetrics) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct PhotoViewerBox: Identifiable {
        var url: URL
        var id: String { url.absoluteString }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                summaryLine
                coreSection
                channelSection
                novelSection
                mangaSection
                musicSection
                otherEntriesSection
            }
            .padding(.top, DS.Space.pageTop)
            .padding(.bottom, DS.Space.pageBottom)
        }
        .scrollIndicators(.hidden)
        .dsNavigation("下载管理")
        .dsToast($message)
        .fullScreenCover(item: $photoViewer) { box in
            ImageViewer(items: [.init(url: box.url.absoluteString)], index: 0)
        }
        .sheet(item: $downloadBook) { book in
            NovelDownloadView(book: novelStore.book(book.id) ?? book)
        }
        .task { await loadNovelCachedCounts() }
        // 任一本书的下载开始/结束（active 翻转）后重数缓存章数。
        .compatOnChange(of: novelLoader.downloadStates
            .map { "\($0.key):\($0.value.active)" }.sorted().joined(separator: ",")) { _ in
            Task { await loadNovelCachedCounts() }
        }
        .dsConfirm("删除已下载的章节？",
                   isPresented: Binding(get: { deletingManga != nil },
                                        set: { if !$0 { deletingManga = nil } }),
                   message: deletingManga.map { "\($0.item.title) · \($0.chapter.title)" },
                   confirm: "删除") {
            if let offline = deletingManga {
                mangaStore.deleteOffline(offline.item, offline.chapter)
            }
            deletingManga = nil
        }
        .dsConfirm("清空离线音乐缓存？", isPresented: $confirmClearMusic,
                   message: "已缓存的歌曲会删除，下次播放重新拉取；收藏与歌单不受影响。",
                   confirm: "清空") {
            musicStore.clearAudioCache()
            message = "已清空离线音乐缓存"
        }
        .accessibilityIdentifier("screen.unifiedDownloads")
    }

    private var summaryLine: some View {
        let channelCount = tgDownloads.visible.count
        let mangaCount = mangaStore.offlineList.count
        let novelCached = novelCachedCounts.values.reduce(0, +)
        return Text("离线下载 \(coreDownloads.items.count) 个 · 频道 \(channelCount) 条 · 小说已缓存 \(novelCached) 章 · 漫画 \(mangaCount) 章 · 音乐缓存 \(musicStore.cachedCount) 首")
            .dsFont(12, relativeTo: .caption)
            .foregroundStyle(STVTheme.secondary)
            .padding(.horizontal, layout.pagePadding)
    }

    // MARK: 内核离线下载（抖音/红果/B站/喜马拉雅等）

    private var coreSection: some View {
        sectionShell(key: "core", title: "离线下载", platform: .douyin,
                     detail: "抖音 · 红果 · B站等", count: coreDownloads.items.count) {
            CoreDownloadsSection { message = $0 }
        }
    }

    // MARK: 频道下载

    private var channelSection: some View {
        let items = tgDownloads.visible
        return sectionShell(key: "channel", title: "频道下载", platform: .filmTV,
                            detail: "Telegram", count: items.count) {
            if items.isEmpty {
                emptyNote("在频道消息上点下载，或长按消息选择下载，文件会出现在这里")
            } else {
                VStack(spacing: 0) {
                    let list = shown(items, key: "channel", preview: 8)
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, download in
                        TGDownloadRowView(
                            download: download,
                            showsDelete: true,
                            onMessage: { message = $0 },
                            onOpenPhoto: { photoViewer = PhotoViewerBox(url: $0) }
                        )
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .contextMenu {
                            Button("删除", systemImage: "trash", role: .destructive) {
                                tgDownloads.delete(download)
                            }
                        }
                        if index < list.count - 1 { Hairline().padding(.leading, 106) }
                    }
                    if tgDownloads.totalBytes > 0 {
                        Hairline().padding(.leading, 14)
                        Text("已下载 \(ByteCountFormatter.string(fromByteCount: tgDownloads.totalBytes, countStyle: .file))，保存在本机「文稿/Downloads」")
                            .dsFont(12, relativeTo: .caption)
                            .foregroundStyle(STVTheme.tertiary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                .dsCard(DS.Radius.lg)
            }
        }
    }

    // MARK: 小说离线

    private var novelWebBooks: [NovelBook] {
        novelStore.shelf.filter { $0.isWeb }
    }

    private var novelSection: some View {
        let books = novelWebBooks
        return sectionShell(key: "novel", title: "小说离线缓存", platform: .novel,
                            count: books.count) {
            if books.isEmpty {
                emptyNote("书架里还没有书源小说；加入书架后可在这里按书下载离线章节")
            } else {
                VStack(spacing: 0) {
                    let list = shown(books, key: "novel", preview: 8)
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, book in
                        novelRow(book)
                        if index < list.count - 1 { Hairline().padding(.leading, 72) }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                .dsCard(DS.Radius.lg)
            }
        }
    }

    private func novelRow(_ book: NovelBook) -> some View {
        let state = novelLoader.downloadStates[book.id]
        let cached = novelCachedCounts[book.id]
        return HStack(spacing: 12) {
            CoverView(url: book.coverURL ?? "", corner: DS.Radius.sm,
                      maxPixelSize: CoverPixels.thumb)
                .dsPosterFrame(DS.Poster.thumb)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(book.title)
                        .dsFont(15, .semibold, relativeTo: .subheadline)
                        .foregroundStyle(STVTheme.text)
                        .lineLimit(1)
                    StageDPlatformBadge(platform: .novel)
                }
                Text(novelStatusText(book: book, cached: cached, state: state))
                    .dsFont(12, relativeTo: .caption)
                    .foregroundStyle(state?.failures ?? 0 > 0 ? DSTone.danger : STVTheme.secondary)
                    .lineLimit(2)
                if let state, state.active {
                    DSProgressBar(value: Double(state.completed) / Double(max(1, state.total)))
                }
            }
            Spacer(minLength: 0)
            if let state, state.active {
                Button {
                    novelLoader.stopDownload(book)
                } label: {
                    MiniButtonLabel(title: "暂停", tint: DSTone.danger, ground: DSTone.dangerSoft)
                }
                .buttonStyle(PressScale())
            } else {
                Button {
                    DS.tick()
                    downloadBook = book
                } label: {
                    MiniButtonLabel(title: (cached ?? 0) > 0 ? "继续下载" : "下载")
                }
                .buttonStyle(PressScale())
                .accessibilityIdentifier("downloads.novel.\(book.id)")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func novelStatusText(book: NovelBook, cached: Int?,
                                 state: NovelWebLoader.DownloadState?) -> String {
        if let state, state.active {
            return "下载中 \(state.completed)/\(state.total)"
                + (state.failures > 0 ? " · 失败 \(state.failures)" : "")
        }
        var parts: [String] = []
        if let author = book.author, !author.isEmpty { parts.append(author) }
        if let cached {
            parts.append("已缓存 \(cached) / \(book.chapters.count) 章")
        } else {
            parts.append("共 \(book.chapters.count) 章")
        }
        if let state, !state.message.isEmpty { parts.append(state.message) }
        return parts.joined(separator: " · ")
    }

    private func loadNovelCachedCounts() async {
        let books = novelWebBooks
        let counts = await Task.detached(priority: .utility) {
            var out: [String: Int] = [:]
            for book in books {
                out[book.id] = NovelStore.fastCachedCount(book)
            }
            return out
        }.value
        novelCachedCounts = counts
    }

    // MARK: 漫画已下载

    private var mangaSection: some View {
        let offline = mangaStore.offlineList
            .filter { !$0.item.source.isAdult || SourceGate.shared.showAdultManga }
        return sectionShell(key: "manga", title: "漫画已下载章节", platform: .manga,
                            count: offline.count, manageRoute: .mangaLibrary,
                            manageTitle: "书架") {
            if offline.isEmpty {
                emptyNote("在漫画详情里下载的章节会出现在这里，可离线看")
            } else {
                VStack(spacing: 0) {
                    let list = shown(offline, key: "manga", preview: 8)
                    ForEach(Array(list.enumerated()), id: \.offset) { index, entry in
                        mangaRow(entry)
                        if index < list.count - 1 { Hairline().padding(.leading, 72) }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                .dsCard(DS.Radius.lg)
            }
        }
    }

    private func mangaRow(_ entry: MangaOffline) -> some View {
        HStack(spacing: 12) {
            NavigationLink(value: Route.manga(entry.item)) {
                HStack(spacing: 12) {
                    CoverView(url: entry.item.cover, corner: DS.Radius.sm,
                              maxPixelSize: CoverPixels.thumb)
                        .dsPosterFrame(DS.Poster.thumb)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(entry.item.title)
                                .dsFont(15, .semibold, relativeTo: .subheadline)
                                .foregroundStyle(STVTheme.text)
                                .lineLimit(1)
                            StageDPlatformBadge(platform: .manga)
                        }
                        Text(mangaStatusText(entry))
                            .dsFont(12, relativeTo: .caption)
                            .foregroundStyle(entry.state == .failed ? DSTone.danger : STVTheme.secondary)
                            .lineLimit(2)
                        if entry.state == .running, entry.total > 0 {
                            DSProgressBar(value: Double(entry.files.count) / Double(entry.total))
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(DSRowPress())
            if entry.state == .failed {
                Button {
                    mangaStore.download(entry.item, entry.chapter)
                } label: {
                    Image(systemName: "arrow.clockwise.circle")
                        .font(.stv(20))
                        .foregroundStyle(STVTheme.accent)
                        .frame(width: 40, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScale())
                .accessibilityLabel("重新下载 \(entry.chapter.title)")
            }
            Button {
                deletingManga = entry
            } label: {
                Image(systemName: "trash")
                    .font(.stv(16))
                    .foregroundStyle(DSTone.danger)
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScale())
            .accessibilityLabel("删除 \(entry.chapter.title)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func mangaStatusText(_ entry: MangaOffline) -> String {
        switch entry.state {
        case .done: return "\(entry.chapter.title) · 已下载 \(entry.files.count) 页"
        case .running: return "\(entry.chapter.title) · 下载中 \(entry.files.count)/\(entry.total)"
        case .failed: return "\(entry.chapter.title) · \(entry.error ?? "下载失败")"
        }
    }

    // MARK: 音乐离线缓存

    private var musicSection: some View {
        sectionShell(key: "music", title: "音乐离线缓存", platform: .music,
                     count: musicStore.cachedCount, manageRoute: .musicSettings,
                     manageTitle: "管理") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Image(systemName: "music.note")
                        .font(.stv(16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .background(StageDPlatform.music.tint,
                                    in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("已缓存 \(musicStore.cachedCount) 首 · \(musicStore.formattedCacheSize)")
                            .dsFont(15, .semibold, relativeTo: .subheadline)
                            .foregroundStyle(STVTheme.text)
                        Text("播放时自动缓存（LRU，上限 \(musicStore.settings.maxCacheMB) MB），断网也能听已缓存的歌")
                            .dsFont(12, relativeTo: .caption)
                            .foregroundStyle(STVTheme.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    if musicStore.cachedCount > 0 {
                        Button { confirmClearMusic = true } label: {
                            MiniButtonLabel(title: "清空", tint: DSTone.danger, ground: DSTone.dangerSoft)
                        }
                        .buttonStyle(PressScale())
                    }
                }
            }
            .padding(14)
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            .dsCard(DS.Radius.lg)
        }
    }

    // MARK: 其他下载入口

    private var otherEntriesSection: some View {
        sectionShell(key: "other", title: "其他下载入口", platform: .local, count: 0) {
            VStack(spacing: 0) {
                NavigationLink(value: Route.plugins) {
                    entryRow(icon: "puzzlepiece.extension", title: "插件下载与更新",
                             subtitle: "片源 / 小说 / 音乐插件的安装与更新")
                }
                .buttonStyle(DSRowPress())
                Hairline().padding(.leading, 72)
                NavigationLink(value: Route.musicSettings) {
                    entryRow(icon: "music.note.list", title: "音乐与音源管理",
                             subtitle: "音源插件、NAS 与离线缓存设置")
                }
                .buttonStyle(DSRowPress())
                Hairline().padding(.leading, 72)
                NavigationLink(value: Route.mangaLibrary) {
                    entryRow(icon: "books.vertical", title: "漫画书架",
                             subtitle: "收藏、历史与已下载章节")
                }
                .buttonStyle(DSRowPress())
            }
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            .dsCard(DS.Radius.lg)
        }
    }

    private func entryRow(icon: String, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.stv(15, weight: .semibold))
                .foregroundStyle(STVTheme.accent)
                .frame(width: 42, height: 42)
                .background(STVTheme.accentSoft,
                            in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .dsFont(15, .semibold, relativeTo: .subheadline)
                    .foregroundStyle(STVTheme.text)
                Text(subtitle)
                    .dsFont(12, relativeTo: .caption)
                    .foregroundStyle(STVTheme.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.stv(11, weight: .bold))
                .foregroundStyle(STVTheme.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    // MARK: 分区外壳

    private func shown<T>(_ items: [T], key: String, preview: Int) -> [T] {
        expanded.contains(key) ? items : Array(items.prefix(preview))
    }

    @ViewBuilder
    private func sectionShell<Content: View>(
        key: String,
        title: String,
        platform: StageDPlatform,
        detail: String? = nil,
        count: Int,
        manageRoute: Route? = nil,
        manageTitle: String = "全部",
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                DSSectionHeader(title: title, note: count > 0 ? "\(count)" : nil, inset: 0)
                StageDPlatformBadge(platform: platform, detail: detail)
                Spacer(minLength: 0)
                if count > 8 {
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
        .accessibilityIdentifier("downloads.section.\(key)")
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
