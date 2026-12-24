import SwiftUI

/// 全局搜索里抖音结果的一条：统一成海报卡字段，点开走抖音全屏流定位播放。
/// （原首页「综合」混合流页已移除，其 model/view 一并删除；此类型仍被 GlobalSearchView 使用。）
struct MixedFeedItem: Identifiable, Hashable {
    enum Payload: Hashable {
        case series(HGSeries)
        case douyin(CoreMediaCard)
    }

    let id: String
    let platform: StageDPlatform
    var detail: String? = nil
    let title: String
    let cover: String
    var meta: String = ""
    var subtitle: String = ""
    let payload: Payload

    static func series(_ series: HGSeries, platform: StageDPlatform, detail: String?) -> MixedFeedItem {
        MixedFeedItem(
            id: "series:\(series.id)",
            platform: platform,
            detail: detail,
            title: series.title,
            cover: series.cover,
            meta: Fmt.meta(series),
            subtitle: series.author ?? series.subtitle ?? "",
            payload: .series(series)
        )
    }

    static func douyin(_ card: CoreMediaCard) -> MixedFeedItem {
        let likes = DouyinCount.text(card.likeCount).map { "♥ \($0)" } ?? ""
        let meta = card.isPhotosPost ? "图文 \(card.photoCount ?? 0)" : likes
        return MixedFeedItem(
            id: "douyin:\(card.id)",
            platform: .douyin,
            title: card.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? card.title! : "无标题",
            cover: CoreModeProvider.coverURL(card.cover) ?? "",
            meta: meta,
            subtitle: card.author.map { "@\($0)" } ?? "",
            payload: .douyin(card)
        )
    }

    static func hongguo(_ card: CoreMediaCard) -> MixedFeedItem {
        let series = card.hgSeries(source: .hongguo)
        var item = MixedFeedItem.series(series, platform: .hongguo, detail: nil)
        if item.meta.isEmpty { item.meta = card.modeCoverBadge ?? "" }
        if item.subtitle.isEmpty { item.subtitle = card.modeMetaLine }
        return item
    }
}
