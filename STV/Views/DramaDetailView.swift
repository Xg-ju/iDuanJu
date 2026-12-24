import SwiftUI
import UIKit
import AVFoundation

struct EpisodeRange: Hashable {
    let start: Int
    let end: Int
    init(_ start: Int, _ end: Int) { self.start = start; self.end = end }
}

enum EpisodeGroups {
    /// Group size: 30 (≤300 eps), 50 (≤600), 60 (more). Tablet portrait uses 50 per tab so 8–10 col grids fill naturally.
    static func size(for total: Int, groupLimit: Int = 30) -> Int {
        if total <= groupLimit { return max(total, 1) }
        if total <= 300 { return groupLimit }
        if total <= 600 { return max(groupLimit, 50) }
        return 60
    }
    static func ranges(total: Int, groupLimit: Int = 30) -> [EpisodeRange] {
        guard total > 0 else { return [] }
        let g = size(for: total, groupLimit: groupLimit)
        if total <= g { return [EpisodeRange(0, total - 1)] }
        var out: [EpisodeRange] = []
        var i = 0
        while i < total {
            out.append(EpisodeRange(i, min(i + g - 1, total - 1)))
            i += g
        }
        return out
    }
    static func label(_ r: EpisodeRange, episodes: [HGEpisode]) -> String {
        let a = episodes.indices.contains(r.start) ? episodes[r.start].ep : r.start + 1
        let b = episodes.indices.contains(r.end) ? episodes[r.end].ep : r.end + 1
        return a == b ? "\(a)" : "\(a)-\(b)"
    }
    /// Sources that name their episodes ("20240105期", "正片", "番外") need the names; plain "第 12 集" lists read better as numbers.
    static func named(_ episodes: [HGEpisode]) -> Bool {
        episodes.contains { e in
            let t = e.title.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { return false }
            let core = t.replacingOccurrences(of: "第", with: "").trimmingCharacters(in: CharacterSet(charactersIn: " 集话期回EePp."))
            return Int(core) != e.ep
        }
    }
    /// Smart 2-row inline preview range anchored around the user's resume episode so both the active episode and
    /// upcoming episodes are immediately tappable without flooding the page.
    static func previewRange(total: Int, columns: Int, rows: Int = 2, resume: Int?, ascending: Bool) -> EpisodeRange {
        guard total > 0 else { return EpisodeRange(0, -1) }
        let cols = max(1, columns)
        let limit = cols * max(1, rows)
        guard total > limit else { return EpisodeRange(0, total - 1) }
        if let r = resume, r >= 0, r < total {
            let rowAlignedStart = (r / cols) * cols
            let start = min(max(0, rowAlignedStart), total - limit)
            return EpisodeRange(start, start + limit - 1)
        }
        if ascending {
            return EpisodeRange(0, limit - 1)
        } else {
            return EpisodeRange(total - limit, total - 1)
        }
    }
}

struct DramaDetailView: View {
    private let initialSeries: HGSeries
    let seededDetail: HGSeriesDetail?
    @State private var activeSeriesOverride: HGSeries? = nil
    private var series: HGSeries { activeSeriesOverride ?? initialSeries }

    init(series: HGSeries, seededDetail: HGSeriesDetail? = nil) {
        self.initialSeries = series
        self.seededDetail = seededDetail
    }

    @State private var detail: HGSeriesDetail?
    @State private var error: Error?
    @State private var group = 0
    @State private var ascending = true
    /// Selected 线路 (`HGPlayLine.id`).
    @State private var lineID: String?
    /// Episode cells show names instead of numbers (computed once per line).
    @State private var namedEpisodes = false
    @State private var seasons: [HGSeries] = []
    /// Long-video sites: resolved 播放源 list (preloaded so the player starts instantly).
    @State private var sources: [HGStream] = []
    @State private var sourcesError: String?
    @State private var sourcesVerify: VerifyTarget?
    @State private var verifySheet: VerifyTarget?
    @State private var showSwitchSource = false
    @State private var activeBlockVideo: HGDetailBlock? = nil
    @State private var lightboxImageURL: String? = nil
    @State private var nestedLoadingMore = false
    @State private var nestedLoadError: String? = nil
    /// 换源/切线路竞态保护：慢请求回来时若已不是当前一代，直接丢弃。
    @State private var loadGeneration = 0
    @State private var sourcesGeneration = 0
    @Environment(\.zoomNS) private var ns

    @State private var detailPinned = false
    @State private var titleCollapse: CGFloat = 0
    @State private var actionsOut = false
    @State private var barCompact = false
    @State private var scrollTrack = ScrollTrack()
    @State private var introOpen = false
    @State private var introClamped = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.stvPop) private var pop
    @Environment(\.layoutMetrics) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appVisualTheme) private var visualTheme

    /// Scroll bookkeeping that must not invalidate the page.
    private final class ScrollTrack { var turn: CGFloat = 0 }

    private var pinned: Bool { detailPinned }
    private var title: String { detail?.title ?? series.title }

    private var useTwoPane: Bool { layout.tier == .expanded && layout.isLandscape }
    private var usePortraitEditorial: Bool { !useTwoPane && !layout.isLandscape && layout.tier != .compact }
    private var isTabletLayout: Bool { useTwoPane || usePortraitEditorial }
    /// 选集分段大小：全端 30 集一段（1-30 / 31-60 …），原地展开不再跳层。
    private var epGroupLimit: Int { 30 }
    /// 详情网格容器宽（扣页边距）：双栏取右栏宽、portrait editorial
    /// 取限宽 840、手机取内容宽。选集/播放源/嵌套网格列数全按它反推，
    /// 不再按窗口档位（收敛批4）。
    private var detailGridWidth: CGFloat {
        let window = layout.width - (layout.useRail ? layout.railWidth : 0)
        if useTwoPane {
            let maxW = min(window, layout.detailMaxWidth ?? 1240)
            let leftW = min(max(maxW * 0.36, 330), 420)
            return max(280, maxW - leftW - 34 - DS.Space.page * 2)
        }
        if usePortraitEditorial {
            return max(280, min(window, 840) - DS.Space.page * 2)
        }
        return max(280, min(window, layout.detailMaxWidth ?? window) - DS.Space.page * 2)
    }
    private var episodeCols: Int {
        LayoutMetrics.episodeColumns(containerWidth: detailGridWidth, named: namedEpisodes)
    }

    /// Episodes of the selected line (the default line when there is only one).
    private func episodes(_ d: HGSeriesDetail) -> [HGEpisode] {
        guard let id = lineID, let line = d.lines.first(where: { $0.id == id }) else { return d.episodes }
        return line.episodes
    }
    /// Single long videos pick a 播放源; anything with several episodes (短剧, TVBox, 采集站) picks an episode.
    private func showsEpisodes(_ d: HGSeriesDetail) -> Bool { !series.source.isLongVideo || episodes(d).count > 1 }

    var body: some View {
        Group {
            if useTwoPane {
                if let d = detail { twoPane(d) } else { detailSkeleton(topPad: 70) }
            } else if usePortraitEditorial {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        portraitEditorialHero(detail)
                        if let d = detail { detailBody(d, showActions: false) }
                        else if let error { ErrorStateView(error: error) { Task { await load() } }.padding(.top, 24) }
                        else { skeletonRows }
                    }
                    // portrait editorial 限宽 840 居中，iPad 竖屏不拉满（收敛批4）。
                    .frame(maxWidth: 840)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 52)
                    .padding(.bottom, DS.Space.pageBottom)
                    .compatScrollContent()
                }
                .compatOnScrolled(threshold: 220) { if detailPinned != $0 { detailPinned = $0 } }
                .scrollIndicators(.hidden)
            } else {
                phone
            }
        }
        .accessibilityIdentifier("screen.detail")
        .ignoresSafeArea(edges: .top)
        .pushedPageGround()
        .overlay(alignment: .top) { navBar }
        .overlay(alignment: .bottom) { if !isTabletLayout { playBar } }
        .toolbar(.hidden, for: .navigationBar)
        .continuityZoomDestination(series.id, in: ns)
        .navigationDestination(isPresented: Binding(
            get: { activeBlockVideo != nil },
            set: { if !$0 { activeBlockVideo = nil } }
        )) {
            if let blk = activeBlockVideo,
               case .video(let videoURL, let format, let poster, let headers, let caption) = blk.kind,
               let parsedURL = URL(string: videoURL) {
                let clipTitle = caption?.isEmpty == false ? caption! : title
                let isHLS = format.lowercased() == "hls" || videoURL.lowercased().contains(".m3u8")
                let prefersDirect = series.source.pluginID.flatMap { PluginStore.snapshot($0)?.manifest.prefersDirect } ?? false
                let clipSeries = HGSeries(
                    source: series.source,
                    seriesId: "\(series.seriesId)#\(blk.id)",
                    title: clipTitle,
                    cover: poster ?? cover,
                    orientation: "landscape"
                )
                let clipDetail = HGSeriesDetail(
                    source: series.source,
                    seriesId: clipSeries.seriesId,
                    title: clipTitle,
                    cover: poster ?? cover,
                    desc: "",
                    author: detail?.author,
                    actors: [],
                    onlineTime: 0,
                    totalEps: 1,
                    episodes: [HGEpisode(ep: 1, vid: blk.id, duration: 0, title: clipTitle, page: nil)]
                )
                PlayerScreen(
                    series: clipSeries,
                    startIndex: 0,
                    detail: clipDetail,
                    resolve: { _ in
                        if isHLS,
                           let proxied = LocalHLSProxy.shared.playlistURL(videoURL, headers: headers, strip: false, budget: 0, direct: prefersDirect),
                           let pu = URL(string: proxied) {
                            return .direct(pu)
                        }
                        if prefersDirect,
                           let proxied = LocalHLSProxy.shared.mp4URL(videoURL, headers: headers, budget: 0, direct: true),
                           let pu = URL(string: proxied) {
                            return .direct(pu)
                        }
                        return .remote(parsedURL, headers)
                    }
                )
            }
        }
        .fullScreenCover(isPresented: Binding(
            get: { lightboxImageURL != nil },
            set: { if !$0 { lightboxImageURL = nil } }
        )) {
            if let imgURL = lightboxImageURL {
                let gallery = (detail?.blocks ?? []).compactMap { blk -> String? in
                    if case .image(let u, _) = blk.kind { return u }
                    return nil
                }
                RichBlockLightboxView(images: gallery.isEmpty ? [imgURL] : gallery, initialURL: imgURL) {
                    lightboxImageURL = nil
                }
            }
        }
        .sheet(isPresented: $showSwitchSource) {
            DetailSourceSwitchSheet(
                currentSeries: series,
                currentTitle: title,
                currentEpisodeCount: detail.map { max($0.totalEps, $0.episodes.count) } ?? series.episodeCount,
                onSelect: { target in
                    switchToSourceSeries(target)
                }
            )
            .presentationDetents([.fraction(0.64), .large])
            .presentationDragIndicator(.hidden)
        }
        .task {
            if let seededDetail { detail = seededDetail; settle() }
            else if detail == nil { await load() }
        }
        .compatOnChange(of: detail?.episodes.count) { settle() }
        .task(id: detail?.seriesId) {
            guard let d = detail else { return }
            if series.source.isLongVideo, d.episodes.count <= 1 {
                await loadSources(d)
            }
            let loaded = await SeasonStore.seasons(for: d, series: series)
            if detail?.seriesId == d.seriesId { seasons = loaded }
        }
    }

    private var phone: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero
                if let d = detail { detailBody(d) }
                else if let error { ErrorStateView(error: error) { Task { await load() } }.padding(.top, 24) }
                else { skeletonRows }
            }
            .frame(maxWidth: layout.detailMaxWidth)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 110)
            .compatScrollContent()
        }
        .coordinateSpace(name: "detail")
        .compatOnScrolled(threshold: series.isLandscapeCover ? 200 : 230) { if detailPinned != $0 { detailPinned = $0 } }
        .compatOnScrollBand(start: series.isLandscapeCover ? 140 : 165, span: 75, steps: 20) { progress in
            if abs(progress - titleCollapse) > 0.015 || (progress == 0 && titleCollapse != 0) || (progress == 1 && titleCollapse != 1) {
                titleCollapse = progress
            }
        }
        .compatOnScrollStep(18) { y in
            if y > scrollTrack.turn + 36 { scrollTrack.turn = y; if !barCompact { barCompact = true } }
            else if y < scrollTrack.turn - 36 { scrollTrack.turn = y; if barCompact { barCompact = false } }
        }
        .scrollIndicators(.hidden)
        .compatDefaultScrollAnchor(DebugScroll.anchor)
    }

    /// 骨架即时呈现：进入详情先有结构（海报/标题由列表数据直出），详情到达只填内容不换布局。
    private var skeletonRows: some View {
        VStack(alignment: .leading, spacing: DS.Space.s14) {
            HStack(spacing: 12) {
                ShimmerBlock(corner: DS.Radius.xxl).frame(height: 50)
                ShimmerBlock(corner: DS.Radius.xxl).frame(width: 50, height: 50)
            }
            ForEach(0..<3, id: \.self) { i in
                ShimmerBlock(corner: DS.Radius.xs).frame(height: 14).frame(maxWidth: i == 2 ? 190 : .infinity)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: episodeCols), spacing: 8) {
                ForEach(0..<(episodeCols * 2), id: \.self) { _ in ShimmerBlock(corner: DS.Radius.md).frame(height: 44) }
            }
            .padding(.top, 8)
        }
        .padding(.horizontal, DS.Space.page).padding(.top, 18)
    }

    private func detailSkeleton(topPad: CGFloat) -> some View {
        // 双栏骨架镜像 twoPane：左栏大海报+标题/按钮行，右栏内容行，
        // 加载完成不换布局（收敛批4；大海报尺寸恢复原样不动）。
        GeometryReader { geo in
            let maxW = min(geo.size.width, layout.detailMaxWidth ?? 1240)
            let leftW = min(max(maxW * 0.36, 330), 420)
            HStack(alignment: .top, spacing: 34) {
                VStack(alignment: .leading, spacing: DS.Space.s14) {
                    CoverView(url: cover, corner: DS.Radius.xl, maxPixelSize: CoverPixels.hero, fallback: series.cover, a11yID: "detail.poster")
                        .frame(width: series.isLandscapeCover ? leftW : min(leftW, 322),
                               height: series.isLandscapeCover ? leftW * 9 / 16 : min(leftW, 322) * 4 / 3)
                    ShimmerBlock(corner: DS.Radius.xs).frame(width: 72, height: 18)
                    ShimmerBlock(corner: DS.Radius.xs).frame(height: 24).frame(maxWidth: 240)
                    ShimmerBlock(corner: DS.Radius.xs).frame(width: 160, height: 13)
                    HStack(spacing: DS.Space.s10) {
                        ShimmerBlock(corner: DS.Radius.xxl).frame(width: 180, height: 48)
                        ShimmerBlock(corner: DS.Radius.xxl).frame(width: 48, height: 48)
                    }
                }
                .frame(width: leftW, alignment: .leading)
                ScrollView {
                    if let error { ErrorStateView(error: error) { Task { await load() } }.padding(.top, 24) }
                    else { skeletonRows }
                }
                .scrollIndicators(.hidden)
                .frame(maxWidth: .infinity)
            }
            .padding(.top, topPad)
            .padding(.horizontal, layout.pagePadding)
            .frame(maxWidth: layout.detailMaxWidth ?? 1240)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private func twoPane(_ d: HGSeriesDetail) -> some View {
        ZStack {
            // Ambient Glass Stage: soft optical poster halo washing seamlessly into the page ground.
            CoverBackdrop(url: cover, fallback: series.cover)
                .opacity(0.24)
                .overlay(
                    LinearGradient(
                        stops: [
                            .init(color: STVTheme.bgSolid.opacity(0.32), location: 0),
                            .init(color: STVTheme.bgSolid.opacity(0.84), location: 0.58),
                            .init(color: STVTheme.bgSolid, location: 1),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .ignoresSafeArea()
                .allowsHitTesting(false)

            GeometryReader { geo in
                let maxW = min(geo.size.width, layout.detailMaxWidth ?? 1240)
                // 左栏宽随 DS.Poster.large 定档（旧 330-420 栏把海报拉到 320+ 宽）。
                // 顶部大海报恢复原样：左栏 330–420、海报约 322×430（海报统一时被压到 168×224）。
                let leftW = min(max(maxW * 0.36, 330), 420)
                HStack(alignment: .top, spacing: 34) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: DS.Space.s14) {
                            CoverView(url: cover, corner: DS.Radius.xl, maxPixelSize: CoverPixels.hero, fallback: series.cover, a11yID: "detail.poster")
                                .frame(width: series.isLandscapeCover ? leftW : min(leftW, 322),
                                       height: series.isLandscapeCover ? leftW * 9 / 16 : min(leftW, 322) * 4 / 3)
                                .modifier(PosterLift(corner: DS.Radius.xl))
                            DetailSourceBadge(text: series.source.label)
                            Text(title).dsFont(24, .heavy, relativeTo: .title).foregroundStyle(STVTheme.text)
                            if !heroMeta.isEmpty { Text(heroMeta).dsFont(DS.FontSize.chip, relativeTo: .footnote).foregroundStyle(STVTheme.secondary) }
                            DetailInlineStats(detail: d)
                            HStack(spacing: DS.Space.s10) {
                                if d.blocks.isEmpty && d.nestedItems.isEmpty {
                                    if d.isUpcoming {
                                        DetailReserveButton(series: series, detail: d, height: 48)
                                    } else {
                                        DetailPlayButton(series: series, multi: episodes(d).count > 1, episodes: episodes(d), height: 48, id: "detail.play", enabled: !d.episodes.isEmpty)
                                    }
                                }
                                DetailHeart(series: series, size: 48, id: "detail.favorite")
                                if canSwitchSource {
                                    DetailSwitchSourceButton(size: 48, id: "detail.switchSource") { showSwitchSource = true }
                                }
                            }
                            .padding(.top, 4)
                        }
                        .padding(.bottom, DS.Space.pageBottom)
                    }
                    .scrollIndicators(.hidden)
                    .frame(width: leftW)

                    ScrollView { detailBody(d, showActions: false).padding(.bottom, DS.Space.pageBottom) }
                        .scrollIndicators(.hidden)
                        .frame(maxWidth: .infinity)
                }
                .padding(.top, 70)
                .padding(.horizontal, layout.pagePadding)
                .frame(maxWidth: layout.detailMaxWidth ?? 1240)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - Nav + Sticky Play Bar

    private var navBar: some View {
        let navTitleProgress = isTabletLayout ? (pinned ? 1.0 : 0.0) : max(Double(titleCollapse), pinned ? 1.0 : 0.0)
        return ZStack {
            Text(title).dsFont(17, .semibold, relativeTo: .headline).foregroundStyle(STVTheme.text).lineLimit(1)
                .padding(.horizontal, 64)
                .opacity(navTitleProgress)
                .offset(y: reduceMotion ? 0 : (1 - CGFloat(navTitleProgress)) * 8)
                .accessibilityHidden(navTitleProgress < 0.5)
            HStack(spacing: 0) {
                DSBackButton(tone: overArt ? .overlay : .glass) { if let pop { pop() } else { dismiss() } }
                Spacer(minLength: 0)
                ShareLink(item: shareText) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.stv(15, weight: .semibold))
                        .foregroundStyle(overArt ? .white : STVTheme.text)
                        .frame(width: 40, height: 40)
                        .ymControlSurface(Circle(), onMedia: overArt, floating: true)
                        .contentShape(Circle().inset(by: -2))
                }
                .buttonStyle(GlassPress())
                .accessibilityLabel("分享")
                .accessibilityIdentifier("detail.share")
            }
        }
        .frame(height: 44)
        .padding(.horizontal, DS.Space.page).padding(.top, 2).padding(.bottom, 8)
        .background { LiquidEdgeFade(visible: pinned || titleCollapse > 0.65) }
        .animation(DS.motion(.easeOut(duration: 0.2), reduce: reduceMotion), value: pinned)
    }

    /// Bars sit over dark imagery (Dark Mode, or 16:9 widescreen hero). In Light Mode portrait detail pages,
    /// the top artwork dissolves into bright cream behind dark status-bar text, so light frosted buttons blend cleanly.
    private var overArt: Bool { !pinned && !isTabletLayout && (colorScheme == .dark || series.isLandscapeCover) }

    private var shareText: String {
        let page = series.page.flatMap { $0.hasPrefix("http") ? "\n" + $0 : nil } ?? ""
        return "《\(title)》 · \(series.source.label)\(page)"
    }

    /// Sticky actions: play capsule + coral heart once the inline action row scrolls off-screen.
    private var playBar: some View {
        ZStack(alignment: .bottom) {
            if let d = detail, d.blocks.isEmpty, d.nestedItems.isEmpty, !d.episodes.isEmpty, actionsOut {
                HStack(spacing: DS.Space.s10) {
                    DetailPlayButton(series: series, multi: episodes(d).count > 1, episodes: episodes(d), height: DS.Metric.pillButtonHeight, expand: !barCompact, floating: true, id: "detail.playbar")
                    DetailHeart(series: series, size: DS.Metric.pillButtonHeight, floating: true, id: "detail.bar.favorite")
                    if barCompact { Spacer(minLength: 0) }
                }
                .padding(.horizontal, DS.Space.page).padding(.bottom, 4)
                .transition(DS.transition(.move(edge: .bottom).combined(with: .opacity), reduce: reduceMotion))
            }
        }
        .animation(DS.motion(DS.panel, reduce: reduceMotion), value: barCompact)
        .animation(DS.motion(DS.panel, reduce: reduceMotion), value: actionsOut)
    }

    // MARK: - Hero (Portrait Editorial vs 16:9 Widescreen Cinema)

    private var cover: String { DetailCover.pick(detail: detail?.cover ?? "", list: series.cover) }

    @ViewBuilder private var hero: some View {
        if series.isLandscapeCover {
            landscapeHero
        } else {
            portraitHero
        }
    }

    private var portraitHero: some View {
        ZStack(alignment: .bottomLeading) {
            CoverBackdrop(url: cover, fallback: series.cover)
                .frame(maxWidth: .infinity).frame(height: 264)
                .liquidBackgroundExtension()
                .modifier(StretchyTop(height: 264))
                .overlay(
                    LinearGradient(
                        stops: colorScheme == .light ? [
                            .init(color: STVTheme.bgSolid.opacity(0.28), location: 0),
                            .init(color: STVTheme.bgSolid.opacity(0.10), location: 0.26),
                            .init(color: STVTheme.bgSolid.opacity(0.68), location: 0.70),
                            .init(color: STVTheme.bgSolid.opacity(0.95), location: 0.90),
                            .init(color: STVTheme.bgSolid, location: 1),
                        ] : [
                            .init(color: .black.opacity(0.48), location: 0),
                            .init(color: .black.opacity(0.14), location: 0.30),
                            .init(color: STVTheme.bgSolid.opacity(0.68), location: 0.72),
                            .init(color: STVTheme.bgSolid.opacity(0.95), location: 0.90),
                            .init(color: STVTheme.bgSolid, location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .allowsHitTesting(false)

            HStack(alignment: .bottom, spacing: 16) {
                CoverView(url: cover, corner: DS.Radius.md, maxPixelSize: CoverPixels.poster, fallback: series.cover, a11yID: "detail.poster")
                    .dsPosterFrame(DS.Poster.standard)
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                            .strokeBorder(.white.opacity(0.18), lineWidth: 0.8)
                    )
                    .modifier(PosterLift(corner: DS.Radius.lg))

                VStack(alignment: .leading, spacing: 7) {
                    DetailSourceBadge(text: series.source.label)
                    Text(title)
                        .dsFont(20, .heavy, relativeTo: .title2)
                        .foregroundStyle(STVTheme.text)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .scaleEffect(reduceMotion ? 1 : (1 - 0.14 * titleCollapse), anchor: .leading)
                        .opacity(max(0, 1 - Double(titleCollapse) * 1.4))
                        .contextMenu { Button("复制剧名", systemImage: "doc.on.doc") { UIPasteboard.general.string = title } }
                    if !heroMeta.isEmpty {
                        Text(heroMeta)
                            .dsFont(13, relativeTo: .footnote)
                            .foregroundStyle(STVTheme.secondary)
                            .lineLimit(1)
                    }
                    if let d = detail {
                        DetailInlineStats(detail: d)
                            .padding(.top, 2)
                    }
                }
                .padding(.bottom, 2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DS.Space.page)
            .padding(.bottom, 2)
        }
        .frame(height: 264)
    }

    private var landscapeHero: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottom) {
                CoverView(url: cover, corner: 0, maxPixelSize: CoverPixels.hero, fallback: series.cover, a11yID: "detail.poster", showPlaceholder: false)
                    .frame(maxWidth: .infinity)
                    .frame(height: 220)
                    .clipped()
                    .liquidBackgroundExtension()
                    .modifier(StretchyTop(height: 220))
                    .overlay(
                        LinearGradient(
                            stops: [
                                .init(color: .black.opacity(0.48), location: 0),
                                .init(color: .black.opacity(0.08), location: 0.34),
                                .init(color: .clear, location: 0.62),
                                .init(color: STVTheme.bgSolid.opacity(0.82), location: 0.90),
                                .init(color: STVTheme.bgSolid, location: 1),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .allowsHitTesting(false)
            }
            .frame(height: 220)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    DetailSourceBadge(text: series.source.label)
                    if !heroMeta.isEmpty {
                        Text(heroMeta)
                            .dsFont(13, relativeTo: .footnote)
                            .foregroundStyle(STVTheme.secondary)
                            .lineLimit(1)
                    }
                }
                Text(title)
                    .dsFont(20, .heavy, relativeTo: .title2)
                    .foregroundStyle(STVTheme.text)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .scaleEffect(reduceMotion ? 1 : (1 - 0.14 * titleCollapse), anchor: .leading)
                    .opacity(max(0, 1 - Double(titleCollapse) * 1.4))
                    .contextMenu { Button("复制剧名", systemImage: "doc.on.doc") { UIPasteboard.general.string = title } }
                if let d = detail {
                    DetailInlineStats(detail: d)
                }
            }
            .padding(.horizontal, DS.Space.page)
            .padding(.top, 4)
        }
    }

    private var heroMeta: String {
        let count = detail.map { max($0.totalEps, $0.episodes.count) } ?? series.episodeCount
        let single = series.source.isLongVideo && count <= 1
        let eps: String? = {
            if let d = detail, !d.episodeLabel.isEmpty { return DS.spaced(d.episodeLabel) }
            if single { return series.duration > 0 ? Fmt.clock(series.duration) : nil }
            return count > 1 ? "全 \(count) 集" : nil
        }()
        return [eps, detail?.author].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder private func portraitEditorialHero(_ d: HGSeriesDetail?) -> some View {
        HStack(alignment: .center, spacing: 22) {
            CoverView(url: cover, corner: DS.Radius.md, maxPixelSize: CoverPixels.hero, fallback: series.cover, a11yID: "detail.poster")
                // 顶部大海报恢复原样 172×230；横版封面按 16:9 分框不裁进竖框。
                .frame(width: series.isLandscapeCover ? 230 : 172,
                       height: series.isLandscapeCover ? 230 * 9 / 16 : 230)
                .modifier(PosterLift(corner: DS.Radius.lg))

            VStack(alignment: .leading, spacing: DS.Space.s10) {
                DetailSourceBadge(text: series.source.label)
                Text(title).dsFont(24, .heavy, relativeTo: .title).foregroundStyle(STVTheme.text).lineLimit(2)
                if !heroMeta.isEmpty { Text(heroMeta).dsFont(14, relativeTo: .subheadline).foregroundStyle(STVTheme.secondary).lineLimit(1) }
                if let d { DetailInlineStats(detail: d) }
                HStack(spacing: DS.Space.s10) {
                    if let d, d.blocks.isEmpty && d.nestedItems.isEmpty {
                        if d.isUpcoming {
                            DetailReserveButton(series: series, detail: d, height: 48)
                        } else {
                            DetailPlayButton(series: series, multi: episodes(d).count > 1, episodes: episodes(d), height: 48, id: "detail.play", enabled: !d.episodes.isEmpty)
                        }
                    } else if d == nil {
                        ShimmerBlock(corner: DS.Radius.xxl).frame(width: 180, height: 48)
                    }
                    DetailHeart(series: series, size: 48, id: "detail.favorite")
                    if canSwitchSource {
                        DetailSwitchSourceButton(size: 48, id: "detail.switchSource") { showSwitchSource = true }
                    }
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, layout.pagePadding)
        .padding(.vertical, 14)
        .background {
            CoverBackdrop(url: cover, fallback: series.cover).opacity(0.26)
                .overlay(LinearGradient(stops: [.init(color: STVTheme.bgSolid.opacity(0.18), location: 0), .init(color: STVTheme.bgSolid.opacity(0.76), location: 0.56),
                                               .init(color: STVTheme.bgSolid, location: 1)], startPoint: .top, endPoint: .bottom))
        }
    }

    // MARK: - Body

    @ViewBuilder private func detailBody(_ d: HGSeriesDetail, showActions: Bool = true) -> some View {
        if showActions {
            let hidePlay = !d.blocks.isEmpty || !d.nestedItems.isEmpty
            HStack(spacing: 12) {
                if !hidePlay {
                    if d.isUpcoming {
                        DetailReserveButton(series: series, detail: d, height: DS.Metric.pillButtonHeight)
                    } else {
                        DetailPlayButton(series: series, multi: episodes(d).count > 1, episodes: episodes(d), height: DS.Metric.pillButtonHeight, id: "detail.play", enabled: !d.episodes.isEmpty)
                    }
                }
                DetailHeart(series: series, size: DS.Metric.pillButtonHeight, id: "detail.favorite")
                if canSwitchSource {
                    DetailSwitchSourceButton(size: DS.Metric.pillButtonHeight, id: "detail.switchSource") { showSwitchSource = true }
                }
                if hidePlay { Spacer(minLength: 0) }
            }
            .padding(.horizontal, DS.Space.page)
            .padding(.top, 16)
            .compatOnFrameMaxYBelow(96, in: .named("detail")) { out in
                if actionsOut != out { actionsOut = out }
            }
        }

        // 演员名拆 chip：上游常把多人塞进一个字符串（顿号/斜杠/逗号分隔），拆开去重；
        // actors 为空时用 cast 名兜底。点按走全站搜索（source 传 nil = 全站并发 scope）。
        let actorNames: [String] = {
            let raw = d.actors.isEmpty ? d.cast.map(\.name) : d.actors
            var seen = Set<String>()
            return raw.flatMap { $0.components(separatedBy: CharacterSet(charactersIn: "、,，/／|｜·•;；")) }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && seen.insert($0).inserted }
        }()
        if !d.tags.isEmpty || !actorNames.isEmpty || !d.desc.isEmpty {
            VStack(alignment: .leading, spacing: DS.Space.s10) {
                if !d.tags.isEmpty || !actorNames.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(d.tags, id: \.self) { t in
                                NavigationLink(value: Route.globalSearch(t, source: series.source)) {
                                    HStack(spacing: 3) {
                                        Text("#")
                                            .font(.stv(11, weight: .semibold))
                                            .foregroundStyle(STVTheme.tertiary)
                                        Text(t)
                                            .font(.stv(DS.FontSize.footnote, weight: .medium))
                                            .foregroundStyle(STVTheme.secondary)
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 10)
                                    .frame(height: DS.Metric.chipSmallHeight)
                                    .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous).strokeBorder(STVTheme.hairline, lineWidth: 0.6))
                                    .contentShape(Rectangle().inset(by: -6))
                                }
                                .buttonStyle(PressScale())
                            }
                            ForEach(actorNames, id: \.self) { name in
                                NavigationLink(value: Route.globalSearch(name)) {
                                    HStack(spacing: 4) {
                                        Image(systemName: "person.fill").font(.stv(9.5)).foregroundStyle(STVTheme.tertiary)
                                        Text(name).font(.stv(DS.FontSize.footnote, weight: .medium)).foregroundStyle(STVTheme.text).lineLimit(1)
                                    }
                                    .padding(.horizontal, 10)
                                    .frame(height: 28)
                                    .background(STVTheme.glass, in: Capsule())
                                    .overlay(Capsule().strokeBorder(STVTheme.hairline, lineWidth: 0.6))
                                    .contentShape(Rectangle().inset(by: -6))
                                }
                                .buttonStyle(PressScale())
                                .accessibilityLabel("全站搜索演员 \(name)")
                            }
                        }
                        .padding(.horizontal, DS.Space.page)
                    }
                    .compatScrollBounceBasedOnSize(axes: .horizontal)
                }

                if !d.desc.isEmpty && d.blocks.isEmpty {
                    intro(d.desc)
                }
            }
            .padding(.top, 16)
        }

        if !d.nestedItems.isEmpty {
            RichNestedListView(
                containerWidth: detailGridWidth,
                items: d.nestedItems,
                total: d.nestedTotal,
                hasMore: d.nestedHasMore,
                loadingMore: nestedLoadingMore,
                loadError: nestedLoadError,
                onLoadMore: { loadMoreNested() }
            )
            .padding(.top, 16)
        } else if !d.blocks.isEmpty {
            RichDetailBlocksView(
                blocks: d.blocks,
                fallbackPoster: cover,
                prefersDirect: series.source.pluginID.flatMap { PluginStore.snapshot($0)?.manifest.prefersDirect } ?? false,
                onTapImage: { lightboxImageURL = $0 },
                onTapVideo: { activeBlockVideo = $0 }
            )
            .padding(.top, 16)
        } else if showsEpisodes(d) {
            if d.lines.count > 1 { lineSection(d).padding(.top, 22) }
            VStack(alignment: .leading, spacing: 0) { episodeSection(d) }
                .padding(.top, d.lines.count > 1 ? 18 : 22)
        } else {
            if d.lines.count > 1 { lineSection(d).padding(.top, 22) }
            VStack(alignment: .leading, spacing: 0) { sourcesSection }
                .padding(.top, 22)
        }

        if !d.cast.isEmpty { castRow(d.cast).padding(.top, 24) }
        // 相关推荐放最底部填空白：优先上游 relatedSeries（剔除当前剧，1 部也展示），
        // 无则回退同系列 seasons；两者皆无时不展示（无同源推荐数据源，不造假数据）。
        let related = d.relatedSeries.filter { $0.seriesId != d.seriesId }
        if !related.isEmpty {
            relatedShelf(related, currentId: d.seriesId, title: "相关推荐", note: "共 \(related.count) 部", searchSeries: false).padding(.top, 26)
        } else if seasons.count > 1 {
            relatedShelf(seasons, currentId: d.seriesId).padding(.top, 26)
        }
    }

    private func intro(_ text: String) -> some View {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 6) {
            Text(trimmed)
                .font(.stv(14))
                .foregroundStyle(STVTheme.secondary)
                .lineSpacing(5)
                .lineLimit(introOpen ? nil : 3)
                .truncationMode(.tail)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    Text(trimmed)
                        .font(.stv(14))
                        .lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .compatOnSize { introClamped = $0.height > 68 }
                }

            if introClamped {
                Button {
                    DS.tick()
                    withAnimation(DS.motion(DS.panel, reduce: reduceMotion)) { introOpen.toggle() }
                } label: {
                    HStack(spacing: 3) {
                        Text(introOpen ? "收起" : "展开简介")
                        Image(systemName: introOpen ? "chevron.up" : "chevron.down")
                            .font(.stv(10, weight: .bold))
                    }
                    .font(.stv(DS.FontSize.chipSmall, weight: .semibold))
                    .foregroundStyle(STVTheme.accent)
                    .contentShape(Rectangle().inset(by: -8))
                }
                .buttonStyle(PressScale())
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if introClamped { withAnimation(DS.motion(DS.panel, reduce: reduceMotion)) { introOpen.toggle() } } }
        // 简介限宽：宽屏/双栏下行长不超过 640pt，避免整行拉满难读。
        .frame(maxWidth: 640, alignment: .leading)
        .padding(.horizontal, DS.Space.page)
        .accessibilityIdentifier("detail.intro")
    }

    // MARK: - 线路 + 选集分段原地展开

    private func lineSection(_ d: HGSeriesDetail, inset: CGFloat = DS.Space.page) -> some View {
        let current = d.lines.contains { $0.id == lineID } ? lineID : d.lines.first?.id
        return VStack(alignment: .leading, spacing: DS.Space.s10) {
            DSSectionHeader(title: "播放线路", note: "\(d.lines.count) 条可选", inset: inset)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(d.lines) { line in
                            let on = line.id == current
                            Button { pick(line) } label: {
                                CountLabel(title: line.name, count: line.episodes.count)
                            }
                            .buttonStyle(ToneChipStyle(on: on))
                            .accessibilityAddTraits(on ? .isSelected : [])
                            .accessibilityIdentifier("detail.line.\(line.id)")
                            .id(line.id)
                        }
                    }
                    .padding(.horizontal, inset)
                }
                .compatScrollBounceBasedOnSize(axes: .horizontal)
                .onAppear { if let current { proxy.scrollTo(current, anchor: .center) } }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail.lines")
    }

    private func pick(_ line: HGPlayLine) {
        guard line.id != lineID else { return }
        DS.tick()
        PlayLinePrefs.set(line.id, for: series)
        withAnimation(DS.motion(DS.select, reduce: reduceMotion)) {
            lineID = line.id
            namedEpisodes = (series.source.isLongVideo || detail?.isLive == true) && EpisodeGroups.named(line.episodes)
        }
        selectResumeGroup()
        if let d = detail, series.source.isLongVideo, line.episodes.count <= 1 {
            sources = []
            sourcesError = nil
            sourcesVerify = nil
            Task { await loadSources(d) }
        }
    }

    /// 选集原地展开：分段 chip（1-30 / 31-60 …）+ 当前段完整网格，不再只给 2 行预览跳半屏抽屉。
    /// 默认段 = 续播集所在段（selectResumeGroup）；只标当前续播集（EpisodeCells），跳看不把前面全标已看。
    @ViewBuilder private func episodeSection(_ d: HGSeriesDetail) -> some View {
        let list = episodes(d)
        let ranges = EpisodeGroups.ranges(total: list.count, groupLimit: epGroupLimit)
        let g = ranges.indices.contains(group) ? group : 0
        let totalNote = max(d.lines.count > 1 ? 0 : d.totalEps, list.count)
        let sectionTitle = d.isLive ? "频道" : "选集"
        let sectionNote: String? = totalNote > 1 ? (d.isLive ? "共 \(totalNote) 个频道" : "共 \(totalNote) 集") : nil

        DSSectionHeader(title: sectionTitle, note: sectionNote, inset: DS.Space.page) {
            if list.count > 1 {
                DSOrderToggle(ascending: $ascending, id: "detail.order")
            }
        }

        if ranges.count > 1 {
            let order = ascending ? Array(ranges.indices) : Array(ranges.indices.reversed())
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(order, id: \.self) { i in
                            Button {
                                DS.tick()
                                withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { group = i }
                            } label: {
                                Text(EpisodeGroups.label(ranges[i], episodes: list))
                            }
                            .buttonStyle(ToneChipStyle(on: i == g, small: true))
                            .accessibilityAddTraits(i == g ? .isSelected : [])
                            .accessibilityIdentifier("detail.range.\(i)")
                            .id(i)
                        }
                    }
                    .padding(.horizontal, DS.Space.page)
                    .padding(.vertical, 4)
                }
                .compatScrollBounceBasedOnSize(axes: .horizontal)
                .onAppear { proxy.scrollTo(g, anchor: .center) }
                .compatOnChange(of: g) { proxy.scrollTo($0, anchor: .center) }
            }
            .padding(.top, 8)
        }

        if list.isEmpty {
            // 无集数显形 + 可重试，不再只剩一个「选集」标题。
            DSEmptyState("还没有集数", systemImage: "list.number",
                         actionTitle: "重试", compact: true) { Task { await load() } }
                .padding(.horizontal, DS.Space.page)
        } else if ranges.indices.contains(g) {
            DetailEpisodeGrid(
                series: series,
                episodes: list,
                range: ranges[g],
                ascending: ascending,
                named: namedEpisodes,
                columns: episodeCols
            )
            .padding(.horizontal, DS.Space.page)
            .padding(.top, 12)
            .id("\(lineID ?? "")-\(g)-\(ascending)")
        }
    }

    // MARK: - Cast, Sources & Related Seasons

    private func castRow(_ cast: [HGCelebrity]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            DSSectionHeader(title: "主演阵容", inset: DS.Space.page)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: DS.Space.s14) {
                    ForEach(cast) { c in
                        let cell = VStack(spacing: 0) {
                            Group {
                                if c.avatar.isEmpty {
                                    Text(String(c.name.prefix(1)))
                                        .font(.stv(20, weight: .semibold)).foregroundStyle(.white)
                                        .frame(width: 56, height: 56)
                                        .background(LinearGradient(colors: [STVTheme.accent, STVTheme.accentWarm], startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
                                } else {
                                    ActorAvatar(url: c.avatar, size: 56)
                                .continuityZoomSource("actor.\(c.id)", in: ns)
                                }
                            }
                            .overlay(Circle().strokeBorder(STVTheme.hairline, lineWidth: 0.8))
                            Text(c.name).font(.stv(12, weight: .semibold)).foregroundStyle(STVTheme.text).lineLimit(1).padding(.top, 6)
                            if !c.role.isEmpty { Text(c.role).font(.stv(11)).foregroundStyle(STVTheme.secondary).lineLimit(1) }
                        }.frame(width: 64)
                        let pid = c.pluginID ?? series.source.pluginID
                        let canOpenPerson = !c.id.isEmpty && (pid.map { PluginRuntime.supportsCapability($0, "person") } ?? false)
                        if canOpenPerson {
                            var target = c
                            let resolvedActor: HGCelebrity = {
                                if target.pluginID == nil { target.pluginID = pid }
                                return target
                            }()
                            NavigationLink(value: Route.actor(resolvedActor)) { cell }.buttonStyle(PressScale())
                        } else if !c.name.isEmpty {
                            NavigationLink(value: Route.globalSearch(c.name)) { cell }.buttonStyle(PressScale())
                        } else {
                            cell
                        }
                    }
                }.padding(.horizontal, DS.Space.page)
            }
        }
    }

    /// 播放源 — 3 columns, clean quality + protocol badge.
    @ViewBuilder private var sourcesSection: some View {
        DSSectionHeader(title: series.source.streamSectionTitle, inset: DS.Space.page).padding(.bottom, 12)
        if sources.isEmpty {
            if let sourcesError {
                Text(sourcesError).dsFont(13, relativeTo: .footnote).foregroundStyle(STVTheme.secondary).padding(.horizontal, DS.Space.page)
                // 失败一律给重试（此前只有需要验证时才有按钮，普通失败是死胡同）。
                HStack(spacing: DS.Space.s10) {
                    if let t = sourcesVerify {
                        Button { verifySheet = t } label: { PillButtonLabel(title: "去验证", small: true) }
                        Button { retrySources() } label: { MiniButtonLabel(title: "重试") }
                    } else {
                        Button { retrySources() } label: { PillButtonLabel(title: "重试", small: true) }
                    }
                }
                .buttonStyle(PressScale())
                .padding(.horizontal, DS.Space.page).padding(.top, 10)
                .sheet(item: $verifySheet) { t in SiteVerifySheet(target: t, onDone: retrySources) }
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: sourceCols), spacing: 8) {
                    ForEach(0..<sourceCols, id: \.self) { _ in ShimmerBlock().frame(height: 52) }
                }.padding(.horizontal, DS.Space.page)
            }
        } else {
            let current = SitePrefs.preferredStream[series.id] ?? sources.first?.id
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: sourceCols), spacing: 8) {
                ForEach(sources) { s in
                    let on = s.id == current
                    NavigationLink(value: Route.play(series, 0)) {
                        let protoLabel: String = {
                            if s.kind == .hls || s.kind == .hlsAES { return "HLS" }
                            let f = (s.format ?? "").lowercased()
                            if f.contains("flv") { return "FLV" }
                            if f.contains("mp2t") || f == "ts" || f.contains("mpegts") { return "TS" }
                            if f.contains("dash") { return "DASH" }
                            return series.source.isLivePlugin ? "直播流" : "MP4"
                        }()
                        VStack(spacing: 3) {
                            Text(s.quality ?? "默认").dsFont(15, .semibold, relativeTo: .subheadline).lineLimit(1).minimumScaleFactor(0.8)
                            Text(protoLabel).font(.stv(11))
                                .foregroundStyle(on ? STVTheme.accent.opacity(0.85) : STVTheme.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(on ? STVTheme.accentSoft : STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                                .strokeBorder(on ? STVTheme.accentLine : STVTheme.hairline, lineWidth: on ? 1.1 : 0.6)
                        }
                        .foregroundStyle(on ? STVTheme.accent : STVTheme.text)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScale(scale: 0.97))
                    .simultaneousGesture(TapGesture().onEnded { SitePrefs.preferredStream[series.id] = s.id })
                }
            }
            .padding(.horizontal, DS.Space.page)
        }
    }

    private var sourceCols: Int {
        LayoutMetrics.columns(containerWidth: detailGridWidth, target: 110,
                              spacing: 8, minCols: 3, maxCols: 8)
    }

    private func retrySources() {
        guard let d = detail else { return }
        CFSolver.shared.resetCooldown()
        if let pid = series.source.pluginID { PluginVerifyHost.shared.clearCooldown(for: pid) }
        sourcesError = nil
        sourcesVerify = nil
        Task { await loadSources(d) }
    }

    private func loadSources(_ d: HGSeriesDetail) async {
        sourcesGeneration += 1
        let gen = sourcesGeneration
        let target = series
        let targetLineID = lineID
        guard let ep = episodes(d).first else {
            // 无集数不再永久骨架：显形说明 + 重试（retrySources 会重新走这里）。
            sources = []
            sourcesError = "还没有集数，无法解析播放源"
            sourcesVerify = nil
            return
        }
        do {
            let r = try await Catalog.resolve(target, ep)
            guard gen == sourcesGeneration, series.id == target.id, lineID == targetLineID else { return }
            sources = r.streams
            sourcesError = r.streams.isEmpty ? (r.err ?? "还没有可用播放源") : nil
            sourcesVerify = nil
        } catch {
            guard gen == sourcesGeneration, series.id == target.id, lineID == targetLineID else { return }
            sourcesError = userMessage(error)
            sourcesVerify = error.verifyTarget
        }
    }

    /// `系列` shelf: DS.Poster.standard posters, the current season ringed in accent with a 当前 badge.
    @ViewBuilder private func relatedShelf(_ items: [HGSeries], currentId: String, title: String = "同系列剧集", note: String? = nil, searchSeries: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            DSSectionHeader(title: title, note: note ?? "共 \(items.count) 季", inset: DS.Space.page) {
                if searchSeries {
                    NavigationLink(value: Route.globalSearch(SeasonParser.parse(detail?.title ?? series.title).base, source: series.source)) {
                        MoreLabel(title: "搜全系列", icon: "magnifyingglass")
                    }
                    .accessibilityIdentifier("detail.series.search")
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(items) { s in
                        let on = s.seriesId == currentId
                        if on { relatedPoster(s, current: true, label: searchSeries ? SeasonStore.label(s, in: items) : nil) }
                        else {
                            NavigationLink(value: Route.series(s)) { relatedPoster(s, current: false, label: searchSeries ? SeasonStore.label(s, in: items) : nil) }
                                .buttonStyle(PressScale(scale: 0.97))
                        }
                    }
                }
                .padding(.horizontal, DS.Space.page).padding(.top, 4)
            }
        }
    }

    private func relatedPoster(_ s: HGSeries, current: Bool, label: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            CoverView(url: s.cover, corner: DS.Radius.md, maxPixelSize: CoverPixels.poster)
                .dsPosterFrame(DS.Poster.standard)
                .continuityZoomSource(s.id, in: ns)
                .overlay(alignment: .topLeading) {
                    if current {
                        Text("当前").font(.stv(11, weight: .bold)).foregroundStyle(STVTheme.onAccent)
                            .padding(.horizontal, 6).frame(height: 18)
                            .background(STVTheme.accent, in: RoundedRectangle(cornerRadius: DS.Radius.xs, style: .continuous))
                            .padding(6)
                    }
                }
                .background {
                    if current {
                        RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous).strokeBorder(STVTheme.accent, lineWidth: 2).padding(-4)
                    }
                }
            Text(s.title).font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.text).lineLimit(1).padding(.top, 8)
            Text([label, s.episodeCount > 0 ? "\(s.episodeCount) 集" : nil].compactMap { $0 }.joined(separator: " · "))
                .font(.stv(11)).foregroundStyle(STVTheme.secondary).lineLimit(1).padding(.top, 2)
        }
        .frame(width: DS.Poster.standard.width, alignment: .leading)
    }

    /// Once per loaded detail: remembered line, episode naming, resume group.
    private func settle() {
        guard let d = detail else { return }
        if lineID == nil, let id = PlayLinePrefs.preferred(series), d.lines.contains(where: { $0.id == id }) { lineID = id }
        namedEpisodes = (series.source.isLongVideo || d.isLive) && EpisodeGroups.named(episodes(d))
        selectResumeGroup()
    }

    private func selectResumeGroup() {
        guard let d = detail, let r = LibraryStore.shared.progress(for: series) else { return }
        let ranges = EpisodeGroups.ranges(total: episodes(d).count, groupLimit: epGroupLimit)
        // 续播段按集号定位（换线路/换源后旧 index 不对应当前集列表）。
        guard let resume = EpisodeResume.index(in: episodes(d), progress: r) else { return }
        if let i = ranges.firstIndex(where: { resume >= $0.start && resume <= $0.end }) {
            group = i
        }
    }

    private var availableSwitchTargets: [DramaSource] {
        guard !series.source.isLivePlugin, detail?.isLive != true else { return [] }
        return SourceGate.shared.vodSwitchSources.filter { $0 != series.source }
    }

    private var canSwitchSource: Bool {
        !availableSwitchTargets.isEmpty
    }

    private func switchToSourceSeries(_ target: HGSeries) {
        // 换源是迁移不是复制：进度+收藏搬到目标并删旧条目（含墓碑同步），见 LibraryStore.migrate。
        LibraryStore.shared.migrate(from: series, to: target)
        showSwitchSource = false
        loadGeneration += 1
        sourcesGeneration += 1
        activeSeriesOverride = target
        detail = nil
        error = nil
        group = 0
        lineID = nil
        namedEpisodes = false
        seasons = []
        sources = []
        sourcesError = nil
        sourcesVerify = nil
        nestedLoadingMore = false
        nestedLoadError = nil
        Task { await load() }
    }

    private func load() async {
        nestedLoadingMore = false
        nestedLoadError = nil
        loadGeneration += 1
        let gen = loadGeneration
        let target = series
        do {
            let d = try await Catalog.detail(target)
            guard gen == loadGeneration, series.id == target.id else { return }
            detail = d
            error = nil
            settle()
            if Catalog.effectiveSource(for: target.source) == .hongguo {
                let i = EpisodeResume.index(in: d.episodes, progress: LibraryStore.shared.progress(for: target)) ?? 0
                if d.episodes.indices.contains(i) { HongguoClient.shared.prefetch(vids: [d.episodes[i].vid]) }
                if let e = await Catalog.enriched(target, d), gen == loadGeneration, detail?.seriesId == e.seriesId { detail = e }
            }
        } catch {
            if gen == loadGeneration, series.id == target.id { self.error = error }
        }
    }

    private func loadMoreNested() {
        guard !nestedLoadingMore, let current = detail, current.nestedHasMore else { return }
        let sid = current.seriesId
        let targetSeries = series
        nestedLoadingMore = true
        nestedLoadError = nil
        Task {
            do {
                let updated = try await Catalog.detailNextPage(targetSeries, current: current)
                if detail?.seriesId == sid {
                    detail = updated
                }
            } catch {
                if detail?.seriesId == sid {
                    nestedLoadError = userMessage(error)
                }
            }
            if detail?.seriesId == sid {
                nestedLoadingMore = false
            }
        }
    }
}

// MARK: - Editorial Header Badges & Metrics

/// 纯展示徽章：换源只走操作区的「换源」按钮一处，不再徽章也能点。
private struct DetailSourceBadge: View {
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(STVTheme.accent).frame(width: 5, height: 5)
            Text(text).font(.stv(11, weight: .semibold)).lineLimit(1)
        }
        .foregroundStyle(STVTheme.accent)
        .padding(.horizontal, DS.Space.sm)
        .frame(height: 22)
        .background(STVTheme.accentSoft, in: Capsule())
        .overlay(Capsule().strokeBorder(STVTheme.accentLine.opacity(0.45), lineWidth: 0.6))
        .accessibilityIdentifier("detail.sourceBadge")
    }
}

private struct DetailSwitchSourceButton: View {
    var size: CGFloat = 50
    var floating: Bool = false
    var id = "detail.switchSource"
    let action: () -> Void

    var body: some View {
        Button {
            DS.tick()
            action()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.stv(14, weight: .semibold))
                Text("换源")
                    .font(.stv(DS.FontSize.chip, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(STVTheme.text)
            .padding(.horizontal, DS.Space.page)
            .frame(height: size)
            .ymControlSurface(Capsule(style: .continuous), floating: floating)
            .contentShape(Capsule())
        }
        .buttonStyle(GlassPress())
        .accessibilityLabel("换源")
        .accessibilityIdentifier(id)
    }
}

private struct DetailSourceSwitchSheet: View {
    let currentSeries: HGSeries
    let currentTitle: String
    let currentEpisodeCount: Int
    let onSelect: (HGSeries) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var loading = true
    @State private var candidates: [HGSeries] = []
    @State private var searchedCount = 0
    @State private var totalSources = 0
    @State private var eligibleSources = 0

    private func sourceLabel(_ s: DramaSource) -> String {
        SourceGate.shared.displayLabel(for: "site:" + s.rawValue, fallback: s.label)
    }

    private func matchTier(for item: HGSeries, targetNorm: String) -> Int {
        guard !targetNorm.isEmpty else { return 2 }
        let candNorm = SearchResultGrouper.normalizeTitle(item.title)
        if candNorm == targetNorm { return 0 }
        if min(candNorm.count, targetNorm.count) >= 2 &&
            (candNorm.contains(targetNorm) || targetNorm.contains(candNorm)) {
            return 1
        }
        return 2
    }

    var body: some View {
        AppModalContainer(
            "换源",
            subtitle: loading
                ? "正在搜索其他片源（\(searchedCount)/\(max(totalSources, 1))）…"
                : "当前：\(sourceLabel(currentSeries.source)) · \(searchedSummary) · 找到 \(candidates.count) 个候选",
            onClose: { dismiss() }
        ) {
            Group {
                if loading && candidates.isEmpty {
                    DSLoading(label: "正在并发搜索「\(currentTitle)」…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.vertical, 48)
                } else if candidates.isEmpty {
                    DSEmptyState(
                        "其他片源还没有同名结果",
                        systemImage: "arrow.triangle.2.circlepath",
                        message: "\(searchedSummary)，未找到「\(currentTitle)」的同名结果。"
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.vertical, 36)
                } else {
                    let targetNorm = SearchResultGrouper.normalizeTitle(currentTitle)
                    ScrollView {
                        LazyVStack(spacing: DS.Space.s10) {
                            ForEach(candidates, id: \.id) { item in
                                let tier = matchTier(for: item, targetNorm: targetNorm)
                                let extraEps = (currentEpisodeCount > 0 && item.episodeCount > currentEpisodeCount)
                                    ? (item.episodeCount - currentEpisodeCount)
                                    : 0
                                Button {
                                    DS.tick()
                                    onSelect(item)
                                } label: {
                                    HStack(spacing: 12) {
                                        CoverView(url: item.cover, corner: DS.Radius.md, maxPixelSize: CoverPixels.thumb)
                                            .dsPosterFrame(DS.Poster.thumb)
                                        VStack(alignment: .leading, spacing: 5) {
                                            HStack(spacing: 6) {
                                                Text(sourceLabel(item.source))
                                                    .font(.stv(11, weight: .bold))
                                                    .foregroundStyle(STVTheme.accent)
                                                    .padding(.horizontal, DS.Space.sm)
                                                    .frame(height: 20)
                                                    .background(STVTheme.accentSoft, in: Capsule())
                                                if extraEps > 0 {
                                                    Text("多 \(extraEps) 集")
                                                        .font(.stv(11, weight: .bold))
                                                        .foregroundStyle(STVTheme.onAccent)
                                                        .padding(.horizontal, DS.Space.sm)
                                                        .frame(height: 20)
                                                        .background(STVTheme.accent, in: Capsule())
                                                } else if tier == 0 {
                                                    Text("同名")
                                                        .font(.stv(11, weight: .semibold))
                                                        .foregroundStyle(STVTheme.secondary)
                                                        .padding(.horizontal, 6)
                                                        .frame(height: 20)
                                                        .background(STVTheme.glass, in: Capsule())
                                                }
                                            }
                                            Text(item.title)
                                                .dsFont(15, .semibold, relativeTo: .subheadline)
                                                .foregroundStyle(STVTheme.text)
                                                .lineLimit(1)
                                            let metaParts = [
                                                item.episodeCount > 0 ? "共 \(item.episodeCount) 集" : nil,
                                                item.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                                                item.author?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                                            ].compactMap { $0 }
                                            if !metaParts.isEmpty {
                                                Text(metaParts.joined(separator: " · "))
                                                    .dsFont(12, relativeTo: .caption)
                                                    .foregroundStyle(STVTheme.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer(minLength: 4)
                                        Image(systemName: "chevron.right")
                                            .font(.stv(DS.FontSize.chipSmall, weight: .semibold))
                                            .foregroundStyle(STVTheme.tertiary)
                                    }
                                    .padding(12)
                                    .dsCard(DS.Radius.lg)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                                            .strokeBorder(STVTheme.hairline, lineWidth: 0.7)
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(PressScale(scale: 0.98))
                            }
                        }
                        .padding(.horizontal, DS.Space.page)
                        .padding(.vertical, 10)
                    }
                }
            }
            .task(id: currentSeries.id) {
                await runSearch()
            }
        }
    }

    /// 实际搜了几个源写清楚：只搜前 12 个时不冒充搜了全部已启用源。
    private var searchedSummary: String {
        eligibleSources > totalSources
            ? "已搜前 \(totalSources) 个（共 \(eligibleSources) 个已启用）"
            : "已搜 \(totalSources) 个已启用片源"
    }

    private func runSearch() async {
        let kw = currentTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let eligible = SourceGate.shared.vodSwitchSources
            .filter { $0 != currentSeries.source }
        let targets = Array(eligible.prefix(12))
        eligibleSources = eligible.count
        totalSources = targets.count
        searchedCount = 0
        guard !kw.isEmpty, !targets.isEmpty else {
            loading = false
            candidates = []
            return
        }
        loading = true
        let targetNorm = SearchResultGrouper.normalizeTitle(kw)
        await withTaskGroup(of: [HGSeries].self) { group in
            for src in targets {
                group.addTask {
                    if src.pluginID != nil {
                        return (try? await JSVideoProvider(source: src).search(kw, page: 1, cursor: nil).items) ?? []
                    } else if let p = Sites.provider(src) {
                        return (try? await p.search(kw, page: 1).items) ?? []
                    }
                    return []
                }
            }
            var collected: [HGSeries] = []
            var seen = Set<String>()
            for await batch in group {
                searchedCount += 1
                for item in batch where item.id != currentSeries.id && seen.insert(item.id).inserted {
                    collected.append(item)
                }
                let ranked = collected.sorted { a, b in
                    let ta = matchTier(for: a, targetNorm: targetNorm)
                    let tb = matchTier(for: b, targetNorm: targetNorm)
                    if ta != tb { return ta < tb }
                    if a.episodeCount != b.episodeCount { return a.episodeCount > b.episodeCount }
                    return false
                }
                // 只留同名/标题包含的候选；无同名就空状态，不拿无关结果凑数。
                candidates = Array(ranked.filter { matchTier(for: $0, targetNorm: targetNorm) <= 1 }.prefix(24))
            }
        }
        loading = false
    }
}

/// Borderless inline metrics strip replacing the old 1/3-width lopsided stats card (0 height when empty).
private struct DetailInlineStats: View {
    let detail: HGSeriesDetail

    private struct Metric {
        let icon: String?
        let tint: Color
        let value: String
        let unit: String
    }

    private var metrics: [Metric] {
        var out: [Metric] = []
        if detail.rating > 0 {
            out.append(Metric(icon: "star.fill", tint: STVTheme.gold, value: String(format: "%.1f", detail.rating), unit: "分"))
        }
        if !detail.hotText.isEmpty {
            out.append(Metric(icon: "flame.fill", tint: STVTheme.accentWarm, value: DS.spaced(detail.hotText), unit: "热度"))
        }
        if detail.favoriteCount > 0 {
            out.append(Metric(icon: nil, tint: STVTheme.secondary, value: DS.count(detail.favoriteCount), unit: "收藏"))
        }
        return out
    }

    var body: some View {
        let items = metrics
        if !items.isEmpty {
            HStack(spacing: DS.Space.s10) {
                ForEach(Array(items.enumerated()), id: \.offset) { idx, m in
                    if idx > 0 {
                        Rectangle().fill(STVTheme.hairline).frame(width: 1, height: 11)
                    }
                    HStack(spacing: 3) {
                        if let icon = m.icon {
                            Image(systemName: icon).font(.stv(11, weight: .bold)).foregroundStyle(m.tint)
                        }
                        Text(m.value).font(.stv(13, weight: .bold).monospacedDigit()).foregroundStyle(STVTheme.text)
                        Text(m.unit).font(.stv(DS.FontSize.footnote)).foregroundStyle(STVTheme.secondary)
                    }
                    .lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("detail.stats")
        }
    }
}

// MARK: - Leaves Observing LibraryStore
// Playback writes progress every few seconds; only these leaf views re-render.

private struct RichNestedListView: View {
    var containerWidth: CGFloat = 358
    let items: [HGSeries]
    var total: Int = 0
    var hasMore: Bool = false
    var loadingMore: Bool = false
    var loadError: String? = nil
    var onLoadMore: () -> Void = {}
    @State private var gridMode: Bool = true
    @Environment(\.layoutMetrics) private var layout

    private var displayTotal: Int { max(total, items.count) }

    private var badgeText: String {
        if hasMore && displayTotal > items.count {
            return "已加载 \(items.count) / 共 \(displayTotal) 部"
        }
        return "共 \(displayTotal) 部"
    }

    private var prefersLandscape: Bool {
        let sample = items.prefix(8)
        let landscapeCount = sample.filter { $0.isLandscapeCover || $0.source.isLongVideo }.count
        return landscapeCount >= max(1, (sample.count + 1) / 2)
    }

    private func maybeTriggerLoadMore(index: Int) {
        guard hasMore, !loadingMore, loadError == nil else { return }
        if index >= max(0, items.count - 4) {
            onLoadMore()
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("作品列表")
                    .dsFont(17, .bold, relativeTo: .headline)
                    .foregroundStyle(STVTheme.text)
                Text(badgeText)
                    .dsFont(12, .semibold, relativeTo: .caption)
                    .foregroundStyle(STVTheme.secondary)
                    .padding(.horizontal, DS.Space.sm).padding(.vertical, 3.5)
                    .background(STVTheme.glass, in: Capsule())
                Spacer(minLength: 0)
                Button {
                    DS.tick()
                    withAnimation(DS.select) { gridMode.toggle() }
                } label: {
                    Image(systemName: gridMode ? "list.bullet" : "square.grid.2x2")
                        .font(.stv(14, weight: .semibold))
                        .foregroundStyle(STVTheme.secondary)
                        .frame(width: 34, height: 34)
                        .background(STVTheme.glass, in: Circle())
                }
                .buttonStyle(PressScale())
                .accessibilityLabel(gridMode ? "切换为列表视图" : "切换为海报网格视图")
            }

            if gridMode {
                let isWide = prefersLandscape
                // 列数按详情容器宽反推（竖 132 / 横 240），双栏右栏不按窗口算。
                let colsCount = LayoutMetrics.columns(
                    containerWidth: containerWidth,
                    target: isWide ? DS.Poster.Wide.gridTargetWidth : DS.Poster.standard.width,
                    spacing: 12, minCols: isWide ? 2 : 3)
                let cols = Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: colsCount)
                LazyVGrid(columns: cols, spacing: 16) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                        NavigationLink(value: Route.series(item)) {
                            VStack(alignment: .leading, spacing: 6) {
                                let sub = item.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                                let meta = sub.isEmpty ? Fmt.meta(item) : sub
                                let badge = meta.components(separatedBy: "·").first?.trimmingCharacters(in: .whitespaces) ?? ""
                                ZStack(alignment: .bottomTrailing) {
                                    CoverView(
                                        url: item.cover,
                                        corner: DS.Radius.md,
                                        maxPixelSize: CoverPixels.wide,
                                        fallback: item.cover
                                    )
                                    .aspectRatio(isWide ? DS.Poster.wideAspect : DS.Poster.aspect, contentMode: .fit)
                                    .frame(maxWidth: .infinity)
                                    if !badge.isEmpty && badge.count <= 12 {
                                        Text(badge)
                                            .font(.stv(11, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 6).padding(.vertical, 2.5)
                                            .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: DS.Radius.xs, style: .continuous))
                                            .padding(6)
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous).strokeBorder(STVTheme.cardBorder, lineWidth: 0.6))

                                Text(item.title)
                                    .dsFont(DS.FontSize.chip, .semibold, relativeTo: .subheadline)
                                    .foregroundStyle(STVTheme.text)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)

                                if !meta.isEmpty {
                                    Text(meta)
                                        .dsFont(DS.FontSize.footnote, relativeTo: .caption)
                                        .foregroundStyle(STVTheme.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressScale(scale: 0.98))
                        .onAppear { maybeTriggerLoadMore(index: idx) }
                    }
                }
            } else {
                LazyVStack(spacing: DS.Space.s10) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                        NavigationLink(value: Route.series(item)) {
                            HStack(alignment: .center, spacing: 12) {
                                if !item.cover.isEmpty {
                                    CoverView(url: item.cover, corner: DS.Radius.md, maxPixelSize: CoverPixels.wide, fallback: item.cover)
                                        .dsPosterFrame(DS.Poster.Wide.thumb)
                                }
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(item.title)
                                        .dsFont(15, .semibold, relativeTo: .subheadline)
                                        .foregroundStyle(STVTheme.text)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    let sub = item.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                                    let meta = sub.isEmpty ? Fmt.meta(item) : sub
                                    if !meta.isEmpty {
                                        Text(meta)
                                            .dsFont(12, relativeTo: .caption)
                                            .foregroundStyle(STVTheme.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(10)
                            .dsCard(DS.Radius.lg)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressScale(scale: 0.985))
                        .onAppear { maybeTriggerLoadMore(index: idx) }
                    }
                }
            }

            if loadingMore {
                HStack(spacing: 8) {
                    DSSpinner(size: 16)
                    Text("正在加载更多…")
                        .dsFont(DS.FontSize.chipSmall, .medium, relativeTo: .caption)
                        .foregroundStyle(STVTheme.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            } else if let loadError, hasMore {
                Button {
                    DS.tick()
                    onLoadMore()
                } label: {
                    Text("\(loadError) · 点击重试")
                        .dsFont(DS.FontSize.chipSmall, .semibold, relativeTo: .caption)
                        .foregroundStyle(STVTheme.secondary)
                        .padding(.horizontal, DS.Space.page).padding(.vertical, 8)
                        .background(STVTheme.glass, in: Capsule())
                }
                .buttonStyle(PressScale())
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            } else if hasMore {
                Button {
                    DS.tick()
                    onLoadMore()
                } label: {
                    Text("加载更多")
                        .dsFont(DS.FontSize.chipSmall, .semibold, relativeTo: .caption)
                        .foregroundStyle(STVTheme.accent)
                        .padding(.horizontal, DS.Space.page).padding(.vertical, 8)
                        .background(STVTheme.accentSoft, in: Capsule())
                }
                .buttonStyle(PressScale())
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .onAppear { onLoadMore() }
            } else if items.count > 24 {
                Text("已加载全部 \(items.count) 部")
                    .dsFont(12, relativeTo: .caption)
                    .foregroundStyle(STVTheme.tertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
        }
        .padding(.horizontal, DS.Space.page)
    }
}

private struct RichDetailBlocksView: View {
    let blocks: [HGDetailBlock]
    let fallbackPoster: String
    var prefersDirect: Bool = false
    let onTapImage: (String) -> Void
    let onTapVideo: (HGDetailBlock) -> Void
    @State private var activeInlinePlayerID: String? = nil

    private enum RenderItem: Identifiable {
        case single(HGDetailBlock)
        case videoGroup(id: String, variants: [HGDetailBlock])
        var id: String {
            switch self {
            case .single(let b): return b.id
            case .videoGroup(let id, _): return id
            }
        }
    }

    /// Merges consecutive `.video` blocks sharing the same poster (e.g. HLS / H265 / MP4 lines of one clip)
    /// into a single inline player with line switcher, while keeping distinct clips separate.
    private var renderItems: [RenderItem] {
        var out: [RenderItem] = []
        var i = 0
        while i < blocks.count {
            let blk = blocks[i]
            if case .video(_, _, let poster, _, _) = blk.kind {
                var group = [blk]
                var j = i + 1
                while j < blocks.count {
                    if case .video(_, _, let nextPoster, _, _) = blocks[j].kind, nextPoster == poster {
                        group.append(blocks[j])
                        j += 1
                    } else {
                        break
                    }
                }
                out.append(.videoGroup(id: "vg-\(blk.id)", variants: group))
                i = j
            } else {
                out.append(.single(blk))
                i += 1
            }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s14) {
            ForEach(renderItems) { item in
                switch item {
                case .videoGroup(let groupID, let variants):
                    InlineBlockVideoPlayer(
                        groupID: groupID,
                        variants: variants,
                        fallbackPoster: fallbackPoster,
                        prefersDirect: prefersDirect,
                        activePlayerID: $activeInlinePlayerID,
                        onFullscreen: { blk in
                            activeInlinePlayerID = nil
                            onTapVideo(blk)
                        }
                    )
                case .single(let block):
                    switch block.kind {
                    case .text(let text, let heading):
                        Text(text)
                            .dsFont(heading ? 18 : 15, heading ? .bold : .regular, relativeTo: heading ? .headline : .body)
                            .foregroundStyle(heading ? STVTheme.text : STVTheme.secondary)
                            .lineSpacing(heading ? 3 : 6)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, heading ? 6 : 0)

                    case .image(let url, let caption):
                        VStack(alignment: .leading, spacing: 6) {
                            MangaPageImage(url: url, onTap: {
                                DS.tick()
                                onTapImage(url)
                            })
                                .id(url)
                                .frame(maxWidth: .infinity)
                                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous).strokeBorder(STVTheme.cardBorder, lineWidth: 0.6))
                            if let caption, !caption.isEmpty {
                                Text(caption)
                                    .dsFont(DS.FontSize.chipSmall, relativeTo: .caption)
                                    .foregroundStyle(STVTheme.tertiary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }

                    case .audio(let url, let format, let poster, let headers, let caption):
                        InlineBlockAudioPlayer(
                            blockID: block.id,
                            url: url,
                            format: format,
                            poster: poster ?? fallbackPoster,
                            headers: headers,
                            caption: caption,
                            prefersDirect: prefersDirect,
                            activePlayerID: $activeInlinePlayerID
                        )

                    case .video:
                        EmptyView()
                    }
                }
            }
        }
        .padding(.horizontal, DS.Space.page)
        .onDisappear { activeInlinePlayerID = nil }
    }
}

/// Inline 16:9 video player for rich detail blocks: stays on cover until tapped, then plays in-place
/// via LocalHLSProxy + AVPlayer with play/pause, seek, mute, line switcher, and fullscreen handoff.
private struct InlineBlockVideoPlayer: View {
    let groupID: String
    let variants: [HGDetailBlock]
    let fallbackPoster: String
    let prefersDirect: Bool
    @Binding var activePlayerID: String?
    let onFullscreen: (HGDetailBlock) -> Void

    @State private var selectedIndex: Int = 0
    @State private var player: AVPlayer? = nil
    @State private var proxyToken: String? = nil
    @State private var timeObserver: Any? = nil
    @State private var isPlaying: Bool = false
    @State private var isMuted: Bool = false
    @State private var isBuffering: Bool = false
    @State private var currentSec: Double = 0
    /// 进度滑杆草稿秒数：时间标签拖动实时跟随，seek 仍松手执行。
    @State private var scrubSec: Double?
    @State private var durationSec: Double = 0
    @State private var showControls: Bool = true
    @State private var errorMsg: String? = nil

    private var isActive: Bool { activePlayerID == groupID }
    private var currentBlock: HGDetailBlock { variants[min(selectedIndex, max(0, variants.count - 1))] }
    private var currentMeta: (url: String, format: String, poster: String?, headers: [String: String], caption: String?) {
        if case .video(let u, let fmt, let p, let h, let c) = currentBlock.kind {
            return (u, fmt, p, h, c)
        }
        return ("", "mp4", nil, [:], nil)
    }

    /// 投屏判定：HLS/直连预览经本地代理（127.0.0.1）播放，电视连不到，
    /// 明示不可投；直连无 header 源才露真正的 RoutePicker。
    private var airPlayBlocker: AirPlayBlocker? {
        if proxyToken != nil { return .localProxy }
        let meta = currentMeta
        let isHLS = meta.format.lowercased() == "hls" || meta.url.lowercased().contains(".m3u8")
        if player == nil, isHLS || prefersDirect { return .localProxy }
        return AirPlayBlocker.forStream(urlString: meta.url, headers: meta.headers,
                                        ready: player != nil)
    }

    private func lineLabel(for blk: HGDetailBlock, index: Int) -> String {
        if case .video(_, let fmt, _, _, let cap) = blk.kind {
            if let cap, !cap.isEmpty {
                let head = cap.components(separatedBy: "/").first?.trimmingCharacters(in: .whitespaces) ?? cap
                if !head.isEmpty && head.count <= 14 { return head }
            }
            return "\(fmt.uppercased()) \(index + 1)"
        }
        return "线路 \(index + 1)"
    }

    var body: some View {
        let meta = currentMeta
        let posterURL = (meta.poster?.isEmpty == false ? meta.poster! : fallbackPoster)
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                if isActive, let player {
                    InlineAVPlayerLayerView(player: player)
                        .background(Color.black)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.easeOut(duration: 0.18)) { showControls.toggle() }
                        }

                    if isBuffering {
                        DSSpinner(size: 24, tint: .white)
                    }
                    if let errorMsg {
                        VStack(spacing: 8) {
                            Text(errorMsg).font(.stv(DS.FontSize.chipSmall)).foregroundStyle(.white).multilineTextAlignment(.center)
                            HStack(spacing: DS.Space.s10) {
                                Button("重试") { startPlayback() }
                                    .font(.stv(12, weight: .semibold))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, DS.Space.md).padding(.vertical, 6)
                                    .background(.white, in: Capsule())
                                Button("全屏播放") { onFullscreen(currentBlock) }
                                    .font(.stv(12, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, DS.Space.md).padding(.vertical, 6)
                                    .background(.white.opacity(0.2), in: Capsule())
                            }
                        }
                        .padding(14)
                        .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                    }

                    if showControls && errorMsg == nil {
                        VStack {
                            HStack {
                                Text(meta.format.uppercased())
                                    .font(.stv(11, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, DS.Space.sm).padding(.vertical, 3)
                                    .background(.black.opacity(0.55), in: Capsule())
                                Spacer()
                                StreamAirPlayButton(blocker: airPlayBlocker, circle: true,
                                                    circleSize: 30, identifier: "detail.preview.airplay")
                                Button {
                                    isMuted.toggle()
                                    player.isMuted = isMuted
                                } label: {
                                    Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                        .font(.stv(13, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 30, height: 30)
                                        .background(.black.opacity(0.5), in: Circle())
                                }
                                Button {
                                    DS.tick()
                                    onFullscreen(currentBlock)
                                } label: {
                                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                                        .font(.stv(13, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 30, height: 30)
                                        .background(.black.opacity(0.5), in: Circle())
                                }
                            }
                            .padding(.horizontal, 10).padding(.top, 10)

                            Spacer()

                            HStack(spacing: DS.Space.s10) {
                                Button {
                                    if isPlaying {
                                        player.pause()
                                        isPlaying = false
                                    } else {
                                        player.play()
                                        isPlaying = true
                                    }
                                } label: {
                                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                        .font(.stv(15, weight: .bold))
                                        .foregroundStyle(.white)
                                        .frame(width: 30, height: 30)
                                }

                                Text(Fmt.clock(Int(scrubSec ?? currentSec)))
                                    .font(.stv(11, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.9))

                                ThrottledSlider(
                                    value: Binding(
                                        get: { durationSec > 0 ? min(currentSec, durationSec) : 0 },
                                        set: { v in
                                            currentSec = v
                                            player.seek(to: CMTime(seconds: v, preferredTimescale: 600))
                                        }
                                    ),
                                    range: 0...max(durationSec, 1),
                                    releaseOnly: true,
                                    onDraft: { scrubSec = $0 }
                                )
                                .tint(STVTheme.accent)

                                Text(Fmt.clock(Int(durationSec)))
                                    .font(.stv(11, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.75))
                            }
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .background(
                                LinearGradient(colors: [.clear, .black.opacity(0.72)], startPoint: .top, endPoint: .bottom)
                            )
                        }
                    }
                } else {
                    Button {
                        DS.tick()
                        activePlayerID = groupID
                        startPlayback()
                    } label: {
                        ZStack {
                            CoverView(url: posterURL, corner: DS.Radius.md, maxPixelSize: CoverPixels.hero)
                                .aspectRatio(DS.Poster.wideAspect, contentMode: .fit)
                                .frame(maxWidth: .infinity)
                            Color.black.opacity(0.28)
                            Image(systemName: "play.fill")
                                .font(.stv(20, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 56, height: 56)
                                .background(.ultraThinMaterial, in: Circle())
                                .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1))
                        }
                        .overlay(alignment: .topTrailing) {
                            let badge = variants.count > 1 ? "\(meta.format.uppercased()) · \(variants.count) 线路" : meta.format.uppercased()
                            Text(badge)
                                .font(.stv(11, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, DS.Space.sm).padding(.vertical, 3.5)
                                .background(.black.opacity(0.6), in: Capsule())
                                .padding(10)
                        }
                    }
                    .buttonStyle(PressScale(scale: 0.985))
                    .accessibilityLabel(meta.caption ?? "点击播放视频")
                }
            }
            .aspectRatio(DS.Poster.wideAspect, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous).strokeBorder(STVTheme.cardBorder, lineWidth: 0.8))

            if variants.count > 1 {
                HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(variants.enumerated()), id: \.offset) { idx, blk in
                            let on = idx == selectedIndex
                            Button {
                                guard idx != selectedIndex else { return }
                                DS.tick()
                                selectedIndex = idx
                                if isActive { startPlayback() }
                            } label: {
                                Text(lineLabel(for: blk, index: idx))
                                    .font(.stv(12, weight: on ? .semibold : .medium))
                                    .foregroundStyle(on ? STVTheme.onAccent : STVTheme.secondary)
                                    .padding(.horizontal, DS.Space.md).padding(.vertical, 5)
                                    .background(on ? STVTheme.accent : STVTheme.glass, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if !isActive {
                    StreamAirPlayButton(blocker: airPlayBlocker, circle: true,
                                        circleSize: 30, identifier: "detail.preview.airplay")
                }
                }
            } else {
                HStack(spacing: 8) {
                    if let cap = meta.caption, !cap.isEmpty {
                        Text(cap)
                            .dsFont(DS.FontSize.chipSmall, relativeTo: .caption)
                            .foregroundStyle(STVTheme.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Spacer(minLength: 0)
                    }
                    if !isActive {
                        StreamAirPlayButton(blocker: airPlayBlocker, circle: true,
                                            circleSize: 30, identifier: "detail.preview.airplay")
                    }
                }
            }
        }
        .compatOnChange(of: activePlayerID) { next in
            if next != groupID { teardown() }
        }
        .onDisappear { teardown() }
    }

    private func startPlayback() {
        teardown()
        let meta = currentMeta
        guard let rawURL = URL(string: meta.url) else {
            errorMsg = "视频地址无效"
            return
        }
        let isHLS = meta.format.lowercased() == "hls" || meta.url.lowercased().contains(".m3u8")
        var playURL = rawURL
        var assetOptions: [String: Any] = [:]
        if isHLS,
           let proxied = LocalHLSProxy.shared.playlistURL(meta.url, headers: meta.headers, strip: false, budget: 0, direct: prefersDirect),
           let pu = URL(string: proxied) {
            proxyToken = LocalHLSProxy.token(of: proxied)
            playURL = pu
        } else if prefersDirect,
                  let proxied = LocalHLSProxy.shared.mp4URL(meta.url, headers: meta.headers, budget: 0, direct: true),
                  let pu = URL(string: proxied) {
            proxyToken = LocalHLSProxy.token(of: proxied)
            playURL = pu
        } else if !meta.headers.isEmpty {
            assetOptions["AVURLAssetHTTPHeaderFieldsKey"] = meta.headers
        }

        let asset = AVURLAsset(url: playURL, options: assetOptions)
        let item = AVPlayerItem(asset: asset)
        let av = AVPlayer(playerItem: item)
        av.allowsExternalPlayback = true
        av.isMuted = isMuted
        self.player = av
        self.isBuffering = true
        self.errorMsg = nil
        self.showControls = true
        let obs = av.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.4, preferredTimescale: 600), queue: .main) { t in
            let sec = t.seconds
            if sec.isFinite && sec >= 0 { currentSec = sec }
            if let dur = av.currentItem?.duration.seconds, dur.isFinite && dur > 0 { durationSec = dur }
            isPlaying = av.timeControlStatus == .playing
            isBuffering = av.timeControlStatus == .waitingToPlayAtSpecifiedRate
            if av.currentItem?.status == .failed {
                errorMsg = av.currentItem?.error.map(userMessage) ?? "无法播放，可尝试切换线路或全屏播放"
                isBuffering = false
            }
        }
        self.timeObserver = obs
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        av.play()
        isPlaying = true
    }

    private func teardown() {
        if let obs = timeObserver, let p = player { p.removeTimeObserver(obs) }
        timeObserver = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        if let tok = proxyToken {
            LocalHLSProxy.shared.release(tok)
            proxyToken = nil
        }
        isPlaying = false
        isBuffering = false
        currentSec = 0
        durationSec = 0
        errorMsg = nil
    }
}

private struct InlineAVPlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> PlayerContainerView {
        let v = PlayerContainerView()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        return v
    }
    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        if uiView.playerLayer.player !== player { uiView.playerLayer.player = player }
    }
    final class PlayerContainerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

private struct InlineBlockAudioPlayer: View {
    let blockID: String
    let url: String
    let format: String
    let poster: String
    let headers: [String: String]
    let caption: String?
    let prefersDirect: Bool
    @Binding var activePlayerID: String?

    @State private var player: AVPlayer? = nil
    @State private var proxyToken: String? = nil
    @State private var timeObserver: Any? = nil
    @State private var isPlaying: Bool = false
    @State private var currentSec: Double = 0
    /// 进度滑杆草稿秒数：时间标签拖动实时跟随，seek 仍松手执行。
    @State private var scrubSec: Double?
    @State private var durationSec: Double = 0

    private var isActive: Bool { activePlayerID == blockID }

    var body: some View {
        HStack(spacing: 12) {
            Button {
                DS.tick()
                if isActive, let p = player {
                    if isPlaying { p.pause(); isPlaying = false } else { p.play(); isPlaying = true }
                } else {
                    activePlayerID = blockID
                    startAudio()
                }
            } label: {
                Image(systemName: (isActive && isPlaying) ? "pause.fill" : "play.fill")
                    .font(.stv(15, weight: .bold))
                    .foregroundStyle(STVTheme.onAccent)
                    .frame(width: 40, height: 40)
                    .background(STVTheme.accent, in: Circle())
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 4) {
                Text(caption?.isEmpty == false ? caption! : "音频 · \(format.uppercased())")
                    .dsFont(DS.FontSize.chip, .semibold, relativeTo: .subheadline)
                    .foregroundStyle(STVTheme.text)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Text(Fmt.clock(Int(scrubSec ?? currentSec)))
                        .font(.stv(11, design: .monospaced))
                        .foregroundStyle(STVTheme.tertiary)
                    ThrottledSlider(
                        value: Binding(
                            get: { durationSec > 0 ? min(currentSec, durationSec) : 0 },
                            set: { v in
                                currentSec = v
                                player?.seek(to: CMTime(seconds: v, preferredTimescale: 600))
                            }
                        ),
                        range: 0...max(durationSec, 1),
                        releaseOnly: true,
                        onDraft: { scrubSec = $0 }
                    )
                    .tint(STVTheme.accent)
                    Text(Fmt.clock(Int(durationSec)))
                        .font(.stv(11, design: .monospaced))
                        .foregroundStyle(STVTheme.tertiary)
                }
            }

            StreamAirPlayButton(
                blocker: proxyToken != nil
                    ? .localProxy
                    : AirPlayBlocker.forStream(urlString: url, headers: headers,
                                               ready: player != nil),
                circle: true, circleSize: 34, video: false,
                identifier: "detail.previewAudio.airplay")
        }
        .padding(12)
        .dsCard(DS.Radius.lg)
        .compatOnChange(of: activePlayerID) { next in
            if next != blockID { teardown() }
        }
        .onDisappear { teardown() }
    }

    private func startAudio() {
        teardown()
        guard let rawURL = URL(string: url) else { return }
        let isHLS = format.lowercased() == "hls" || url.lowercased().contains(".m3u8")
        var playURL = rawURL
        var opts: [String: Any] = [:]
        if isHLS,
           let proxied = LocalHLSProxy.shared.playlistURL(url, headers: headers, strip: false, budget: 0, direct: prefersDirect),
           let pu = URL(string: proxied) {
            proxyToken = LocalHLSProxy.token(of: proxied)
            playURL = pu
        } else if !headers.isEmpty {
            opts["AVURLAssetHTTPHeaderFieldsKey"] = headers
        }
        let av = AVPlayer(playerItem: AVPlayerItem(asset: AVURLAsset(url: playURL, options: opts)))
        av.allowsExternalPlayback = true
        player = av
        timeObserver = av.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.4, preferredTimescale: 600), queue: .main) { t in
            if t.seconds.isFinite && t.seconds >= 0 { currentSec = t.seconds }
            if let dur = av.currentItem?.duration.seconds, dur.isFinite && dur > 0 { durationSec = dur }
            isPlaying = av.timeControlStatus == .playing
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        av.play()
        isPlaying = true
    }

    private func teardown() {
        if let obs = timeObserver, let p = player { p.removeTimeObserver(obs) }
        timeObserver = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        if let tok = proxyToken { LocalHLSProxy.shared.release(tok); proxyToken = nil }
        isPlaying = false
        currentSec = 0
        durationSec = 0
    }
}

private struct RichBlockLightboxView: View {
    let images: [String]
    let onDismiss: () -> Void
    @State private var index: Int
    @State private var scale: CGFloat = 1.0

    init(images: [String], initialURL: String, onDismiss: @escaping () -> Void) {
        self.images = images
        self.onDismiss = onDismiss
        _index = State(initialValue: images.firstIndex(of: initialURL) ?? 0)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            TabView(selection: $index) {
                ForEach(Array(images.enumerated()), id: \.offset) { idx, imgURL in
                    CoverView(url: imgURL, corner: 0, maxPixelSize: CoverPixels.hero)
                        .scaledToFit()
                        .scaleEffect(idx == index ? scale : 1.0)
                        .gesture(
                            MagnificationGesture()
                                .onChanged { scale = min(max($0, 1.0), 4.0) }
                                .onEnded { _ in if scale < 1.05 { withAnimation(DS.select) { scale = 1.0 } } }
                        )
                        .onTapGesture(count: 2) {
                            withAnimation(DS.select) { scale = scale > 1.5 ? 1.0 : 2.2 }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .tag(idx)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .compatOnChange(of: index) { _ in scale = 1.0 }

            HStack {
                if images.count > 1 {
                    Text("\(index + 1) / \(images.count)")
                        .font(.stv(13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, DS.Space.md).padding(.vertical, 6)
                        .background(.black.opacity(0.55), in: Capsule())
                }
                Spacer()
                Button { onDismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.stv(15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(.black.opacity(0.6), in: Circle())
                }
                .buttonStyle(PressScale())
                .accessibilityLabel("关闭预览")
            }
            .padding(.horizontal, DS.Space.page)
            .padding(.top, 12)
        }
    }
}

/// Cinema primary CTA with embedded progress bar:
/// - Light Mode (both themes): harmonious brand accent fill (botanical olive in Doodle, Apple Blue in Liquid Glass)
///   with crisp white text so it never sits like a heavy black brick on light surfaces.
/// - Dark Mode: luminous white ink pill in Doodle, brand accent glass pill in Liquid Glass.
/// Primary reservation CTA for upcoming / unlaunched series (e.g. Hongguo next season):
/// syncs with the plugin's official bookshelf via `LibraryStore` and arms a local calendar reminder via `UpcomingNotifier`.
private struct DetailReserveButton: View {
    let series: HGSeries
    let detail: HGSeriesDetail
    var height: CGFloat = 50
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var notifier = UpcomingNotifier.shared
    @State private var toastMsg: String? = nil

    /// 预约态只看提醒本身：收藏了不等于预约（旧版收藏显示「已预约」，
    /// 点它还会把收藏一起取消）。
    private var reserved: Bool {
        notifier.isReserved(series.id)
    }

    private var buttonTitle: String {
        if reserved {
            if let date = detail.releaseDateLabel { return "已预约 · \(date)" }
            return "已预约上线提醒"
        } else {
            if let date = detail.releaseDateLabel { return "预约 · \(date)" }
            return "预约上线提醒"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                DS.tick()
                if reserved {
                    // 只取消提醒，收藏是用户独立状态，不连带删除。
                    notifier.cancel(series.id)
                    showToast("已取消预约上线提醒")
                } else {
                    if !library.isFavorite(series) { library.toggleFavorite(series) }
                    Task {
                        let msg = await notifier.reserve(series: series, releaseTime: detail.effectiveReleaseTime)
                        showToast(msg)
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: reserved ? "bell.badge.fill" : "bell.badge")
                        .font(.stv(15, weight: .bold))
                    Text(buttonTitle)
                        .font(.stv(15, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                .foregroundStyle(reserved ? STVTheme.accent : STVTheme.onAccent)
                .padding(.horizontal, DS.Space.page)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .background(
                    Capsule(style: .continuous)
                        .fill(reserved ? STVTheme.accentSoft : STVTheme.accent)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(reserved ? STVTheme.accentLine : Color.clear, lineWidth: 1)
                )
            }
            .buttonStyle(PressScale())
            .accessibilityLabel(reserved ? "取消预约上线提醒" : "预约上线提醒")

            if let toastMsg {
                Text(toastMsg)
                    .dsFont(12, relativeTo: .caption)
                    .foregroundStyle(STVTheme.secondary)
                    .transition(.opacity)
            }
        }
    }

    private func showToast(_ msg: String) {
        withAnimation(.easeOut(duration: 0.2)) { toastMsg = msg }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) {
            if toastMsg == msg {
                withAnimation(.easeOut(duration: 0.25)) { toastMsg = nil }
            }
        }
    }
}

private struct DetailPlayButton: View {
    let series: HGSeries
    let multi: Bool
    /// 当前线路集列表：续播下标按集号定位，不用旧 index（换线路/换源后 index 不对应）。
    var episodes: [HGEpisode] = []
    var height: CGFloat = 50
    var expand = true
    var floating = false
    var id: String? = nil
    var enabled = true
    @ObservedObject private var library = LibraryStore.shared
    @Environment(\.appVisualTheme) private var visualTheme

    private var resume: WatchProgress? { series.source.isLivePlugin ? nil : library.progress(for: series) }

    private var title: String {
        if series.source.isLivePlugin { return "观看直播" }
        guard let r = resume else { return "立即播放" }
        let safeEp = (series.episodeCount > 0 && r.episodeNumber > series.episodeCount) ? (r.episodeIndex + 1) : r.episodeNumber
        return series.source.isLongVideo && !multi ? "继续 " + Fmt.clock(Int(r.seconds)) : "继续看第 \(safeEp) 集"
    }

    private var subLabel: String? {
        guard let r = resume, expand else { return nil }
        let pct = Int((r.fraction * 100).rounded())
        guard pct >= 3 && pct < 99 else { return nil }
        return "\(pct)%"
    }

    var body: some View {
        let frac = resume?.fraction ?? 0
        // 播放按钮恒吃强调色（深浅色一致），不再深色用白底。
        let bgFill: Color = STVTheme.accent
        let fgColor: Color = STVTheme.onAccent
        let progTrack: Color = Color.white.opacity(0.28)
        let progFill: Color = Color.white

        NavigationLink(value: Route.play(series, EpisodeResume.index(in: episodes, progress: resume))) {
            let label = HStack(spacing: 8) {
                Image(systemName: "play.fill")
                    .font(.stv(13, weight: .bold))
                Text(title)
                    .font(.stv(15, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if let sub = subLabel {
                    Text(sub)
                        .font(.stv(12, weight: .semibold).monospacedDigit())
                        .opacity(0.76)
                }
            }
            .foregroundStyle(fgColor)
            .padding(.horizontal, DS.Space.page)
            .frame(maxWidth: expand ? .infinity : nil)
            .frame(height: height)
            .overlay(alignment: .bottomLeading) {
                if frac > 0.02 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            progTrack
                            progFill
                                .frame(width: geo.size.width * min(1, max(0.06, frac)))
                        }
                    }
                    .frame(height: 3.5)
                    .allowsHitTesting(false)
                }
            }
            .clipShape(Capsule())
            .contentShape(Capsule())

            if visualTheme == .liquidGlass && floating {
                label
                    .liquidGlassCapsule(tone: .tinted(bgFill), interactive: true)
                    .shadow(color: bgFill.opacity(0.24), radius: 10, y: 4)
            } else {
                label
                    .background(Capsule().fill(bgFill))
                    .shadow(
                        color: bgFill.opacity(0.24),
                        radius: floating ? 12 : 7,
                        y: floating ? 5 : 3
                    )
            }
        }
        .buttonStyle(PressScale(scale: 0.97))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .accessibilityIdentifier(id ?? "detail.play")
    }
}

/// Favorite button beside the primary Play CTA: labeled capsule inline, icon-only in the floating sticky bar.
private struct DetailHeart: View {
    let series: HGSeries
    var size: CGFloat = 50
    var floating: Bool = false
    var id = "detail.favorite"
    @ObservedObject private var library = LibraryStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let on = library.isFavorite(series)
        Button {
            DS.tick()
            withAnimation(DS.motion(DS.press, reduce: reduceMotion)) { library.toggleFavorite(series) }
        } label: {
            if floating {
                Image(systemName: on ? "heart.fill" : "heart")
                    .font(.stv(20, weight: .semibold))
                    .foregroundStyle(on ? STVTheme.favorite : STVTheme.text)
                    .compatSymbolReplace()
                    .frame(width: size, height: size)
                    .contentShape(Circle())
                    .background {
                        if on {
                            Circle().fill(STVTheme.favoriteSoft)
                                .overlay(Circle().strokeBorder(STVTheme.favoriteLine, lineWidth: 1.0))
                        }
                    }
                    .modifier(DetailHeartGround(on: on, floating: floating))
            } else {
                HStack(spacing: 5) {
                    Image(systemName: on ? "heart.fill" : "heart")
                        .font(.stv(15, weight: .semibold))
                        .compatSymbolReplace()
                    Text(on ? "已收藏" : "收藏")
                        .font(.stv(DS.FontSize.chip, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(on ? STVTheme.favorite : STVTheme.text)
                .padding(.horizontal, DS.Space.page)
                .frame(height: size)
                .contentShape(Capsule())
                .background {
                    if on {
                        Capsule().fill(STVTheme.favoriteSoft)
                            .overlay(Capsule().strokeBorder(STVTheme.favoriteLine, lineWidth: 1.0))
                    }
                }
                .modifier(DetailHeartGround(on: on, floating: floating))
            }
        }
        .buttonStyle(GlassPress())
        .accessibilityLabel(on ? "取消收藏" : "收藏")
        .accessibilityIdentifier(id)
    }
}

/// 未收藏时走玻璃面；已收藏时用 favoriteSoft 底（background 已画），不再叠玻璃。
private struct DetailHeartGround: ViewModifier {
    let on: Bool
    let floating: Bool
    func body(content: Content) -> some View {
        if on {
            content
        } else if floating {
            content.ymControlSurface(Circle(), floating: true)
        } else {
            content.ymControlSurface(Capsule(style: .continuous), floating: false)
        }
    }
}

/// Episode grid for one inline segment.
private struct DetailEpisodeGrid: View {
    let series: HGSeries
    let episodes: [HGEpisode]
    let range: EpisodeRange
    let ascending: Bool
    let named: Bool
    let columns: Int
    var onPick: ((Int) -> Void)? = nil
    @ObservedObject private var library = LibraryStore.shared

    var body: some View {
        EpisodeCells(
            series: series,
            episodes: episodes,
            range: range,
            ascending: ascending,
            named: named,
            columns: columns,
            resume: EpisodeResume.index(in: episodes, progress: library.progress(for: series)),
            onPick: onPick
        )
    }
}

private struct EpisodeCells: View {
    let series: HGSeries
    let episodes: [HGEpisode]
    let range: EpisodeRange
    let ascending: Bool
    let named: Bool
    let columns: Int
    let resume: Int?
    let onPick: ((Int) -> Void)?

    var body: some View {
        let order = ascending ? Array(range.start...range.end) : Array((range.start...range.end).reversed())
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
            ForEach(order, id: \.self) { i in
                if episodes.indices.contains(i) { cell(i, episodes[i]) }
            }
        }
    }

    @ViewBuilder private func cell(_ i: Int, _ e: HGEpisode) -> some View {
        // 只标当前续播集：没有逐集观看历史，跳看一集不能把前面全标成已看。
        let on = resume == i
        let label = cellLabel(e, on: on)
        if let onPick {
            Button { onPick(i) } label: { label }
                .buttonStyle(PressScale(scale: 0.94))
                .accessibilityLabel(named && !e.title.isEmpty ? e.title : "第 \(e.ep) 集")
                .accessibilityValue(on ? "上次看到" : "")
        } else {
            NavigationLink(value: Route.play(series, i)) { label }
                .buttonStyle(PressScale(scale: 0.94))
                .accessibilityLabel(named && !e.title.isEmpty ? e.title : "第 \(e.ep) 集")
                .accessibilityValue(on ? "上次看到" : "")
        }
    }

    private func cellLabel(_ e: HGEpisode, on: Bool) -> some View {
        Text(named && !e.title.isEmpty ? e.title : "\(e.ep)")
            .dsFont(named ? DS.FontSize.chipSmall : 15, on ? .bold : .semibold, relativeTo: .subheadline)
            .lineLimit(named ? 2 : 1)
            .minimumScaleFactor(0.8)
            .multilineTextAlignment(.center)
            // 当前续播集强调色实心，其余正常。
            .foregroundStyle(on ? STVTheme.onAccent : STVTheme.text)
            .padding(.horizontal, named ? 8 : 2)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(
                on ? STVTheme.accent : STVTheme.glass,
                in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                    .strokeBorder(on ? Color.clear : STVTheme.hairline, lineWidth: 0.6)
            }
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
    }
}

/// Poster shadow from a plain shape (the cover itself is never flattened for it).
private struct PosterLift: ViewModifier {
    let corner: CGFloat
    func body(content: Content) -> some View {
        content.background {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(Color.black.shadow(.drop(color: .black.opacity(0.34), radius: 14, y: 10)))
                .padding(1)
        }
    }
}

/// Artwork grows with the pull-down instead of leaving a gap above it.
private struct StretchyTop: ViewModifier {
    let height: CGFloat
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.visualEffect { c, p in
                let pull = max(0, p.frame(in: .named("detail")).minY)
                return c.scaleEffect(1 + pull / height, anchor: .bottom)
            }
        } else {
            content
        }
    }
}

/// Simulator screenshot host for the related-seasons shelf (`STV_DETAIL_SHOT=1`).
/// Set `STV_LIVE_SERIES=<seriesId>` to load a real franchise instead of mock data.
struct DetailRelatedShotHost: View {
    @State private var series = HGSeries(
        seriesId: "7000001", title: "霸总的秘密助理",
        cover: "https://picsum.photos/seed/stv1/600/900", episodeCount: 12)
    @State private var seed: HGSeriesDetail?
    @State private var loading = true
    var body: some View {
        NavigationStack {
            Group {
                if let seed {
                    DramaDetailView(series: series, seededDetail: seed)
                        .id(seed.seriesId + "-\(seed.relatedSeries.count)")
                } else if loading {
                    DSLoading(tint: .white).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    DramaDetailView(series: series, seededDetail: .previewDetail)
                }
            }
        }
        .preferredColorScheme(.dark)
        .background(STVTheme.bg)
        .task {
            let live = ProcessInfo.processInfo.environment["STV_LIVE_SERIES"] ?? ""
            if HongguoClient.looksSID(live), let d = try? await HongguoClient.shared.detail(seriesId: live) {
                series = HGSeries(seriesId: d.seriesId, title: d.title, cover: d.cover, episodeCount: max(d.totalEps, d.episodes.count))
                seed = d
            } else {
                seed = .previewDetail
            }
            loading = false
        }
    }
}

/// One-shot live probe: franchise landing for a known multi-season stick_id.
struct ResolveProbeHost: View {
    @State private var lines: [String] = ["probing…"]
    private var vid: String {
        let e = ProcessInfo.processInfo.environment["STV_PROBE_VID"] ?? ""
        return e.isEmpty ? "7683440834066271256" : e
    }
    var body: some View {
        ScrollView { Text(lines.joined(separator: "\n")).font(.stv(13, design: .monospaced)).padding() }
            .task { await run() }
    }
    private func run() async {
        var out: [String] = []
        let d = HGPlayerDevice.current()
        out.append("player device src=\(d.source ?? "?") did=\(d.deviceId) (len=\(d.deviceId.count))")
        do {
            let r = try await HongguoClient.shared.resolve(vid: vid)
            out.append("OK streams=\(r.streams.count) err=\(r.err ?? "nil") duration=\(r.duration.map(String.init(describing:)) ?? "nil")")
            NSLog("[HG] probe resolve OK streams=%d", r.streams.count)
        } catch {
            out.append("FAIL \(userMessage(error))")
            NSLog("[HG] probe resolve FAIL %@", error.localizedDescription)
        }
        lines = out
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("resolve-probe.txt")
        try? out.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        NSLog("[HG] probe wrote %@", url.path)
    }
}

struct RelatedProbeHost: View {
    @State private var text = "probing…"
    var body: some View {
        ScrollView {
            Text(text).font(.stv(12, design: .monospaced)).foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .background(Color.black)
        .task { await run() }
    }
    private func run() async {
        let sid = "7661844828728085528" // 被贬北凉… S1 from gateway tests
        var lines: [String] = ["stick_ids=" + sid]
        do {
            let items = try await HongguoClient.shared.seriesLanding(stickIds: sid)
            lines.append("landing count=\(items.count)")
            for s in items.prefix(20) {
                lines.append("\(s.seriesId) | \(s.title) | eps=\(s.episodeCount)")
            }
            let d = try await HongguoClient.shared.detail(seriesId: sid)
            lines.append("detail related=\(d.relatedSeries.count) title=\(d.title)")
            for s in d.relatedSeries.prefix(20) {
                lines.append("rel \(s.seriesId) | \(s.title)")
            }
        } catch {
            lines.append("ERR \(error)")
        }
        text = lines.joined(separator: "\n")
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("related-probe.txt")
        try? text.write(to: url, atomically: true, encoding: .utf8)
        lines.append("wrote \(url.path)")
        text = lines.joined(separator: "\n")
    }
}
