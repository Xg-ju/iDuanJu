import Foundation

/// 把一个 MyDouyin 内核模式（`douyin` / `renren`）接成 AidenK 的 `SiteProvider`，
/// 这样详情页、竖屏播放器、选集、追剧全都复用现有管线，不再另写一套 UI。
struct CoreModeProvider: SiteProvider {
    let source: DramaSource
    let mode: String

    /// 频道在第一次拿到内核 `channels` 之前的兜底（内核不可用时至少还有条目，能显示错误原因）。
    var categories: [SiteCategory] {
        let cached = CoreChannelCache.shared.channels(mode)
        if !cached.isEmpty { return cached }
        return CoreModeProvider.fallback[mode] ?? []
    }

    static let fallback: [String: [SiteCategory]] = [
        "douyin": [
            SiteCategory(id: "recommend", title: "推荐", path: "recommend"),
            SiteCategory(id: "picks", title: "精选", path: "picks"),
            SiteCategory(id: "live", title: "直播", path: "live")
        ],
        "hongguo": [
            SiteCategory(id: "discover", title: "推荐", path: "discover"),
            SiteCategory(id: "live_action", title: "真人剧", path: "live_action"),
            SiteCategory(id: "comic", title: "漫剧", path: "comic"),
            SiteCategory(id: "rank", title: "榜单", path: "rank"),
            SiteCategory(id: "track", title: "追剧", path: "track")
        ],
        "bili": [
            SiteCategory(id: "home", title: "首页", path: "home"),
            SiteCategory(id: "dynamic", title: "动态", path: "dynamic"),
            SiteCategory(id: "hot", title: "热门", path: "hot"),
            SiteCategory(id: "pgc", title: "番剧", path: "pgc"),
            SiteCategory(id: "live", title: "直播", path: "live"),
            SiteCategory(id: "mine", title: "我的", path: "mine")
        ],
        // TVBox 内核频道 discover/library/disk/live/sources；通用页只铺
        // shelves/grid 两种，disk/live/sources 由片源管理页承担。
        "tvbox": [
            SiteCategory(id: "discover", title: "发现", path: "discover"),
            SiteCategory(id: "library", title: "片库", path: "library")
        ],
        "renren": [
            SiteCategory(id: "home", title: "精选", path: "home"),
            SiteCategory(id: "filter", title: "分类", path: "filter"),
            SiteCategory(id: "rank", title: "榜单", path: "rank")
        ]
    ]

    func list(_ c: SiteCategory, page: Int) async throws -> HGPage {
        let target = page < 1 ? 1 : page
        let cursor = target == 1 ? "" : await CoreCursorStore.shared.cursor("\(mode)|\(c.id)|\(target)")
        let feed = try await CoreModeClient.shared.feed(mode, channel: c.id, cursor: cursor)
        var cards = feed.items ?? []
        if cards.isEmpty { cards = (feed.shelves ?? []).flatMap { $0.items ?? [] } }
        if cards.isEmpty, let hero = feed.hero { cards = [hero] }
        if let next = feed.nextCursor, !next.isEmpty, feed.hasMore == true || !cards.isEmpty {
            await CoreCursorStore.shared.set("\(mode)|\(c.id)|\(target + 1)", next)
        }
        return HGPage(items: cards.map { series(from: $0) }, hasMore: feed.hasMore ?? false, nextOffset: target + 1, nextCursor: feed.nextCursor)
    }

    func search(_ q: String, page: Int) async throws -> HGPage {
        let keyword = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return HGPage(items: [], hasMore: false) }
        let cursor = page <= 1 ? "" : await CoreCursorStore.shared.cursor("\(mode)|search|\(page)")
        let cards = try await CoreModeClient.shared.search(mode, keyword: keyword, cursor: cursor)
        return HGPage(items: cards.map { series(from: $0) }, hasMore: !cards.isEmpty, nextOffset: page + 1)
    }

    func detail(_ s: HGSeries) async throws -> HGSeriesDetail {
        let d = try await CoreModeClient.shared.detail(mode, id: s.seriesId)
        let card = d.card
        let routes = d.routes ?? []
        var lines: [HGPlayLine] = []
        for (i, route) in routes.enumerated() {
            let episodes = (route.episodes ?? []).enumerated().map { pair -> HGEpisode in
                let offset = pair.offset
                let ep = pair.element
                let fallback = "第\(offset + 1)集"
                return HGEpisode(
                    ep: offset + 1,
                    vid: ep.id.isEmpty ? "\(mode)-\(offset)" : ep.id,
                    duration: ep.durationSec ?? 0,
                    title: (ep.title?.isEmpty == false) ? (ep.title ?? fallback) : fallback
                )
            }
            guard !episodes.isEmpty else { continue }
            let name = route.name?.isEmpty == false ? route.name! : "线路\(i + 1)"
            lines.append(HGPlayLine(id: route.id.isEmpty ? "route\(i)" : route.id, name: name, episodes: episodes))
        }
        let first = lines.first
        return HGSeriesDetail(
            source: source,
            seriesId: s.seriesId,
            title: card.title?.isEmpty == false ? card.title! : s.title,
            cover: CoreModeProvider.coverURL(card.cover) ?? s.cover,
            desc: d.description ?? "",
            author: (card.author?.isEmpty == false) ? card.author : nil,
            actors: d.actors ?? [],
            onlineTime: 0,
            totalEps: max(card.totalEpisodes ?? 0, first?.episodes.count ?? 0),
            episodes: first?.episodes ?? [],
            relatedSeries: (d.related ?? []).map { series(from: $0) },
            tags: d.tags ?? [],
            favoriteCount: Int(card.extra?["followCount"]?.intValue
                ?? card.extra?["favoriteCount"]?.intValue ?? 0),
            episodeLabel: card.subtitle ?? "",
            rating: Double(card.score ?? "") ?? 0
        )
        .withLines(lines)
    }

    func resolve(_ s: HGSeries, _ ep: HGEpisode) async throws -> HGResolvedVideo {
        let index = max(0, ep.ep - 1)
        // B站合集/收藏夹的集是另一个 BV 号（vid 即 BVID），带 episodeId 让内核定位；
        // 其他模式保持旧行为不传，避免改变已验证的播放路径。
        let session = try await CoreModeClient.shared.play(
            mode: mode, id: s.seriesId, episodeIndex: index, routeID: "",
            episodeId: mode == "bili" ? ep.vid : "")
        guard let raw = session.streamUrl, !raw.isEmpty, let url = CoreModeProvider.streamURL(raw) else {
            throw ProviderError.upstream("\(source.label) 没有给出可播放地址（可能需要登录或该集在会员里）")
        }
        let kind: MediaKind = (session.streamType ?? "").lowercased().contains("hls") ? .hls : .mp4Clear
        let streamString = url.absoluteString
        let stream = HGStream(
            streamId: nil,
            quality: nil,
            url: streamString,
            key: "",
            kind: kind,
            headers: session.headers ?? [:]
        )
        // 点播弹幕（B站/红果）：内核 endpoint 拼成带 token 的绝对地址，
        // 播放器现有弹幕管线（DanmakuFile）直接拉，逐段合并在那边处理。
        var danmakuURL: String?
        if session.danmaku?.supported == true,
           (session.danmaku?.mode ?? "vod") == "vod",
           let endpoint = session.danmaku?.endpoint, !endpoint.isEmpty {
            danmakuURL = await CoreModeClient.shared.absoluteCoreURL(endpoint)
        }
        return HGResolvedVideo(
            vid: ep.vid,
            url: streamString,
            key: nil,
            duration: session.durationSec.map { Double($0) },
            expiresAt: nil,
            err: nil,
            streams: [stream],
            danmaku: danmakuURL
        )
    }

    // MARK: Mapping

    private func series(from card: CoreMediaCard) -> HGSeries {
        HGSeries(
            source: source,
            seriesId: card.id,
            title: card.title?.isEmpty == false ? card.title! : "未命名",
            cover: CoreModeProvider.coverURL(card.cover) ?? "",
            subtitle: card.subtitle,
            author: card.author,
            episodeCount: card.totalEpisodes ?? 0,
            duration: card.durationSec ?? 0,
            playCount: 0,
            followCount: 0,
            onlineTime: 0,
            orientation: (card.isVertical ?? false) || card.aspect == "9:16" ? "portrait" : nil
        )
    }

    static func coverURL(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        if raw.hasPrefix("//") { return "https:" + raw }
        return raw
    }

    static func streamURL(_ raw: String) -> URL? {
        if raw.hasPrefix("//") { return URL(string: "https:" + raw) }
        if raw.hasPrefix("http") { return URL(string: raw) }
        return nil
    }
}

/// `HGSeriesDetail` 的 `lines` 只能通过成员初始化给值，这里补一个小工具避免调用处过长。
private extension HGSeriesDetail {
    func withLines(_ lines: [HGPlayLine]) -> HGSeriesDetail {
        guard !lines.isEmpty else { return self }
        var copy = self
        copy.lines = lines
        return copy
    }
}

/// 频道目录：内核 `channels` 拉一次就缓存，`SiteProvider.categories` 是同步属性，不能在里面等网络。
final class CoreChannelCache: @unchecked Sendable {
    static let shared = CoreChannelCache()
    private var byMode: [String: [String]] = [:]
    private var titles: [String: [String: String]] = [:]

    func channels(_ mode: String) -> [SiteCategory] {
        guard let ids = byMode[mode] else { return [] }
        let names = titles[mode] ?? [:]
        return ids.map { SiteCategory(id: $0, title: names[$0] ?? $0, path: $0) }
    }

    func store(_ mode: String, channels: [CoreChannelTab]) {
        byMode[mode] = channels.map(\.id)
        titles[mode] = Dictionary(channels.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
    }
}

/// 翻页游标是内核给的不透明字符串，按「模式|频道|页码」记住下一页的那一个。
actor CoreCursorStore {
    static let shared = CoreCursorStore()
    private var map: [String: String] = [:]

    func cursor(_ key: String) -> String { map[key] ?? "" }
    func set(_ key: String, _ value: String) {
        map[key] = value
        if map.count > 200 { map.removeAll() }
    }
    func clear() { map.removeAll() }
}
