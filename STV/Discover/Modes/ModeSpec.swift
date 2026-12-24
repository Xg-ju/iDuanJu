import SwiftUI

/// 阶段 C 通用模式浏览器的模式规格：骨架由形态决定，不由平台决定
/// （布局与信息架构设计 §3.2 B 网格/瀑布流骨架）。新模式接入 = 加一条规格，
/// 页面结构不变。红果与 B站是第一批；后续直播/喜马拉雅等沿用同一骨架。
struct ModeSpec {
    let mode: String
    /// 内核不可用/未返回 channels 时的兜底频道（与上游 mode_*.go 的 Channels 对齐，
    /// 保证无内核时频道条仍在、能显示降级原因，而不是一片空白）。
    let fallbackChannels: [CoreChannelTab]
    /// 落地频道：红果落地榜单网格（短剧选集心智，不强行全屏流）；B站落地首页推荐。
    let defaultChannel: String
    /// 收藏动作的叫法：红果「追剧」、B站「收藏」。
    let collectLabel: String
    /// 免登录模式（红果）：不弹登录提示，收藏走本机追剧、登录后云同步。
    let loginOptional: Bool
    /// 未登录时的提示文案（登录态提示条）；nil = 不提示。
    let signedOutHint: String?
    /// 是否提供收藏夹选择（长按卡片）。B站收藏夹内容在「我的」shelves，
    /// 收藏动作走默认夹；内核 folders 接口 unsupported 时自动降级。
    let supportsFolders: Bool
    /// 网格默认横封面（B站 16:9 两列）还是竖海报（红果 3:4 三列）；
    /// 实际以卡片 aspect 为准，这里只决定首屏/空态的列数。
    let landscapeGrid: Bool
    /// 进入频道时预置的筛选：红果「推荐」的题材筛选组只在 theme=all 时由内核
    /// 返回（mode_hongguo.go Feed），不预置就永远看不到分类 chip。
    var defaultFilters: [String: [String: String]] = [:]

    static func spec(for platform: DiscoverPlatform) -> ModeSpec? {
        switch platform.mode {
        case "hongguo":
            return ModeSpec(
                mode: "hongguo",
                fallbackChannels: [
                    CoreChannelTab(id: "discover", title: "推荐", kind: "grid"),
                    CoreChannelTab(id: "live_action", title: "真人剧", kind: "grid"),
                    CoreChannelTab(id: "comic", title: "漫剧", kind: "grid"),
                    CoreChannelTab(id: "rank", title: "榜单", kind: "grid"),
                    CoreChannelTab(id: "recommend", title: "刷剧", kind: "short_feed"),
                    CoreChannelTab(id: "track", title: "追剧", kind: "mine")
                ],
                defaultChannel: "discover",
                collectLabel: "追剧",
                loginOptional: true,
                signedOutHint: nil,
                supportsFolders: false,
                landscapeGrid: false,
                defaultFilters: ["discover": ["theme": "all"]]
            )
        case "bili":
            return ModeSpec(
                mode: "bili",
                fallbackChannels: [
                    CoreChannelTab(id: "home", title: "首页", kind: "grid"),
                    CoreChannelTab(id: "dynamic", title: "动态", kind: "grid"),
                    CoreChannelTab(id: "hot", title: "热门", kind: "grid"),
                    CoreChannelTab(id: "pgc", title: "番剧", kind: "grid"),
                    CoreChannelTab(id: "live", title: "直播", kind: "live"),
                    CoreChannelTab(id: "mine", title: "我的", kind: "mine")
                ],
                defaultChannel: "home",
                collectLabel: "收藏",
                loginOptional: false,
                signedOutHint: "未登录 B站：推荐与热门照常看，登录后动态、收藏夹与历史才会出现。",
                supportsFolders: true,
                landscapeGrid: true
            )
        default:
            return nil
        }
    }

    /// 是否走通用模式浏览器（发现页入口分流用）。
    static func usesModeBrowser(_ platform: DiscoverPlatform) -> Bool {
        spec(for: platform) != nil
    }
}

/// 内核卡片 → 现有详情/播放器管线的 HGSeries。字段尽量带全：
/// badge/score 进 tags 供详情页展示，aspect 决定封面横竖（番剧 3:4 不被拉成 16:9）。
extension CoreMediaCard {
    func hgSeries(source: DramaSource) -> HGSeries {
        var tags: [String] = []
        if let badge, !badge.isEmpty { tags.append(badge) }
        if let score, !score.isEmpty { tags.append(score + "分") }
        if isLiveCard { tags.append("直播") }
        let portrait: Bool
        switch aspect {
        case "3:4", "9:16", "2:3": portrait = true
        case "16:9", "4:3", "1:1": portrait = false
        default: portrait = isVertical == true
        }
        return HGSeries(
            source: source,
            seriesId: id,
            title: (title?.isEmpty == false) ? title! : "未命名",
            cover: CoreModeProvider.coverURL(cover) ?? "",
            subtitle: subtitle,
            author: author,
            episodeCount: totalEpisodes ?? 0,
            duration: durationSec ?? 0,
            followCount: Int(extra?["followCount"]?.intValue ?? 0),
            orientation: portrait ? "portrait" : "landscape",
            tags: tags
        )
    }

    /// 卡片下方的次要行：作者 · 副标题（播放量/更新状态），没有就留空。
    var modeMetaLine: String {
        [author, subtitle]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// 封面角标：时长 / 集数 / 直播，优先内核 badge。
    var modeCoverBadge: String? {
        if isLiveCard { return "直播" }
        if let badge, !badge.isEmpty { return badge }
        if let totalEpisodes, totalEpisodes > 1 { return "全\(totalEpisodes)集" }
        if let durationSec, durationSec > 0 { return Fmt.clock(durationSec) }
        return nil
    }
}
