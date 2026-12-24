import SwiftUI
import UIKit

/// 内核模式页的呈现层，照抄 MyDouyin iOS（`ios/MyDouyin`）而不是本 App 的
/// 通用 DS：频道 tab / 筛选 chip / 分区头 / 海报卡 / 横版卡 / 直播卡 / 音频行
/// 的尺寸、字号、角标位置与字段取法都以
/// `Features/Browse/BrowseViewController.swift`、`Features/Browse/MediaCardCells.swift`、
/// `DesignSystem/Theme.swift`、`Core/CoreMediaRepository.swift` 为准。
/// 本 App 只保留自己的底色与字体缩放（`.stv`），布局不再自创。
enum ModeBrowseKit {
    /// `Theme.accent(for:)` 的逐模式强调色（浅/深两档照抄）。
    static func accent(mode: String, fallback: Color) -> Color {
        let pair: (UInt32, UInt32)?
        switch mode {
        case "douyin": pair = (0xE61F47, 0xFE2C55)
        case "hongguo": pair = (0xE23D2D, 0xFF4D3D)
        case "tiktok": pair = (0x008A82, 0x25F4EE)
        case "bili": pair = (0xD64371, 0xFB7299)
        case "youtube": pair = (0xD9002B, 0xFF284D)
        case "renren": pair = (0x006CE0, 0x0A84FF)
        case "tvbox": pair = (0x6242E6, 0x8B6FFF)
        case "live": pair = (0x059669, 0x10B981)
        case "fanqie": pair = (0xDC4410, 0xFA541C)
        case "ximalaya": pair = (0xD94E2C, 0xF86442)
        default: pair = nil
        }
        guard let pair else { return fallback }
        return Color(uiColor: UIColor { traits in
            UIColor(modeHex: traits.userInterfaceStyle == .dark ? pair.1 : pair.0)
        })
    }

    /// `MediaFormat.compactCount`：≥1亿「x.x亿」、≥1万「x.x万」，整万/整亿去「.0」。
    static func compactCount(_ value: Int) -> String {
        if value >= 100_000_000 {
            return String(format: "%.1f亿", Double(value) / 100_000_000)
                .replacingOccurrences(of: ".0亿", with: "亿")
        }
        if value >= 10_000 {
            return String(format: "%.1f万", Double(value) / 10_000)
                .replacingOccurrences(of: ".0万", with: "万")
        }
        return "\(value)"
    }
}

private extension UIColor {
    convenience init(modeHex hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: 1)
    }
}

// MARK: - 卡片字段派生（照 CoreMediaRepository.card + MediaCardCells 的取法）

extension CoreMediaCard {
    private func extraString(_ key: String) -> String {
        (extra?[key]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `categoryTag`：只有红果有——优先 `extra.contentTypeLabel`，否则非追剧类
    /// badge；其余模式恒为空（别把 badge 当分类塞进 meta）。
    var modeCategoryTag: String {
        guard (source ?? "") == "hongguo" else { return "" }
        let label = extraString("contentTypeLabel")
        if !label.isEmpty { return label }
        let rawBadge = badge ?? ""
        let isTrackBadge = rawBadge == "待上线"
            || (rawBadge.contains("共") && rawBadge.contains("季"))
            || ["已看完", "继续观看", "查看剧集", "已追剧", "红果", "番茄", "两端"].contains(rawBadge)
        return (!isTrackBadge && !rawBadge.isEmpty) ? rawBadge : ""
    }

    /// `viewerCountText`：`extra.viewCount` 字符串原样，数字才 compact。
    var modeViewerCountText: String {
        if let text = extra?["viewCount"]?.stringValue, !text.isEmpty { return text }
        if let value = extra?["viewCount"]?.intValue { return ModeBrowseKit.compactCount(Int(clamping: value)) }
        return ""
    }

    /// `likeCountText`：`extra.likeCount` / `extra.likes` 数字 compact。
    var modeLikeCountText: String {
        guard let value = extra?["likeCount"]?.intValue ?? extra?["likes"]?.intValue else { return "" }
        return ModeBrowseKit.compactCount(Int(clamping: value))
    }

    /// `publishedText`：`extra.pubTime` 只认字符串（数字时间戳上游不展示）。
    var modePublishedText: String { extra?["pubTime"]?.stringValue ?? "" }

    /// 横版卡封面左下统计：播放量 / 弹幕量，只认字符串原样（上游同）。
    var modeDanmakuCountText: String { extra?["danmakuCount"]?.stringValue ?? "" }
    var modeViewCountStatText: String { extra?["viewCount"]?.stringValue ?? "" }

    /// `formattedDuration`：`mm:ss` / `h:mm:ss`（分钟补零，与 Fmt.clock 不同）。
    var modeFormattedDuration: String {
        let total = durationSec ?? 0
        guard total > 0 else { return "" }
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s)
                     : String(format: "%02d:%02d", m, s)
    }

    var modeProgressFraction: Double {
        guard let durationSec, durationSec > 0, let progressSec, progressSec > 0 else { return 0 }
        return min(max(Double(progressSec) / Double(durationSec), 0), 1)
    }

    /// 海报卡右下角标（DramaPosterCardCell.bottomTag）：
    /// ★评分 > 全N集 > badge。评分不在左上。
    var modePosterBottomTag: String? {
        if let score, !score.isEmpty { return "★ \(score)" }
        if let totalEpisodes, totalEpisodes > 1 { return "全\(totalEpisodes)集" }
        if let badge, !badge.isEmpty { return badge }
        return nil
    }

    /// 红果海报左上角标：共N季（extra.seasonCount / trackedSeasons / badge）
    /// 或观看状态（extra.watchStatus），带语义色。
    var modeHongguoTopLeft: (text: String, fill: Color)? {
        guard (source ?? "") == "hongguo" else { return nil }
        let watchStatus = extraString("watchStatus")
        let seasonCount = max(Int(clamping: extra?["seasonCount"]?.intValue ?? 0),
                              Int(clamping: extra?["trackedSeasons"]?.intValue ?? 0))
        let accent = ModeBrowseKit.accent(mode: "hongguo", fallback: STVTheme.accent)
        if seasonCount > 1 { return ("共\(seasonCount)季", accent.opacity(0.90)) }
        if let badge, badge.contains("共"), badge.contains("季") {
            return (badge, accent.opacity(0.90))
        }
        guard !watchStatus.isEmpty else { return nil }
        switch watchStatus {
        case "继续观看": return (watchStatus, accent.opacity(0.90))
        case "已看完": return (watchStatus, Color(red: 0x16 / 255, green: 0xA3 / 255, blue: 0x4A / 255).opacity(0.86))
        case "已追剧": return (watchStatus, Color(red: 0xD9 / 255, green: 0x77 / 255, blue: 0x06 / 255).opacity(0.86))
        default: return (watchStatus, Color(white: 0.10).opacity(0.74))
        }
    }

    /// 海报卡 meta 行（DramaPosterCardCell.configure 末段）：
    /// 红果 = subtitle/观看状态 → 点赞数 → 发布时间；其余 = 分类 · 发布时间。
    var modePosterMeta: String {
        if (source ?? "") == "hongguo" {
            let watchStatus = extraString("watchStatus")
            if !watchStatus.isEmpty {
                return (subtitle ?? "").isEmpty ? watchStatus : (subtitle ?? "")
            }
            if !modeLikeCountText.isEmpty { return modeLikeCountText }
            if !modePublishedText.isEmpty { return modePublishedText }
            return subtitle ?? ""
        }
        return [modeCategoryTag, modePublishedText].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Top 10 卡 meta（RankedPosterCardCell）：红果点赞/分类，其余播放量/作者。
    var modeRankedMeta: String {
        if (source ?? "") == "hongguo" {
            return modeLikeCountText.isEmpty ? modeCategoryTag : modeLikeCountText
        }
        return modeViewerCountText.isEmpty ? (author ?? "") : modeViewerCountText
    }
}

// MARK: - 直播状态（照 MediaCardCells.LiveBroadcastState / livePlatformTag）

enum ModeLiveState {
    case live, replay, offline

    var sortRank: Int {
        switch self {
        case .live: return 0
        case .replay: return 1
        case .offline: return 2
        }
    }

    var badgeText: String {
        switch self {
        case .live: return "LIVE"
        case .replay: return "轮播"
        case .offline: return "未开播"
        }
    }
}

extension CoreMediaCard {
    var modeLiveState: ModeLiveState {
        let raw = (extra?["liveStatus"]?.stringValue ?? extra?["state"]?.stringValue ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !raw.isEmpty {
            switch raw {
            case "live": return .live
            case "replay": return .replay
            case "offline", "unknown": return .offline
            default: break
            }
        }
        let trimmedBadge = (badge ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBadge.isEmpty {
            let lower = trimmedBadge.lowercased()
            if trimmedBadge.contains("轮播") || lower.contains("replay") { return .replay }
            if trimmedBadge.contains("未开播") || trimmedBadge.contains("离线")
                || trimmedBadge.contains("下播") || lower.contains("offline") { return .offline }
            if trimmedBadge.contains("直播中") || trimmedBadge.contains("开播中")
                || trimmedBadge == "直播" || lower == "live" || lower.hasSuffix(" live") { return .live }
        }
        return isLive == true ? .live : .offline
    }

    /// 直播卡右上平台标：extra.platform 映射，兜底 badge 的「[虎牙] …」前缀。
    var modeLivePlatformTag: String? {
        let platform = (extra?["platform"]?.stringValue ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !platform.isEmpty {
            switch platform {
            case "huya": return "虎牙"
            case "douyu": return "斗鱼"
            case "bilibili", "bili": return "B站"
            case "douyin": return "抖音"
            case "twitch": return "Twitch"
            default: return platform
            }
        }
        let trimmedBadge = (badge ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedBadge.hasPrefix("["),
           let closing = trimmedBadge.firstIndex(of: "]"),
           closing > trimmedBadge.index(after: trimmedBadge.startIndex) {
            let inside = String(trimmedBadge[trimmedBadge.index(after: trimmedBadge.startIndex)..<closing])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !inside.isEmpty { return inside }
        }
        return nil
    }
}

// MARK: - 频道 tab 条（ChannelTabCell：选中 15 semibold / 未选 14.5 medium，
/// 指示条 18×2.5 模式强调色，间距 12，行高 44）

struct ModeChannelTabs: View {
    let channels: [CoreChannelTab]
    let selectedId: String
    let accent: Color
    var inset: CGFloat = 16
    var onSelect: (CoreChannelTab) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(channels, id: \.id) { channel in
                    let on = channel.id == selectedId
                    Button {
                        guard !on else { return }
                        DS.tick()
                        onSelect(channel)
                    } label: {
                        VStack(spacing: 5) {
                            Text(channel.title)
                                .font(.stv(on ? 15 : 14.5, weight: on ? .semibold : .medium))
                                .foregroundStyle(on ? STVTheme.text : STVTheme.secondary)
                                .lineLimit(1)
                            RoundedRectangle(cornerRadius: 1.25, style: .continuous)
                                .fill(on ? accent : Color.clear)
                                .frame(width: 18, height: 2.5)
                        }
                        .frame(height: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("mode.channel.\(channel.title)")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.horizontal, inset)
        }
        .scrollIndicators(.hidden)
    }
}

// MARK: - 筛选条（FilterChipBarCell + InlineFilterButton：chip 高 26 / 圆角 13 /
/// 12.5pt，选中 = 强调色 12% 底 + 强调色 semibold，未选透明底次要色；
/// 多组时只露第一行，右侧「筛选」折叠钮带已设组数，默认折叠）

struct ModeFilterBar: View {
    let groups: [CoreFilterGroup]
    let selection: [String: String]
    let accent: Color
    var inset: CGFloat = 16
    var onSelect: (CoreFilterGroup, String) -> Void

    @State private var expanded = false

    private var visibleGroups: [CoreFilterGroup] {
        groups.filter { ($0.options ?? []).count > 1 }
    }

    /// 折叠行里被改过（非首选项、非空）的组数，钮上显示「筛选·N」。
    private var foldedSetCount: Int {
        visibleGroups.dropFirst().filter { group in
            guard let chosen = selection[group.key], !chosen.isEmpty,
                  chosen != group.options?.first?.value else { return false }
            return (group.options ?? []).contains { $0.value == chosen }
        }.count
    }

    var body: some View {
        let visible = visibleGroups
        if !visible.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array((expanded ? visible : Array(visible.prefix(1))).enumerated()),
                        id: \.element.key) { index, group in
                    HStack(spacing: 0) {
                        chipRow(group)
                        if index == 0, visible.count > 1 { toggleButton }
                    }
                    .frame(height: 40)
                }
            }
        }
    }

    private var toggleButton: some View {
        Button {
            DS.tick()
            expanded.toggle()
        } label: {
            HStack(spacing: 2) {
                Text(foldedSetCount > 0 && !expanded ? "筛选·\(foldedSetCount)" : "筛选")
                    .font(.stv(12.5, weight: .medium))
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.stv(10, weight: .semibold))
            }
            .foregroundStyle(foldedSetCount > 0 || expanded ? accent : STVTheme.secondary)
            .padding(.leading, 8)
            .padding(.trailing, 12)
            .frame(height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("mode.filter.toggle")
    }

    private func chipRow(_ group: CoreFilterGroup) -> some View {
        let options = group.options ?? []
        let selected = selection[group.key] ?? options.first?.value ?? ""
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(options, id: \.value) { option in
                    let on = option.value == selected
                    Button {
                        guard !on else { return }
                        DS.tick()
                        onSelect(group, option.value)
                    } label: {
                        Text(option.label.isEmpty ? "全部" : option.label)
                            .font(.stv(12.5, weight: on ? .semibold : .medium))
                            .foregroundStyle(on ? accent : STVTheme.secondary)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(on ? accent.opacity(0.12) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("mode.filter.\(group.key).\(option.label)")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.leading, inset)
            .padding(.trailing, 16)
        }
        .scrollIndicators(.hidden)
    }
}

// MARK: - 分区头（ShelfSectionHeaderView：18 semibold，上下 6/4）

struct ModeSectionHeader: View {
    let title: String
    var subtitle: String = ""
    var inset: CGFloat = 16
    var actionTitle: String? = nil
    var onAction: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.stv(18, weight: .semibold))
                .foregroundStyle(STVTheme.text)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.stv(13))
                    .foregroundStyle(STVTheme.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if let actionTitle, let onAction {
                Button(actionTitle) {
                    DS.tick()
                    onAction()
                }
                .font(.stv(13, weight: .medium))
                .foregroundStyle(STVTheme.secondary)
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, inset)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }
}

// MARK: - 封面小件

/// MediaOverlayPill：圆角 6、黑 0.70 底、11 semibold 等宽数字、内边距 6/3。
struct ModeOverlayPill: View {
    let text: String
    var fill: Color = Color(white: 0.06).opacity(0.70)
    var ink: Color = .white
    var dot: Color? = nil
    var symbol: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let dot {
                Circle().fill(dot).frame(width: 6, height: 6)
            }
            if let symbol {
                Image(systemName: symbol)
                    .font(.stv(9.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.85))
            }
            Text(text)
                .font(.stv(11, weight: .semibold).monospacedDigit())
                .foregroundStyle(ink)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(fill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// 封面底部进度条（artworkView progress）：贴底 3pt，强调色填充。
struct ModeCoverProgress: View {
    let fraction: Double
    let accent: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Color.black.opacity(0.35)
                accent.frame(width: geo.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: 3)
    }
}

/// 作者头像 16pt：extra.authorAvatar 有图用图，没有用首字圆（AvatarBadgeView）。
struct ModeAuthorAvatar: View {
    @Environment(\.stvCardOpacity) private var cardOpacity
    let card: CoreMediaCard
    var size: CGFloat = 16

    var body: some View {
        if let raw = card.authorAvatar, !raw.isEmpty {
            SharedRemoteImage(url: CoreModeProvider.coverURL(raw), corner: size / 2) { _ in
                monogram
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
        } else {
            monogram.frame(width: size, height: size)
        }
    }

    private var monogram: some View {
        ZStack {
            STVTheme.elevated(opacity: cardOpacity)
            Text(String((card.author ?? "?").prefix(1)))
                .font(.stv(size * 0.5, weight: .semibold))
                .foregroundStyle(STVTheme.secondary)
        }
        .clipShape(Circle())
    }
}

// MARK: - 海报卡（DramaPosterCardCell：封面圆角 12、标题 14 medium 单行、
/// meta 12 次要色单行，标题距封面 7、meta 距标题 2）

struct ModePosterCard: View {
    let card: CoreMediaCard
    /// 宽/高：红果 3:4、人人 2:3、货架按 shelf.aspect，默认按卡片 aspect。
    var aspect: CGFloat? = nil
    let accent: Color

    private var coverAspect: CGFloat {
        if let aspect { return aspect }
        switch card.aspect {
        case "2:3": return DS.Poster.tallAspect
        case "1:1": return DS.Poster.squareAspect
        case "16:9": return DS.Poster.wideAspect
        case "9:16": return DS.Poster.verticalAspect
        default: return DS.Poster.aspect
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(coverAspect, contentMode: .fit)
                .overlay {
                    CoverView(url: CoreModeProvider.coverURL(card.cover) ?? "",
                              corner: 12, maxPixelSize: CoverPixels.poster)
                }
                .overlay(alignment: .topLeading) {
                    if let tag = card.modeHongguoTopLeft {
                        ModeOverlayPill(text: tag.text, fill: tag.fill)
                            .padding(6)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if let tag = card.modePosterBottomTag {
                        ModeOverlayPill(text: tag)
                            .padding(6)
                    }
                }
                .overlay(alignment: .bottom) {
                    if card.modeProgressFraction > 0 {
                        ModeCoverProgress(fraction: card.modeProgressFraction, accent: accent)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text(card.title ?? "未命名")
                .font(.stv(14, weight: .medium))
                .foregroundStyle(STVTheme.text)
                .lineLimit(1)
                .padding(.horizontal, 2)
                .padding(.top, 7)
            Text(card.modePosterMeta.isEmpty ? " " : card.modePosterMeta)
                .font(.stv(12))
                .foregroundStyle(STVTheme.secondary)
                .lineLimit(1)
                .padding(.horizontal, 2)
                .padding(.top, 2)
        }
        .contentShape(Rectangle())
    }
}

/// Top 10 卡（照 MyDouyin RankedPosterCardCell，Netflix 风格）：
/// 海报左移 34，左侧大号描边镂空数字右对齐贴海报左下——数字右缘压进
/// 海报 5、底缘低于海报底 7；填充近透明、只留描边（深色白 10%/44%，
/// 浅色墨 8%/34%，strokeWidth -2），无阴影。旧实现是实心字左对齐，
/// 与海报不重叠、像一块黑字压在旁边，显示效果差，照上游重做。
struct ModeRankedPosterCard: View {
    let card: CoreMediaCard
    let rank: Int
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                Color.clear
                    .aspectRatio(DS.Poster.aspect, contentMode: .fit)
                    .overlay {
                        CoverView(url: CoreModeProvider.coverURL(card.cover) ?? "",
                                  corner: DS.Radius.md, maxPixelSize: CoverPixels.poster)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if let tag = card.modePosterBottomTag {
                            ModeOverlayPill(text: tag).padding(6)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                    .padding(.leading, DS.Poster.Ranked.posterLeading)
                // 数字在海报之后绘制：压住海报左下角 5pt（上游 rankLabel
                // 在 posterView 之前加入、靠透明填充透出海报；这里填充
                // 同样近透明，压在上面视觉等价且描边不被海报切掉）。
                RankedNumeralLabel(rank: rank)
                    .frame(width: DS.Poster.Ranked.numeralWidth,
                           height: DS.Poster.Ranked.numeralFontSize * 1.2)
                    .offset(y: DS.Poster.Ranked.numeralBottomDrop)
                    .accessibilityHidden(true)
            }
            Text(card.title ?? "未命名")
                .font(.stv(14, weight: .medium))
                .foregroundStyle(STVTheme.text)
                .lineLimit(1)
                .padding(.leading, DS.Poster.Ranked.posterLeading + 2)
                .padding(.top, 7)
            Text(card.modeRankedMeta.isEmpty ? " " : card.modeRankedMeta)
                .font(.stv(12))
                .foregroundStyle(STVTheme.secondary)
                .lineLimit(1)
                .padding(.leading, DS.Poster.Ranked.posterLeading + 2)
                .padding(.top, 2)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("第 \(rank) 名，\(card.title ?? "未命名")")
    }
}

/// 描边镂空排名数字：SwiftUI Text 没有描边，用 UILabel 的
/// NSAttributedString stroke（负 strokeWidth = 填充+描边）逐字照上游
/// `applyRankTypography`：monospacedDigit heavy 58、右对齐、
/// adjustsFontSizeToFitWidth（min 0.62，10 会缩进 39 宽的框）。
private struct RankedNumeralLabel: UIViewRepresentable {
    let rank: Int
    @Environment(\.colorScheme) private var scheme

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.textAlignment = .right
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.62
        label.lineBreakMode = .byClipping
        label.backgroundColor = .clear
        label.isAccessibilityElement = false
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        let isDark = scheme == .dark
        // 上游 baseInk = Theme.textPrimary；本 App 对应 STVTheme.text。
        let ink = UIColor(STVTheme.text)
        let fill = isDark ? UIColor(white: 1, alpha: 0.10) : ink.withAlphaComponent(0.08)
        let stroke = isDark ? UIColor(white: 1, alpha: 0.44) : ink.withAlphaComponent(0.34)
        label.attributedText = NSAttributedString(
            string: "\(rank)",
            attributes: [
                .font: UIFont.monospacedDigitSystemFont(
                    ofSize: DS.Poster.Ranked.numeralFontSize, weight: .heavy),
                .foregroundColor: fill,
                .strokeColor: stroke,
                .strokeWidth: -2.0,
            ])
    }
}

// MARK: - 横版卡（LandscapeVideoCardCell：白 tile 圆角 10、封面 16:10（恢复上游 tile 原样，见 DS.Poster.tileAspect）、
/// 左下播放/弹幕统计、右下时长、标题 13.5 两行预留、页脚 badge+头像+作者）

struct ModeLandscapeCard: View {
    @Environment(\.stvCardOpacity) private var cardOpacity
    let card: CoreMediaCard
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(DS.Poster.tileAspect, contentMode: .fit)
                .overlay {
                    CoverView(url: CoreModeProvider.coverURL(card.cover) ?? "",
                              corner: 0, maxPixelSize: CoverPixels.wide)
                }
                .overlay(alignment: .bottomLeading) {
                    HStack(spacing: 10) {
                        if !card.modeViewCountStatText.isEmpty {
                            stat(symbol: "play.rectangle", text: card.modeViewCountStatText)
                        }
                        if !card.modeDanmakuCountText.isEmpty {
                            stat(symbol: "text.bubble", text: card.modeDanmakuCountText)
                        }
                    }
                    .padding(.leading, 7)
                    .padding(.bottom, 6)
                }
                .overlay(alignment: .bottomTrailing) {
                    if !card.modeFormattedDuration.isEmpty {
                        ModeOverlayPill(text: card.modeFormattedDuration)
                            .padding(.trailing, 7)
                            .padding(.bottom, 6)
                    }
                }
                .overlay(alignment: .bottom) {
                    if card.modeProgressFraction > 0 {
                        ModeCoverProgress(fraction: card.modeProgressFraction, accent: accent)
                    }
                }
            Text(card.title ?? "未命名")
                .font(.stv(13.5))
                .foregroundStyle(STVTheme.text)
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 8)
                .padding(.top, 7)
            HStack(spacing: 5) {
                if let badge = card.badge, !badge.isEmpty {
                    Text(badge)
                        .font(.stv(10, weight: .medium))
                        .foregroundStyle(accent)
                        .lineLimit(1)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1.5)
                        .background(accent.opacity(0.10),
                                    in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                }
                if !(card.author ?? "").isEmpty {
                    ModeAuthorAvatar(card: card)
                }
                Text((card.author ?? "").isEmpty ? (card.subtitle ?? "") : (card.author ?? ""))
                    .font(.stv(11.5))
                    .foregroundStyle(STVTheme.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(height: 16)
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .padding(.bottom, 9)
        }
        .background(STVTheme.surface(opacity: cardOpacity))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
    }

    private func stat(symbol: String, text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.stv(10, weight: .semibold))
            Text(text)
                .font(.stv(11, weight: .medium).monospacedDigit())
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.35), radius: 2, y: 0)
    }
}

// MARK: - 直播卡（LiveRoomCardCell：同横版白 tile，左上状态 pill、右上平台标、
/// 右下观众数、标题 13.5 单行、页脚头像+主播+质量/副标题，未开播封面 0.65）

struct ModeLiveCard: View {
    @Environment(\.stvCardOpacity) private var cardOpacity
    let card: CoreMediaCard

    private var state: ModeLiveState { card.modeLiveState }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(DS.Poster.tileAspect, contentMode: .fit)
                .overlay {
                    CoverView(url: CoreModeProvider.coverURL(card.cover) ?? "",
                              corner: 0, maxPixelSize: CoverPixels.wide)
                        .opacity(state == .offline ? 0.65 : 1)
                }
                .overlay(alignment: .topLeading) {
                    statePill.padding(8)
                }
                .overlay(alignment: .topTrailing) {
                    if let tag = card.modeLivePlatformTag {
                        ModeOverlayPill(text: tag).padding(8)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if state != .offline, !card.modeViewerCountText.isEmpty {
                        ModeOverlayPill(text: card.modeViewerCountText, symbol: "person.2.fill")
                            .padding(8)
                    }
                }
            Text(card.title ?? "直播间")
                .font(.stv(13.5))
                .foregroundStyle(state == .offline ? STVTheme.secondary : STVTheme.text)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.top, 7)
            HStack(spacing: 5) {
                ModeAuthorAvatar(card: card)
                Text(card.author ?? "")
                    .font(.stv(11.5))
                    .foregroundStyle(state == .offline ? STVTheme.tertiary : STVTheme.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(card.modePublishedText.isEmpty ? (card.subtitle ?? "") : card.modePublishedText)
                    .font(.stv(11).monospacedDigit())
                    .foregroundStyle(STVTheme.tertiary)
                    .lineLimit(1)
            }
            .frame(height: 16)
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .padding(.bottom, 9)
        }
        .background(STVTheme.surface(opacity: cardOpacity))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
    }

    private var statePill: some View {
        switch state {
        case .live:
            return ModeOverlayPill(text: state.badgeText,
                                   fill: Color(red: 0xDC / 255, green: 0x26 / 255, blue: 0x26 / 255),
                                   dot: .white)
        case .replay:
            return ModeOverlayPill(text: state.badgeText,
                                   fill: Color(white: 0.16).opacity(0.78),
                                   ink: Color.white.opacity(0.90),
                                   dot: Color(red: 0xD9 / 255, green: 0x77 / 255, blue: 0x06 / 255))
        case .offline:
            return ModeOverlayPill(text: state.badgeText,
                                   fill: Color(white: 0.08).opacity(0.72),
                                   ink: Color.white.opacity(0.74))
        }
    }
}

// MARK: - 音频行（AudioRowCell：白卡圆角 14、64 方封面圆角 12、
/// 标题 15 semibold、主播·分类 13、共N期·播放量 11.5、右侧 36 播放圆）

struct ModeAudioRow: View {
    @Environment(\.stvCardOpacity) private var cardOpacity
    let card: CoreMediaCard
    let accent: Color
    var isPlaying: Bool = false
    var onPlayTap: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 12) {
            LiveAudioCover(url: card.cover, symbol: "headphones", cornerRadius: 12)
                .dsPosterFrame(DS.Poster.Square.audioRow)
            VStack(alignment: .leading, spacing: 3) {
                Text(card.title ?? "专辑")
                    .font(.stv(15, weight: .semibold))
                    .foregroundStyle(STVTheme.text)
                    .lineLimit(1)
                Text([card.author ?? "", card.modeCategoryTag]
                    .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.stv(13))
                    .foregroundStyle(STVTheme.secondary)
                    .lineLimit(1)
                Text(metaLine)
                    .font(.stv(11.5).monospacedDigit())
                    .foregroundStyle(STVTheme.tertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button {
                DS.tick()
                onPlayTap?()
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.stv(13, weight: .bold))
                    .foregroundStyle(isPlaying ? Color.white : accent)
                    .frame(width: 36, height: 36)
                    .background(isPlaying ? accent : accent.opacity(0.14), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isPlaying ? "暂停播放 \(card.title ?? "")" : "播放 \(card.title ?? "")")
        }
        .padding(12)
        .padding(.trailing, -4)
        .background(STVTheme.surface(opacity: cardOpacity))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
    }

    private var metaLine: String {
        let episodes = (card.totalEpisodes ?? 0) > 0 ? "共 \(card.totalEpisodes ?? 0) 期" : ""
        return [episodes, card.modeViewerCountText]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
