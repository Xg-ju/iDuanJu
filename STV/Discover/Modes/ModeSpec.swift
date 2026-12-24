import SwiftUI

/// 通用模式浏览器的模式规格：骨架照 MyDouyin `BrowseStyle.of` 分
/// （红果/人人 = 海报网格、B站/YouTube = 横版网格），页面编排照
/// `editorialSections`（hero 轮播 → Top 10 → 货架 → 网格）。
/// 新模式接入 = 加一条规格，页面结构不变。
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
    /// 海报网格封面宽/高（上游 posterGrid aspectOverride）：红果 3:4、人人 2:3。
    var posterAspect: CGFloat = DS.Poster.aspect
    /// Top 10 横滑榜（上游只有红果与 poster 类模式有；B站/YouTube 横版没有）。
    var showsTop10: Bool = false
    /// 顶栏账号胶囊：通用规格平台只在支持网页登录时给（与旧 PlatformHome 一致），
    /// 已知模式恒给（账号页含多账号切换）。
    var showsAccount: Bool = true

    /// 网格分区标题（上游 editorialSections 的 gridTitle）；nil = 不画标题。
    func gridTitle(channelId: String) -> String? {
        switch mode {
        case "hongguo":
            switch channelId {
            case "rank": return "完整榜单"
            case "track": return "我的追剧单"
            default: return "全部剧场"
            }
        case "renren":
            return "全部片单"
        default:
            return nil
        }
    }

    /// Top 10 标题；nil = 该频道不画（红果追剧频道上游不画）。
    func top10Title(channelId: String) -> String? {
        guard showsTop10 else { return nil }
        switch mode {
        case "hongguo":
            if channelId == "track" { return nil }
            return channelId == "rank" ? "Top 10 飙升热榜" : "Top 10 热播榜"
        case "renren":
            if channelId == "mine" { return nil }
            return "Top 10 口碑热播"
        default:
            return "Top 10 热播片单"
        }
    }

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
                defaultFilters: ["discover": ["theme": "all"]],
                showsTop10: true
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
        case "renren":
            // 兜底频道照内核 mode_renren.go Channels（分类频道 cat:* 由内核下发）。
            return ModeSpec(
                mode: "renren",
                fallbackChannels: [
                    CoreChannelTab(id: "home", title: "精选", kind: "shelves"),
                    CoreChannelTab(id: "filter", title: "分类", kind: "grid"),
                    CoreChannelTab(id: "rank", title: "榜单", kind: "grid"),
                    CoreChannelTab(id: "mine", title: "追剧", kind: "mine")
                ],
                defaultChannel: "home",
                collectLabel: "追剧",
                loginOptional: true,
                signedOutHint: nil,
                supportsFolders: false,
                landscapeGrid: false,
                posterAspect: DS.Poster.tallAspect,
                showsTop10: true
            )
        case "youtube":
            // 兜底频道照内核 mode_youtube.go ytChannels。
            return ModeSpec(
                mode: "youtube",
                fallbackChannels: [
                    CoreChannelTab(id: "home", title: "首页", kind: "grid"),
                    CoreChannelTab(id: "subs", title: "订阅", kind: "grid"),
                    CoreChannelTab(id: "music", title: "音乐", kind: "grid"),
                    CoreChannelTab(id: "news", title: "新闻", kind: "grid"),
                    CoreChannelTab(id: "courses", title: "课程", kind: "grid"),
                    CoreChannelTab(id: "sports", title: "体育", kind: "grid"),
                    CoreChannelTab(id: "live", title: "直播", kind: "live"),
                    CoreChannelTab(id: "library", title: "媒体库", kind: "mine")
                ],
                defaultChannel: "home",
                collectLabel: "收藏",
                loginOptional: false,
                signedOutHint: "未登录 YouTube：首页与探索照常看，登录后订阅与媒体库才会出现。",
                supportsFolders: false,
                landscapeGrid: true
            )
        default:
            // 通用规格（收敛批6：PlatformHome 旧路径删除合并到这里）：
            // 懂片帝/TikTok/番茄/微信读书/小红书/知乎/TVBox 与动态插件平台
            // 都是平台模式，feed/search 同一接口；频道以平台下发为准，
            // 兜底用上次缓存的频道，没有就先给「首页」占位等下发覆盖。
            let cached = CoreChannelCache.shared.channels(platform.mode)
            let fallback = cached.isEmpty
                ? [CoreChannelTab(id: "home", title: "首页", kind: "grid")]
                : cached.map { CoreChannelTab(id: $0.id, title: $0.title, kind: "grid") }
            return ModeSpec(
                mode: platform.mode,
                fallbackChannels: fallback,
                defaultChannel: fallback.first?.id ?? "home",
                collectLabel: "收藏",
                loginOptional: false,
                signedOutHint: nil,
                supportsFolders: false,
                landscapeGrid: platform.kind == .video && !platform.isVertical,
                showsAccount: platform.supportsCookieLogin
            )
        }
    }

    /// 是否走通用模式浏览器：全部平台模式都走（特殊页抖音/直播/IPTV/喜马拉雅
    /// 在发现页先行分流，不到这里）。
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
