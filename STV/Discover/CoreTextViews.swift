import SwiftUI

/// 「返回上一页」的内建动作。自定义 `NavigationStack(path:)` 里 `dismiss()` 偶尔会和 path 绑定
/// 失同步（点了返回没反应），所以详情页统一改走 Stack 直接改 path 的闭包。
struct STVPopAction: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    var stvPop: (() -> Void)? {
        get { self[STVPopAction.self] }
        set { self[STVPopAction.self] = newValue }
    }
}

extension View {
    /// 详情页统一返回：优先用 Stack 注入的 pop，没有注入时退回 `dismiss()`。
    func stvBackButton(_ pop: (() -> Void)?, dismiss: DismissAction, tone: RoundIconButton.Tone = .glass) -> some View {
        DSBackButton(tone: tone) { if let pop { pop() } else { dismiss() } }
    }
}

// MARK: - 文本模式（小说 / 笔记）详情

/// 番茄小说、微信读书、小红书这类「不是剧集」的平台内容页：
/// 书 = 章节列表 + 阅读器，笔记 = 图片 + 文案。
struct CorePlatformDetailView: View {
    let series: HGSeries

    @Environment(\.dismiss) private var dismiss
    @Environment(\.stvPop) private var pop
    @Environment(\.layoutMetrics) private var layout

    @State private var detail: HGSeriesDetail?
    @State private var failed: String?
    @State private var loading = true
    @State private var reader: ReaderTarget?

    private var platform: DiscoverPlatform? { DiscoverPlatform.platform(of: series.source) }
    private var kind: DiscoverKind { platform?.kind ?? .book }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if let failed {
                    DSEmptyState("打不开这个页面", systemImage: "exclamationmark.triangle", message: failed)
                        .padding(.top, 20)
                } else if loading {
                    DSSpinner(tint: STVTheme.accent).frame(maxWidth: .infinity).padding(.top, 50)
                } else if kind == .note {
                    noteBody
                } else {
                    chapters
                }
            }
            .padding(.horizontal, layout.tier == .compact ? 16 : 22)
            .padding(.top, 74)
            .padding(.bottom, 140)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .background(STVTheme.bg.ignoresSafeArea())
        .overlay(alignment: .top) { topBar }
        .toolbar(.hidden, for: .navigationBar)
        .task { await load() }
        .navigationDestination(isPresented: Binding(
            get: { reader != nil },
            set: { if !$0 { reader = nil } }
        )) {
            if let target = reader { CoreChapterReaderView(target: target).pushedPageGround() }
        }
        .accessibilityIdentifier("screen.platformDetail")
    }

    // MARK: Header

    private var topBar: some View {
        HStack(spacing: 10) {
            stvBackButton(pop, dismiss: dismiss)
            VStack(alignment: .leading, spacing: 1) {
                Text(platform?.name ?? series.title)
                    .dsFont(15, .semibold, relativeTo: .subheadline)
                    .foregroundStyle(STVTheme.text)
                    .lineLimit(1)
                if let badge = platform?.kind.badge {
                    Text(badge).dsFont(11, relativeTo: .caption2).foregroundStyle(STVTheme.tertiary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Space.page)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .background(.ultraThinMaterial)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            CoverView(url: detail?.cover.isEmpty == false ? (detail?.cover ?? "") : series.cover,
                      corner: DS.Radius.md, maxPixelSize: CoverPixels.thumb)
                .frame(width: kind == .note ? 108 : 92, height: kind == .note ? 144 : 124)
            VStack(alignment: .leading, spacing: 6) {
                Text(detail?.title ?? series.title)
                    .dsFont(20, .heavy, relativeTo: .title3)
                    .foregroundStyle(STVTheme.text)
                    .lineLimit(3)
                if let author = detail?.author, !author.isEmpty {
                    Text(author).dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.secondary)
                }
                if let tags = detail?.tags, !tags.isEmpty {
                    Text(tags.prefix(4).joined(separator: " · "))
                        .dsFont(11, relativeTo: .caption2)
                        .foregroundStyle(STVTheme.tertiary)
                        .lineLimit(1)
                }
                if kind == .book, let total = detail?.totalEps, total > 0 {
                    Text("共 \(total) 章").dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Book

    private var chapters: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let desc = detail?.desc, !desc.isEmpty {
                Text(desc)
                    .dsFont(13, relativeTo: .footnote)
                    .foregroundStyle(STVTheme.secondary)
                    .lineLimit(4)
            }
            let eps = detail?.episodes ?? []
            if eps.isEmpty {
                DSEmptyState("这本书没有章节", systemImage: "book.closed", message: "换一本，或先登录该平台。")
                    .padding(.top, 10)
            } else {
                Text("目录").dsFont(15, .semibold, relativeTo: .headline).foregroundStyle(STVTheme.text)
                LazyVStack(spacing: 8) {
                    ForEach(Array(eps.enumerated()), id: \.element.id) { pair in
                        Button {
                            DS.tick()
                            reader = ReaderTarget(
                                mode: platform?.mode ?? series.source.coreModeID ?? series.source.rawValue,
                                book: series.seriesId,
                                item: pair.element.vid,
                                title: pair.element.title,
                                platformName: platform?.name ?? series.title
                            )
                        } label: {
                            HStack(spacing: 10) {
                                Text("\(pair.offset + 1)")
                                    .dsFont(12, .semibold, relativeTo: .caption)
                                    .foregroundStyle(STVTheme.tertiary)
                                    .frame(width: 30, alignment: .trailing)
                                Text(pair.element.title.isEmpty ? "第 \(pair.offset + 1) 章" : pair.element.title)
                                    .dsFont(14, relativeTo: .subheadline)
                                    .foregroundStyle(STVTheme.text)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.stv(11, weight: .bold))
                                    .foregroundStyle(STVTheme.tertiary)
                            }
                            .padding(.horizontal, DS.Space.md)
                            .frame(height: 44)
                            .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: Note

    private var noteBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            let cover = detail?.cover.isEmpty == false ? (detail?.cover ?? "") : series.cover
            if !cover.isEmpty {
                CoverView(url: cover, corner: DS.Radius.lg, maxPixelSize: 1400)
                    .frame(maxWidth: .infinity)
                    .frame(height: max(260, (layout.width - 44) * 1.2))
            }
            if let desc = detail?.desc, !desc.isEmpty {
                Text(desc)
                    .dsFont(15, relativeTo: .body)
                    .foregroundStyle(STVTheme.text)
                    .lineSpacing(4)
            } else {
                Text("这条笔记没有更多正文；如果整页都是空的，先登录小红书再试。")
                    .dsFont(13, relativeTo: .footnote)
                    .foregroundStyle(STVTheme.tertiary)
            }
            let related = detail?.relatedSeries ?? []
            if !related.isEmpty {
                Text("更多笔记").dsFont(15, .semibold, relativeTo: .headline).foregroundStyle(STVTheme.text)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 2), spacing: 12) {
                    ForEach(related) { item in
                        NavigationLink(value: Route.series(item)) {
                            VStack(alignment: .leading, spacing: 6) {
                                CoverView(url: item.cover, corner: DS.Radius.md, maxPixelSize: CoverPixels.thumb)
                                    .aspectRatio(0.75, contentMode: .fill)
                                Text(item.title)
                                    .dsFont(12, relativeTo: .caption)
                                    .foregroundStyle(STVTheme.text)
                                    .lineLimit(2)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: Load

    private func load() async {
        guard !MyDouyinCoreBuiltin.isLinked else { return await fetch() }
        failed = "抖音内核没有编进这个包，文本平台打不开。"
        loading = false
    }

    private func fetch() async {
        guard let provider = Sites.provider(series.source) else {
            failed = "这个平台还没有接上。"
            loading = false
            return
        }
        do {
            let d = try await provider.detail(series)
            detail = d
            // 没有章节也没有简介：多半是没登录。
            if d.episodes.isEmpty, d.desc.isEmpty, kind == .book {
                failed = "这个平台还没登录，登录后才有内容。"
            }
        } catch {
            if !error.isStaleAccount {
                failed = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
        loading = false
    }
}

/// 跳到阅读器需要的参数。
struct ReaderTarget: Identifiable, Hashable {
    var mode: String
    var book: String
    var item: String
    var title: String
    var platformName: String
    var id: String { "\(mode)|\(book)|\(item)" }
}

// MARK: - 章节阅读器

struct CoreChapterReaderView: View {
    let target: ReaderTarget

    @Environment(\.dismiss) private var dismiss
    @Environment(\.stvPop) private var pop
    @Environment(\.layoutMetrics) private var layout

    @State private var chapter: CoreChapter?
    @State private var failed: String?
    @State private var loading = true
    @State private var current: ReaderTarget

    init(target: ReaderTarget) {
        self.target = target
        _current = State(initialValue: target)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(chapter?.title ?? current.title)
                    .dsFont(22, .bold, relativeTo: .title2)
                    .foregroundStyle(STVTheme.text)
                    .padding(.top, 70)
                if let notice = chapter?.notice, !notice.isEmpty {
                    Text(notice)
                        .dsFont(12, relativeTo: .caption)
                        .foregroundStyle(STVTheme.accentWarm)
                }
                if let failed {
                    DSEmptyState("这一章打不开", systemImage: "text.book.closed", message: failed)
                } else if loading {
                    DSSpinner(tint: STVTheme.accent).frame(maxWidth: .infinity).padding(.top, 40)
                } else if chapter?.locked == true {
                    Text("这一章需要会员或登录后才能读。")
                        .dsFont(14, relativeTo: .body)
                        .foregroundStyle(STVTheme.secondary)
                } else {
                    paragraphs
                }
                pager
            }
            .padding(.horizontal, layout.tier == .compact ? 20 : 40)
            .padding(.bottom, 120)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .background(STVTheme.bg.ignoresSafeArea())
        .overlay(alignment: .top) { topBar }
        .toolbar(.hidden, for: .navigationBar)
        .task(id: current.id) { await load() }
        .accessibilityIdentifier("screen.reader")
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            stvBackButton(pop, dismiss: dismiss)
            Text(current.platformName)
                .dsFont(15, .semibold, relativeTo: .subheadline)
                .foregroundStyle(STVTheme.text)
            Spacer(minLength: 0)
            if let total = chapter?.total, total > 0, let idx = chapter?.index {
                Text("\(idx + 1)/\(total)")
                    .dsFont(12, relativeTo: .caption)
                    .foregroundStyle(STVTheme.tertiary)
            }
        }
        .padding(.horizontal, DS.Space.page)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .background(.ultraThinMaterial)
    }

    @ViewBuilder
    private var paragraphs: some View {
        let items = chapter?.paragraphs ?? []
        if items.isEmpty {
            Text("这一章是空的。").dsFont(14, relativeTo: .body).foregroundStyle(STVTheme.secondary)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, line in
                    if !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(line)
                            .dsFont(17, relativeTo: .body)
                            .foregroundStyle(STVTheme.text)
                            .lineSpacing(6)
                    }
                }
            }
        }
        if let images = chapter?.images, !images.isEmpty {
            VStack(spacing: 10) {
                ForEach(Array(images.enumerated()), id: \.offset) { _, img in
                    CoverView(url: absolute(img.url), corner: DS.Radius.sm, maxPixelSize: 1600)
                        .aspectRatio(img.ratio.map { 1 / max($0, 0.2) } ?? 1.4, contentMode: .fit)
                }
            }
        }
    }

    private var pager: some View {
        HStack(spacing: 12) {
            Button {
                guard let prev = chapter?.prevId, !prev.isEmpty else { return }
                current = ReaderTarget(mode: target.mode, book: target.book, item: prev,
                                       title: "上一章", platformName: target.platformName)
            } label: {
                pagerLabel("上一章", enabled: !(chapter?.prevId ?? "").isEmpty)
            }
            .buttonStyle(.plain)
            Button {
                guard let next = chapter?.nextId, !next.isEmpty else { return }
                current = ReaderTarget(mode: target.mode, book: target.book, item: next,
                                       title: "下一章", platformName: target.platformName)
            } label: {
                pagerLabel("下一章", enabled: !(chapter?.nextId ?? "").isEmpty)
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 18)
    }

    private func pagerLabel(_ title: String, enabled: Bool) -> some View {
        Text(title)
            .dsFont(14, .semibold, relativeTo: .subheadline)
            .foregroundStyle(enabled ? STVTheme.onAccent : STVTheme.tertiary)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(enabled ? AnyShapeStyle(STVTheme.accent) : AnyShapeStyle(STVTheme.glass), in: Capsule())
    }

    private func load() async {
        loading = true
        failed = nil
        do {
            chapter = try await CoreModeClient.shared.chapter(mode: current.mode, book: current.book, item: current.item)
        } catch {
            if !error.isStaleAccount {
                failed = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
        loading = false
    }

    /// 内核返回的章节图片可能是 `/api/v1/image?…` 这样的相对路径，拼上本地内核地址。
    private func absolute(_ url: String) -> String {
        if url.hasPrefix("http") || url.hasPrefix("//") { return CoreModeProvider.coverURL(url) ?? url }
        let base = MyDouyinCoreRuntime.cachedApiBaseURL
        return base.isEmpty ? url : base + url
    }
}
