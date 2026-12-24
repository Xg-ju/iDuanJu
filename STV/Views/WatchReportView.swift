import SwiftUI
import UIKit

// MARK: - 观影报告（月度 / 年度）
//
// 数据口径（诚实优先，现有存储能证明什么就报什么）：
// - 历史只有「每部剧一条最新进度」（LibraryStore.progress / continueWatching）：
//   集号、当前集秒数 / 时长、最近一次观看时间。没有逐集日志，也没有累计观看秒数。
//   因此「本月 / 今年」按最近一次观看时间落在周期内统计，报的是「周期内还在追的剧」，
//   不是周期内新增观看量；集数是各剧「看到的集号」合计，时长只能按
//   「前面集数 × 当前集时长 + 当前集已看秒数」估算并明确标注估算与覆盖范围。
// - 收藏时间来自 favoritesMeta.added；早期 / 云端合成时间戳没有真实日期，只计入累计、不计入新增。
// - 连续打卡是 AchievementCenter 的连续打开天数（当前值，不分周期）；成就按点亮日期落周期统计。

enum WatchReportPeriod: String, CaseIterable, Hashable {
    case month
    case year

    var title: String { self == .month ? "本月" : "今年" }

    func interval(now: Date, calendar: Calendar) -> DateInterval {
        calendar.dateInterval(of: self == .month ? .month : .year, for: now)
            ?? DateInterval(start: now, duration: 0)
    }

    func label(now: Date, calendar: Calendar) -> String {
        let year = calendar.component(.year, from: now)
        if self == .year { return "\(year) 年" }
        return "\(year) 年 \(calendar.component(.month, from: now)) 月"
    }
}

struct WatchReport {
    struct TagCount: Identifiable, Hashable {
        let tag: String
        let count: Int
        var id: String { tag }
    }

    struct Deepest: Identifiable, Hashable {
        let seriesID: String
        let title: String
        let episodeNumber: Int
        var id: String { seriesID }
    }

    let period: WatchReportPeriod
    let periodLabel: String
    /// 最近一次观看落在周期内的剧 / 视频部数。
    let seriesCount: Int
    /// 其中长视频（单集长片 / 直播等）部数，不计入集数合计。
    let longVideoCount: Int
    /// 非长视频各剧「看到的集号」合计。
    let episodeTotal: Int
    /// 估算观看秒数；没有任何一部有单集时长记录时为 nil（不编造）。
    let estimatedSeconds: Double?
    /// 估算覆盖到的部数（有单集时长记录的）。
    let estimateSeriesCount: Int
    /// 周期内至少在几天看过剧：按每部剧最近一次观看日去重，是下限。
    let activeDays: Int
    /// 周期内新增收藏数（有真实收藏时间的）。
    let newFavoriteCount: Int
    let totalFavoriteCount: Int
    /// 没有真实收藏时间的收藏数（早期记录 / 云端合成时间戳），只计入累计。
    let favoritesWithoutDate: Int
    /// 题材偏好：周期内历史 + 周期内新增收藏的标签计数，取前 5。
    let topTags: [TagCount]
    /// 参与题材统计且带标签的部数（分母）。
    let taggedSeriesCount: Int
    /// 追得最深的几部（按看到的集号）。
    let deepest: [Deepest]

    var isEmpty: Bool { seriesCount == 0 && newFavoriteCount == 0 }

    /// 「约 12.5 小时」/「约 45 分钟」；无估算数据时 nil。
    var estimatedDurationText: String? {
        guard let seconds = estimatedSeconds, seconds > 0 else { return nil }
        if seconds < 3600 {
            return "约 \(max(1, Int((seconds / 60).rounded()))) 分钟"
        }
        let hours = seconds / 3600
        if hours >= 100 { return "约 \(Int(hours.rounded())) 小时" }
        return String(format: "约 %.1f 小时", hours)
    }

    /// 纯统计函数：输入全部由调用方从现有存储取好，便于单测。
    /// - progress: 全部观看历史（调用方传 LibraryStore.continueWatching，已按可见来源过滤）
    /// - favorites: 全部可见收藏 + 各自的收藏时间（无真实时间传 nil）
    static func make(period: WatchReportPeriod,
                     now: Date,
                     calendar: Calendar,
                     progress: [WatchProgress],
                     favorites: [(series: HGSeries, addedAt: Date?)]) -> WatchReport {
        let interval = period.interval(now: now, calendar: calendar)
        func inPeriod(_ date: Date) -> Bool { date >= interval.start && date < interval.end }

        let periodProgress = progress.filter { inPeriod($0.updatedAt) }
        let longVideoCount = periodProgress.filter { $0.series.source.isLongVideo }.count
        let episodeTotal = periodProgress
            .filter { !$0.series.source.isLongVideo }
            .reduce(0) { $0 + max($1.episodeNumber, 0) }

        // 时长估算：只用有单集时长记录的剧，按顺序追剧假设
        // （前面每一集 ≈ 当前集时长且看完）。时长 / 秒数做有限性与上限钳制，防脏数据放大。
        var estimated: Double = 0
        var estimateCount = 0
        for p in periodProgress where p.duration.isFinite && p.duration > 0 {
            let episodeDuration = min(p.duration, 6 * 3600)
            let watchedInEpisode = p.seconds.isFinite ? min(max(p.seconds, 0), episodeDuration) : 0
            let episodesBefore = min(max(p.episodeNumber - 1, 0), 2000)
            estimated += Double(episodesBefore) * episodeDuration + watchedInEpisode
            estimateCount += 1
        }

        let activeDays = Set(periodProgress.map { calendar.startOfDay(for: $0.updatedAt) }).count

        // 收藏时间：合成时间戳（云端无时间时写入的近纪元小值）与缺失都算「无真实日期」。
        func realAddedAt(_ date: Date?) -> Date? {
            guard let date, date.timeIntervalSince1970 > 1_000_000_000 else { return nil }
            return date
        }
        let newFavorites = favorites.filter { realAddedAt($0.addedAt).map(inPeriod) ?? false }
        let favoritesWithoutDate = favorites.filter { realAddedAt($0.addedAt) == nil }.count

        // 题材：周期内历史 ∪ 周期内新增收藏，按剧去重、标签取并集，每部剧每个标签计 1。
        var tagsBySeries: [String: Set<String>] = [:]
        for series in periodProgress.map(\.series) + newFavorites.map(\.series) {
            let cleaned = series.tags
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && !$0.allSatisfy(\.isNumber) }
            tagsBySeries[series.id, default: []].formUnion(cleaned)
        }
        let tagged = tagsBySeries.values.filter { !$0.isEmpty }
        var tagCounts: [String: Int] = [:]
        for tags in tagged {
            for tag in tags { tagCounts[tag, default: 0] += 1 }
        }
        let topTags = tagCounts
            .map { TagCount(tag: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.tag < $1.tag }
            .prefix(5)

        let deepest = periodProgress
            .filter { !$0.series.source.isLongVideo && $0.episodeNumber > 0 }
            .sorted {
                $0.episodeNumber != $1.episodeNumber
                    ? $0.episodeNumber > $1.episodeNumber
                    : $0.updatedAt > $1.updatedAt
            }
            .prefix(3)
            .map { Deepest(seriesID: $0.series.id, title: $0.series.title, episodeNumber: $0.episodeNumber) }

        return WatchReport(
            period: period,
            periodLabel: period.label(now: now, calendar: calendar),
            seriesCount: periodProgress.count,
            longVideoCount: longVideoCount,
            episodeTotal: episodeTotal,
            estimatedSeconds: estimateCount > 0 ? estimated : nil,
            estimateSeriesCount: estimateCount,
            activeDays: activeDays,
            newFavoriteCount: newFavorites.count,
            totalFavoriteCount: favorites.count,
            favoritesWithoutDate: favoritesWithoutDate,
            topTags: Array(topTags),
            taggedSeriesCount: tagged.count,
            deepest: deepest
        )
    }
}

/// 从现有存储组装报告输入（历史 / 收藏 + 收藏时间）。
@MainActor
enum WatchReportSource {
    static func report(period: WatchReportPeriod, now: Date = Date()) -> WatchReport {
        let library = LibraryStore.shared
        let favorites = library.favorites.map { series in
            (series: series,
             addedAt: library.favoritesMeta.added[LibraryStore.portableSid(for: series)]
                .map { Date(timeIntervalSince1970: Double($0) / 1000) })
        }
        return WatchReport.make(period: period, now: now, calendar: .current,
                                progress: library.continueWatching, favorites: favorites)
    }
}

// MARK: - 我的页汇总卡（一行）

/// 账号卡与继续观看之间的独立汇总卡：本月一句话摘要，点进报告页。
struct WatchReportSummaryCard: View {
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var center = AchievementCenter.shared
    @ObservedObject private var profile = LocalProfileStore.shared

    var body: some View {
        let report = WatchReportSource.report(period: .month)
        NavigationLink(value: Route.watchReport) {
            // 紧凑一行：图标 + 标题 + 数据同行，高度约为原双行卡的一半。
            HStack(spacing: 8) {
                IconWell(systemName: "chart.bar.fill", size: 26)
                Text("观影报告").dsFont(15, .semibold, relativeTo: .headline).foregroundStyle(STVTheme.text)
                    .fixedSize(horizontal: true, vertical: false)
                Text(subtitle(report))
                    .dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.secondary)
                    .lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.stv(12, weight: .semibold)).foregroundStyle(STVTheme.tertiary)
            }
            .padding(.horizontal, DS.Space.page).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dsCard(DS.Radius.lg)
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        }
        .buttonStyle(PressScale(scale: 0.98))
        .padding(.horizontal, DS.Space.page)
        .accessibilityIdentifier("profile.watchReport")
    }

    /// 一行口径：本月作品数（最近观看在本月的部数）+ 累计看到集数（各剧集号合计）
    /// + 估算时长 + 连续打卡（连续打开 App 天数，受展示开关控制）。
    private func subtitle(_ report: WatchReport) -> String {
        var parts: [String] = []
        if report.seriesCount > 0 {
            parts.append("本月 \(report.seriesCount) 部作品")
            if report.episodeTotal > 0 { parts.append("累计看到 \(report.episodeTotal) 集") }
            if let duration = report.estimatedDurationText { parts.append("时长\(duration)（估算）") }
        }
        if profile.showStreak, center.streakDays > 0 {
            parts.append("连续打卡 \(center.streakDays) 天")
        }
        return parts.isEmpty ? "月度 / 年度追剧足迹，点开看看" : parts.joined(separator: " · ")
    }
}

// MARK: - 报告页

struct WatchReportView: View {
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var center = AchievementCenter.shared
    @ObservedObject private var profile = LocalProfileStore.shared
    @Environment(\.colorScheme) private var scheme
    @State private var period: WatchReportPeriod = .month
    @State private var posterImage: UIImage?
    @State private var showPoster = false
    @State private var shareFailed = false

    var body: some View {
        let report = WatchReportSource.report(period: period)
        let periodBadges = badges(in: period)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SegmentedTabs(items: WatchReportPeriod.allCases, selection: $period,
                              label: \.title, idPrefix: "watchReport.period")

                if report.isEmpty {
                    DSEmptyState("\(period.title)还没有观影记录", systemImage: "chart.bar",
                                 message: "看几集剧或收藏一部作品后，这里会生成你的\(period.title)报告。")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                        .dsCard(DS.Radius.lg)
                } else {
                    heroCard(report)
                    genreCard(report)
                    if !report.deepest.isEmpty { deepestCard(report) }
                }

                favoritesAndStreakCard(report)
                achievementsCard(report, badges: periodBadges)

                Button { makePoster(report, badges: periodBadges) } label: {
                    PillButtonLabel(title: "生成分享海报", icon: "square.and.arrow.up", expand: true)
                }
                .buttonStyle(PressScale())
                .disabled(report.isEmpty)
                .opacity(report.isEmpty ? 0.45 : 1)
                .accessibilityIdentifier("watchReport.share")

                footnote(report)
            }
            .padding(.horizontal, DS.Space.page)
            .padding(.top, DS.Space.pageTop)
            .padding(.bottom, DS.Space.pageBottom)
            .compatScrollContent()
        }
        .scrollIndicators(.hidden)
        .dsNavigation("观影报告") {
            DSBarButton(systemName: "square.and.arrow.up") { makePoster(report, badges: periodBadges) }
                .disabled(report.isEmpty)
                .accessibilityLabel("生成分享海报")
                .accessibilityIdentifier("watchReport.shareBar")
        }
        .sheet(isPresented: $showPoster) {
            posterSheet
        }
        .alert("海报生成失败", isPresented: $shareFailed) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请稍后再试。")
        }
    }

    // MARK: 数据

    /// 周期内点亮的成就（按点亮时间倒序）。
    private func badges(in period: WatchReportPeriod) -> [BadgeSpec] {
        let interval = period.interval(now: Date(), calendar: .current)
        return center.unlocked
            .filter { $0.value >= interval.start && $0.value < interval.end }
            .sorted { $0.value > $1.value }
            .compactMap { BadgeSpec.spec($0.key) }
    }

    // MARK: 卡片

    private func heroCard(_ report: WatchReport) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(report.periodLabel).dsFont(13, .semibold, relativeTo: .footnote).foregroundStyle(STVTheme.accent)
                Text("\(period.title)观影报告").dsFont(24, .heavy, relativeTo: .title2, role: .title).foregroundStyle(STVTheme.text)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: DS.Space.s14) {
                stat(value: "\(report.seriesCount)", unit: "部", label: "\(period.title)在追")
                if report.episodeTotal > 0 {
                    stat(value: "\(report.episodeTotal)", unit: "集", label: "累计看到")
                } else {
                    stat(value: "\(report.longVideoCount)", unit: "部", label: "长视频")
                }
                stat(value: report.estimatedDurationText ?? "—", unit: nil,
                     label: report.estimatedDurationText == nil ? "时长（无记录）" : "观看时长（估算）")
                stat(value: "\(report.activeDays)", unit: "天", label: "观影日（至少）")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard(DS.Radius.lg)
    }

    private func stat(value: String, unit: String?, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).dsFont(24, .heavy, relativeTo: .title, role: .title).foregroundStyle(STVTheme.text)
                    .lineLimit(1).minimumScaleFactor(0.7)
                if let unit {
                    Text(unit).dsFont(13, .semibold, relativeTo: .footnote).foregroundStyle(STVTheme.secondary)
                }
            }
            Text(label).dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func genreCard(_ report: WatchReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            cardTitle("题材偏好", note: report.taggedSeriesCount > 0 ? "基于 \(report.taggedSeriesCount) 部带标签的作品" : nil)
            if report.topTags.isEmpty {
                Text("这些作品没有题材标签，暂时统计不出偏好。")
                    .dsFont(13, relativeTo: .footnote, role: .body).foregroundStyle(STVTheme.textTertiary)
            } else {
                let maxCount = report.topTags.map(\.count).max() ?? 1
                ForEach(report.topTags) { item in
                    HStack(spacing: DS.Space.s10) {
                        Text(item.tag).dsFont(14, .medium, role: .body).foregroundStyle(STVTheme.text)
                            .frame(width: 72, alignment: .leading).lineLimit(1)
                        DSProgressBar(value: Double(item.count) / Double(maxCount), height: 6)
                        Text("\(item.count) 部").dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard(DS.Radius.lg)
    }

    private func deepestCard(_ report: WatchReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            cardTitle("追得最深")
            ForEach(Array(report.deepest.enumerated()), id: \.element.id) { index, item in
                HStack(spacing: DS.Space.s10) {
                    Text("\(index + 1)")
                        .font(.stv(13, weight: .heavy))
                        .foregroundStyle(STVTheme.rankColor(index + 1))
                        .frame(width: 20)
                    Text(item.title).dsFont(15, .medium, role: .body).foregroundStyle(STVTheme.text).lineLimit(1)
                    Spacer(minLength: 0)
                    Text("看到第 \(item.episodeNumber) 集")
                        .dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard(DS.Radius.lg)
    }

    private func favoritesAndStreakCard(_ report: WatchReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            cardTitle("收藏与打卡")
            infoRow(icon: "heart.fill", tint: STVTheme.favorite, ground: STVTheme.favoriteSoft,
                    title: "\(period.title)新增收藏", value: "\(report.newFavoriteCount) 部")
            infoRow(icon: "bookmark.fill", tint: STVTheme.accent, ground: STVTheme.accentSoft,
                    title: "累计收藏", value: "\(report.totalFavoriteCount) 部")
            infoRow(icon: "flame.fill", tint: STVTheme.accentWarm, ground: STVTheme.warmSoft,
                    title: "连续打卡", value: "\(center.streakDays) 天")
            infoRow(icon: "calendar", tint: STVTheme.accent, ground: STVTheme.accentSoft,
                    title: "累计陪伴", value: "\(profile.daysUsed) 天")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard(DS.Radius.lg)
    }

    private func achievementsCard(_ report: WatchReport, badges: [BadgeSpec]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            cardTitle("成就", note: center.progressText)
            if badges.isEmpty {
                Text("\(period.title)还没有点亮新成就。")
                    .dsFont(13, relativeTo: .footnote, role: .body).foregroundStyle(STVTheme.textTertiary)
            } else {
                Text("\(period.title)点亮 \(badges.count) 枚")
                    .dsFont(13, relativeTo: .footnote, role: .body).foregroundStyle(STVTheme.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: DS.Space.s14) {
                        ForEach(badges) { spec in
                            VStack(spacing: 6) {
                                BadgeMedal(spec: spec, tier: .regular)
                                Text(spec.name).font(.stv(11, weight: .medium)).foregroundStyle(STVTheme.secondary)
                                    .lineLimit(1).frame(width: 64)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .compatScrollBounceBasedOnSize(axes: .horizontal)
            }
            if let top = center.topBadge {
                infoRow(icon: top.icon, tint: top.rarity.tint, ground: top.rarity.tint.opacity(0.14),
                        title: "最高稀有度成就", value: top.name)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard(DS.Radius.lg)
    }

    private func cardTitle(_ title: String, note: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).dsFont(17, .bold, relativeTo: .headline, role: .title).foregroundStyle(STVTheme.text)
                .accessibilityAddTraits(.isHeader)
            if let note {
                Text(note).dsFont(12, relativeTo: .caption).foregroundStyle(STVTheme.tertiary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    private func infoRow(icon: String, tint: Color, ground: Color, title: String, value: String) -> some View {
        HStack(spacing: 12) {
            IconWell(systemName: icon, size: 32, corner: DS.Radius.md, tint: tint, ground: ground)
            Text(title).dsFont(15, .medium, role: .body).foregroundStyle(STVTheme.text)
            Spacer(minLength: 0)
            Text(value).dsFont(15, .semibold, role: .body).foregroundStyle(STVTheme.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func footnote(_ report: WatchReport) -> some View {
        var lines = [
            "口径说明：本机只保存每部剧的最新进度（看到第几集、最近一次观看时间），没有逐集记录。",
            "「\(period.title)在追」按最近一次观看时间落在\(period.title)统计；集数是各剧看到的集号合计。",
        ]
        if report.estimatedDurationText != nil {
            lines.append("时长为估算：按顺序追剧假设，用当前集时长推算前面集数，覆盖 \(report.estimateSeriesCount)/\(report.seriesCount) 部有单集时长记录的作品。")
        } else if report.seriesCount > 0 {
            lines.append("这些作品没有单集时长记录，所以不估算观看时长。")
        }
        if report.favoritesWithoutDate > 0 {
            lines.append("有 \(report.favoritesWithoutDate) 部收藏没有收藏时间记录，只计入累计、不计入新增。")
        }
        lines.append("连续打卡是连续打开 App 的天数（当前值）。")
        return Text(lines.joined(separator: "\n"))
            .dsFont(12, relativeTo: .caption, role: .body)
            .foregroundStyle(STVTheme.tertiary)
            .lineSpacing(3)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 海报

    private func makePoster(_ report: WatchReport, badges: [BadgeSpec]) {
        let poster = WatchReportPoster(report: report,
                                       nickname: profile.nickname,
                                       streakDays: center.streakDays,
                                       daysUsed: profile.daysUsed,
                                       periodBadgeCount: badges.count,
                                       topBadgeName: center.topBadge?.name)
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: poster)
        renderer.scale = 3
        guard let image = renderer.uiImage else {
            shareFailed = true
            return
        }
        posterImage = image
        showPoster = true
    }

    @ViewBuilder private var posterSheet: some View {
        AppModalContainer(title: "分享海报", cancelTitle: nil, confirmTitle: "完成",
                          onConfirm: { showPoster = false }) {
            VStack(spacing: 16) {
                if let posterImage {
                    Image(uiImage: posterImage)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                                .strokeBorder(STVTheme.cardBorder, lineWidth: 0.8)
                        }
                        .accessibilityLabel("观影报告海报预览")
                    Button { sharePoster(posterImage) } label: {
                        PillButtonLabel(title: "分享海报", icon: "square.and.arrow.up", expand: true)
                    }
                    .buttonStyle(PressScale())
                    .accessibilityIdentifier("watchReport.sharePoster")
                }
            }
            .padding(16)
        }
        .presentationDetents([.fraction(0.64), .large])
    }

    private func sharePoster(_ image: UIImage) {
        guard let data = image.pngData() else {
            shareFailed = true
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("watch-report-\(period.rawValue).png")
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            shareFailed = true
            return
        }
        showPoster = false
        Task { await SystemFilePicker.shareFile(url) }
    }
}

// MARK: - 分享海报视图（ImageRenderer 渲染，固定尺寸、纯文字排版）

/// 海报不加载远程封面（渲染时图片未必就绪），用主题色块 + 数字排版，
/// 浅 / 深色跟随当前外观，字号固定不随动态字体放大，保证 1080×1560 成图稳定。
struct WatchReportPoster: View {
    let report: WatchReport
    let nickname: String
    let streakDays: Int
    let daysUsed: Int
    let periodBadgeCount: Int
    let topBadgeName: String?

    private var headline: String {
        let name = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == "我" { return "我的观影报告" }
        return "\(name) 的观影报告"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "chart.bar.fill").font(.stv(13, weight: .bold)).foregroundStyle(STVTheme.accent)
                Text("AidenK · \(report.periodLabel)").font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.secondary)
            }
            Text(headline).font(.stv(28, weight: .heavy)).foregroundStyle(STVTheme.text)
                .lineLimit(1).minimumScaleFactor(0.6)
                .padding(.top, 10)
            Text("\(report.period.title)追了 \(report.seriesCount) 部")
                .font(.stv(15, weight: .medium)).foregroundStyle(STVTheme.secondary)
                .padding(.top, 6)

            HStack(spacing: 12) {
                posterStat(value: "\(report.seriesCount)", unit: "部", label: "\(report.period.title)在追")
                if report.episodeTotal > 0 {
                    posterStat(value: "\(report.episodeTotal)", unit: "集", label: "累计看到")
                } else {
                    posterStat(value: "\(report.longVideoCount)", unit: "部", label: "长视频")
                }
                posterStat(value: report.estimatedDurationText ?? "—", unit: nil,
                           label: report.estimatedDurationText == nil ? "时长（无记录）" : "时长（估算）")
            }
            .padding(.top, 22)

            if !report.topTags.isEmpty {
                posterSectionTitle("题材偏好")
                HStack(spacing: 8) {
                    ForEach(report.topTags.prefix(3)) { item in
                        Text("\(item.tag) · \(item.count) 部")
                            .font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.accent)
                            .lineLimit(1)
                            .padding(.horizontal, 10).frame(height: 28)
                            .background(STVTheme.accentSoft, in: Capsule())
                    }
                }
                .padding(.top, 10)
            }

            if let deepest = report.deepest.first {
                posterSectionTitle("追得最深")
                Text("《\(deepest.title)》看到第 \(deepest.episodeNumber) 集")
                    .font(.stv(15, weight: .medium)).foregroundStyle(STVTheme.text)
                    .lineLimit(2)
                    .padding(.top, 8)
            }

            Spacer(minLength: 0)

            Divider().overlay(STVTheme.divider)
            HStack(spacing: 0) {
                posterFooter(value: "\(report.newFavoriteCount) 部", label: "\(report.period.title)新增收藏")
                posterFooter(value: "\(streakDays) 天", label: "连续打卡")
                posterFooter(value: "\(periodBadgeCount) 枚", label: "\(report.period.title)新成就")
                posterFooter(value: "\(daysUsed) 天", label: "累计陪伴")
            }
            .padding(.top, 14)
            if let topBadgeName {
                Text("最高稀有度成就：\(topBadgeName)")
                    .font(.stv(12)).foregroundStyle(STVTheme.tertiary)
                    .padding(.top, 12)
            }
            Text("数据来自本机观看历史，时长为估算")
                .font(.stv(11)).foregroundStyle(STVTheme.tertiary)
                .padding(.top, 4)
        }
        .padding(28)
        .frame(width: 360, height: 520, alignment: .leading)
        .background(STVTheme.bgSolid)
    }

    private func posterSectionTitle(_ title: String) -> some View {
        Text(title).font(.stv(13, weight: .bold)).foregroundStyle(STVTheme.secondary)
            .padding(.top, 24)
    }

    private func posterStat(value: String, unit: String?, label: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(.stv(24, weight: .heavy)).foregroundStyle(STVTheme.text)
                    .lineLimit(1).minimumScaleFactor(0.6)
                if let unit {
                    Text(unit).font(.stv(12, weight: .semibold)).foregroundStyle(STVTheme.secondary)
                }
            }
            Text(label).font(.stv(11)).foregroundStyle(STVTheme.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(STVTheme.accentSoft.opacity(0.55),
                    in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
    }

    private func posterFooter(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.stv(15, weight: .heavy)).foregroundStyle(STVTheme.text).lineLimit(1)
            Text(label).font(.stv(11)).foregroundStyle(STVTheme.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
