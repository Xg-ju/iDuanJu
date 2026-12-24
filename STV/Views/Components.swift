import SwiftUI

// MARK: Tabs

/// Action chips (tap = run, optional badge / ✕ remove), not a selection row — hence not ChipRow.
struct ChipFlow: View {
    let items: [String]
    var accent: (String) -> String? = { _ in nil }
    /// Non-nil → edit mode: each chip shows ✕ and tapping removes it (最近搜索单条删除).
    var onRemove: ((String) -> Void)? = nil
    let tap: (String) -> Void
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DS.Space.sm) {
                ForEach(items, id: \.self) { t in
                    Button { tap(t) } label: {
                        HStack(spacing: 4) {
                            Text(t).foregroundStyle(STVTheme.text)
                            if let a = accent(t) { Text(a).font(.stv(DS.FontSize.caption, weight: .bold)).foregroundStyle(STVTheme.accentWarm) }
                            if onRemove != nil {
                                Image(systemName: "xmark").font(.stv(9, weight: .bold)).foregroundStyle(STVTheme.tertiary)
                            }
                        }
                    }
                    .buttonStyle(ToneChipStyle(on: false))
                }
            }.padding(.horizontal, DS.Space.page)
        }
        .compatScrollBounceBasedOnSize(axes: .horizontal)
    }
}

// MARK: Rank numerals

enum RankStyle {
    static func color(_ r: Int) -> Color {
        switch r { case 1: Color(red: 1, green: 0.27, blue: 0.2); case 2: Color(red: 1, green: 0.55, blue: 0.15); case 3: Color(red: 1, green: 0.78, blue: 0.2); default: .white.opacity(0.85) }
    }
    static func tint(_ r: Int) -> Color {
        switch r {
        case 1: Color(red: 0.80, green: 0.14, blue: 0.22)
        case 2: Color(red: 0.18, green: 0.25, blue: 0.78)
        default: Color(red: 0.88, green: 0.32, blue: 0.18)
        }
    }
}

struct RankNumeral: View {
    let rank: Int
    var size: CGFloat = 17
    var body: some View {
        Text("\(rank)")
            .font(.stv(size, weight: .black, design: .rounded)).italic()
            .foregroundStyle(rank <= 3 ? RankStyle.color(rank) : STVTheme.tertiary)
            .frame(minWidth: size * 0.9)
    }
}

// MARK: Grid cell with big italic rank

struct NumberedPosterCell: View {
    let series: HGSeries
    let rank: Int?
    @Environment(\.zoomNS) private var ns
    var body: some View {
        NavigationLink(value: Route.series(series)) {
            DSPosterCard(
                variant: series.isLandscapeCover ? .landscape : .portrait,
                aspect: series.isLandscapeCover ? DS.Poster.wideAspect : DS.Poster.aspect,
                title: series.title,
                titleLines: series.isLandscapeCover ? 2 : 1,
                titleSize: 15,
                titleWeight: .medium
            ) {
                Color.clear
                    .overlay { CoverView(url: series.cover, corner: 0, maxPixelSize: series.isLandscapeCover ? CoverPixels.wide : CoverPixels.poster) }
                    .overlay(alignment: .bottom) {
                        LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom).allowsHitTesting(false)
                    }
                    .overlay(alignment: .topLeading) {
                        if let rank {
                            Text(String(format: "%02d", rank))
                                .font(.stv(24, weight: .black, design: .rounded)).italic()
                                .foregroundStyle(.white)
                                .shadow(color: rank <= 3 ? RankStyle.color(rank) : .black, radius: 0, x: 2, y: 2)
                                .padding(.leading, 5)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if series.isNew {
                            Text("新剧").font(.stv(DS.FontSize.caption, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: DS.Radius.xs)).padding(5)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        let m = Fmt.meta(series)
                        if !m.isEmpty {
                            Text(m).font(.stv(DS.FontSize.caption)).foregroundStyle(.white.opacity(0.9)).lineLimit(1)
                                .padding(.horizontal, 6).padding(.vertical, 4)
                        }
                    }
                    .zoomSource(series.id, ns)
            } coverOverlay: {
                EmptyView()
            } footer: {
                EmptyView()
            }
        }
        .buttonStyle(PressScale(scale: DS.Press.regular))
    }
}

struct NumberedGrid: View {
    let items: [HGSeries]
    var numbered = true
    var hasMore = false
    var loading = false
    var loadMore: () -> Void = {}
    @Environment(\.layoutMetrics) private var layout
    private var landscape: Bool { items.first?.isLandscapeCover ?? false }
    private var cols: [GridItem] { landscape ? layout.wideGridItems(spacing: DS.Space.s10) : layout.posterGridItems(spacing: DS.Space.s10) }
    var body: some View {
        // Three rows early, so the next page is usually there before the end of the list is.
        let trigger = items.dropLast(max(0, min(items.count - 1, cols.count * 3))).last?.id
        LazyVGrid(columns: cols, spacing: DS.Space.lg) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, s in
                NumberedPosterCell(series: s, rank: numbered ? i + 1 : nil)
                    .onAppear { if hasMore, !loading, s.id == trigger || i == items.count - 1 { loadMore() } }
            }
            if loading {
                // 骨架卡数按列数满两行（首屏）/ 一行（续拉），含副标题行。
                ForEach(0..<(items.isEmpty ? cols.count * 2 : cols.count), id: \.self) { _ in
                    DSSkeletonCard(aspect: landscape ? DS.Poster.wideAspect : DS.Poster.aspect)
                }
            }
        }
        .padding(.horizontal, layout.pagePadding)
        if !hasMore && !loading && !items.isEmpty {
            Text("没有更多了").font(.stv(DS.FontSize.footnote)).foregroundStyle(STVTheme.tertiary).frame(maxWidth: .infinity).padding()
        }
    }
}

struct SectionHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing
    var body: some View {
        DSSectionHeader(title: title) { trailing }
    }
}

extension SectionHeader where Trailing == EmptyView {
    init(title: String) { self.title = title; self.trailing = EmptyView() }
}
