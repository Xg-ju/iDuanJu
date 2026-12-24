import Foundation

// MARK: - Wire models (contract §6 of MyDouyin's local API)
//
// 字段对齐上游 `internal/core/model.go`。全部可选 + 解码容错：内核比 App 新
// （字段只增）或旧（字段缺失）都不能让整页解码失败。

/// `extra` 是内核的开放字典（计数、作者头像、图文张数、作者卡粉丝数……），
/// 值类型不固定，用小枚举兜住 string / number / bool。
enum CoreExtraValue: Decodable, Hashable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let value = try? c.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? c.decode(Double.self) {
            self = .number(value)
        } else if let value = try? c.decode(String.self) {
            self = .string(value)
        } else {
            self = .null // 嵌套对象/数组用不到，按空处理而不是整卡失败
        }
    }

    var stringValue: String? { if case .string(let v) = self { return v }; return nil }
    var intValue: Int64? {
        switch self {
        case .number(let v): return Int64(v)
        case .string(let v): return Int64(v)
        default: return nil
        }
    }
    var boolValue: Bool? { if case .bool(let v) = self { return v }; return nil }
}

struct CoreMediaCard: Decodable, Hashable, Identifiable {
    var source: String?
    var id: String
    var title: String?
    var subtitle: String?
    var author: String?
    /// 作者 secUID（抖音）；作者页走 `author:{authorId}` 伪频道。
    var authorId: String?
    var cover: String?
    var coverFormat: String?
    var aspect: String?
    var badge: String?
    var score: String?
    var durationSec: Int?
    var progressSec: Int?
    var episode: Int?
    var totalEpisodes: Int?
    var isLive: Bool?
    var isVertical: Bool?
    /// Kernel-reported collect state when present (older kernels omit it;
    /// `extra` keys below cover the variants seen in the wild).
    var collected: Bool?
    var extra: [String: CoreExtraValue]?

    /// Seeded collect state from the card itself, nil when the kernel
    /// didn't say either way.
    var seededCollected: Bool? {
        if let collected { return collected }
        for key in ["collected", "isCollected", "favorite", "isFavorite", "tracked", "isTracked"] {
            if let v = extra?[key]?.boolValue { return v }
        }
        return nil
    }

    // 抖音卡片 extra 里的现成计数（内核 shortCard 写入），不用等 play。
    var authorAvatar: String? { extra?["authorAvatar"]?.stringValue }
    var likeCount: Int64? { extra?["likes"]?.intValue }
    var commentCount: Int64? { extra?["comments"]?.intValue }
    var collectCount: Int64? { extra?["collects"]?.intValue }
    var shareCount: Int64? { extra?["shares"]?.intValue }
    /// 图文帖图片张数；>0 即图文（请求带 `X-MyDouyin-Photos: 1` 内核才给）。
    var photoCount: Int64? { extra?["photoCount"]?.intValue }
    var isPhotosPost: Bool { (photoCount ?? 0) > 0 }
    var isLiveCard: Bool { isLive == true || id.hasPrefix("live:") }
    /// 发布时间（内核 extra["pubTime"]，如 "2026-12-13" 或秒级时间戳）→ 作者名后的日期文案。
    var pubTimeText: String? {
        let date: Date?
        if let raw = extra?["pubTime"]?.stringValue {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.count >= 10 {
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX")
                f.dateFormat = "yyyy-MM-dd"
                date = f.date(from: String(text.prefix(10)))
            } else if let value = Double(text), value > 0 {
                date = Date(timeIntervalSince1970: value > 10_000_000_000 ? value / 1000 : value)
            } else { date = nil }
        } else if let value = extra?["pubTime"]?.intValue, value > 0 {
            let seconds = value > 10_000_000_000 ? Double(value) / 1000 : Double(value)
            date = Date(timeIntervalSince1970: seconds)
        } else { date = nil }
        guard let date else { return nil }
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "今天" }
        if cal.isDateInYesterday(date) { return "昨天" }
        let parts = cal.dateComponents([.year, .month, .day], from: date)
        guard let month = parts.month, let day = parts.day else { return nil }
        if parts.year == cal.component(.year, from: Date()) { return "\(month)月\(day)日" }
        return "\(parts.year ?? 0)年\(month)月\(day)日"
    }
}

struct CoreShelf: Decodable, Hashable {
    var id: String?
    var title: String?
    var aspect: String?
    var items: [CoreMediaCard]?
    var hasMore: Bool?
    var cursor: String?
}

struct CoreFilterOption: Decodable, Hashable {
    var value: String
    var label: String
}

struct CoreFilterGroup: Decodable, Hashable {
    var key: String
    var label: String
    var options: [CoreFilterOption]?
}

struct CoreFeedPage: Decodable {
    var hero: CoreMediaCard?
    var shelves: [CoreShelf]?
    var items: [CoreMediaCard]?
    var filters: [CoreFilterGroup]?
    var nextCursor: String?
    var hasMore: Bool?
    /// `author:{id}` + `filter=at=…` 定位进入时往前翻的游标。
    var prevCursor: String?
}

struct CoreChannelTab: Decodable, Hashable {
    var id: String
    var title: String
    var kind: String?
}

struct CoreModeInfo: Decodable, Identifiable, Hashable {
    var id: String
    var name: String?
    var label: String?
    /// 内核分组（`short_video` / `vod_drama` / `live_hub` / `read_listen` …），
    /// 发现页按它 + capabilities 归到内容形态组。
    var group: String?
    var isVertical: Bool?
    var ready: Bool?
    var signedIn: Bool?
    var needsLogin: Bool?
    /// 内核判定当前缺海外代理（TikTok / YouTube 或 `proxy` 策略插件）。
    var needsProxy: Bool?
    var accentColor: String?
    var capabilities: [String]?
    var iconUrl: String?
    var isPlugin: Bool?
    /// 插件布局提示（`waterfall` / `timeline` / `feed`）。
    var layout: String?
}

struct CoreEpisode: Decodable, Hashable {
    var index: Int
    var id: String
    var title: String?
    var durationSec: Int?
}

struct CoreRoute: Decodable, Hashable {
    var id: String
    var name: String?
    var episodes: [CoreEpisode]?
}

struct CoreDetail: Decodable {
    var card: CoreMediaCard
    var description: String?
    var routes: [CoreRoute]?
    var related: [CoreMediaCard]?
    var actors: [String]?
    var tags: [String]?
    var year: String?
    var area: String?
    var canCollect: Bool?
    var collected: Bool?
    var canFollow: Bool?
    var followed: Bool?
}

/// 互动状态 + 计数：`PlaySession.actions` 与 `POST /play/interact` 返回同构。
struct CorePlayActions: Decodable, Hashable {
    var canLike: Bool?
    var liked: Bool?
    var canCollect: Bool?
    var collected: Bool?
    var canFollow: Bool?
    var followed: Bool?
    var coined: Bool?
    var likeCount: Int64?
    var coinCount: Int64?
    var favoriteCount: Int64?
    var shareCount: Int64?
    var commentCount: Int64?
}

struct CoreQuality: Decodable, Hashable, Identifiable {
    var id: String
    var label: String
    var active: Bool?
}

struct CoreDanmakuInfo: Decodable, Hashable {
    var supported: Bool?
    /// `vod` 点播 / `live` 直播 WS。
    var mode: String?
    var endpoint: String?
    var wsEndpoint: String?
}

/// 图文帖的一张图；此时 `streamUrl` 是配乐。
struct CoreSessionPhoto: Decodable, Hashable {
    var url: String
    var width: Int?
    var height: Int?
}

struct CorePlaySession: Decodable {
    var sessionId: String?
    var source: String?
    var id: String?
    var title: String?
    var subtitle: String?
    var author: String?
    var authorId: String?
    var authorAvatar: String?
    var cover: String?
    var description: String?
    var isLive: Bool?
    var streamUrl: String?
    var streamType: String?
    var headers: [String: String]?
    var audioUrl: String?
    var isVertical: Bool?
    var aspectRatio: Double?
    var durationSec: Int?
    var resumePositionSec: Int?
    var qualities: [CoreQuality]?
    var episodes: [CoreEpisode]?
    var currentEpisodeIndex: Int?
    var danmaku: CoreDanmakuInfo?
    var actions: CorePlayActions?
    var photos: [CoreSessionPhoto]?
}

// MARK: 评论 / 表情 / 弹幕

struct CoreCommentSegment: Decodable, Hashable {
    /// text / emote / mention / url / search；emote 时 text 是 `[doge]` 码、url 是图。
    var kind: String
    var text: String
    var url: String?
    var size: Int?
}

struct CoreCommentReply: Decodable, Hashable, Identifiable {
    var id: String?
    var author: String
    var avatar: String?
    var replyTo: String?
    var text: String
    var timeText: String?
    var location: String?
    var likeCount: Int64?
    var liked: Bool?
    var images: [String]?
    var segments: [CoreCommentSegment]?
}

struct CoreComment: Decodable, Hashable, Identifiable {
    var id: String
    var author: String
    var avatar: String?
    var text: String
    var timeText: String?
    var location: String?
    var replyTo: String?
    var score: String?
    var likeCount: Int64?
    var liked: Bool?
    var replyCount: Int64?
    var pinned: Bool?
    var level: Int?
    var vip: Bool?
    var isAuthor: Bool?
    var images: [String]?
    var replies: [CoreCommentReply]?
    var segments: [CoreCommentSegment]?
}

struct CoreCommentPage: Decodable {
    var items: [CoreComment]?
    var nextCursor: String?
    var hasMore: Bool?
    var canPost: Bool?
    var total: Int64?
}

struct CoreEmote: Decodable, Hashable {
    /// 插入评论的码，如 `[微笑]`；颜文字包里就是颜文字本身。
    var text: String
    var url: String?
}

struct CoreEmotePackage: Decodable, Hashable, Identifiable {
    var id: String
    var title: String
    var icon: String?
    /// true = 纯文本（颜文字）包，emote 无图。
    var text: Bool?
    var emotes: [CoreEmote]?
}

struct CoreDanmakuItem: Decodable, Hashable {
    var timeSec: Double
    var text: String
    var color: String?
    /// 1 滚动 / 4 底部 / 5 顶部。
    var mode: Int?
    var size: Int?
    var user: String?
    var badge: String?
}

struct CoreSearchSection: Decodable {
    var source: String?
    var kind: String?
    var label: String?
    var items: [CoreMediaCard]?
    var nextCursor: String?
    var error: String?
    var errorCode: String?
}

struct CoreAuthState: Decodable {
    var signedIn: Bool?
    var account: String?
    var canQr: Bool?
    var canImport: Bool?
    var multiAccount: Bool?
}

/// One picture inside a chapter (fanqie / weread / 漫画插件).
struct CoreReadImage: Decodable, Hashable {
    var index: Int?
    var url: String
    var ratio: Double?
}

/// `GET /api/v1/modes/{mode}/chapter` —— 文本模式的章节正文。
struct CoreChapter: Decodable {
    var title: String?
    var index: Int?
    var total: Int?
    var paragraphs: [String]?
    var images: [CoreReadImage]?
    var locked: Bool?
    var notice: String?
    var prevId: String?
    var nextId: String?

    private enum CodingKeys: String, CodingKey {
        case title, index, total, paragraphs, images, locked, notice
        case prevId, nextId, prevID, nextID
        case snakePrev = "prev_id"
        case snakeNext = "next_id"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        index = try c.decodeIfPresent(Int.self, forKey: .index)
        total = try c.decodeIfPresent(Int.self, forKey: .total)
        paragraphs = try c.decodeIfPresent([String].self, forKey: .paragraphs)
        images = try c.decodeIfPresent([CoreReadImage].self, forKey: .images)
        locked = try c.decodeIfPresent(Bool.self, forKey: .locked)
        notice = try c.decodeIfPresent(String.self, forKey: .notice)
        prevId = try c.decodeIfPresent(String.self, forKey: .prevId)
            ?? c.decodeIfPresent(String.self, forKey: .prevID)
            ?? c.decodeIfPresent(String.self, forKey: .snakePrev)
        nextId = try c.decodeIfPresent(String.self, forKey: .nextId)
            ?? c.decodeIfPresent(String.self, forKey: .nextID)
            ?? c.decodeIfPresent(String.self, forKey: .snakeNext)
    }
}

// MARK: - 内核错误（contract §4）

/// 内核错误信封 `{error:{code,message,action,verify}}` 的类型化版本。
/// 写操作撞风控时 code=`need_verify`（或 action=`companion` 且文案含「验证」）：
/// iOS 没有桌面签名页，只能引导去网页/官方 App 过验证，绝不假装成功。
struct CoreAPIError: LocalizedError {
    var code: String
    var message: String
    var action: String?
    var status: Int
    var verifyPageURL: String?

    var errorDescription: String? { message }
    var isNeedVerify: Bool {
        code == "need_verify" || (action == "companion" && message.contains("验证"))
    }
    var isNeedLogin: Bool { code == "need_login" || action == "login" }
    var isUnsupported: Bool { code == "unsupported" }
}

struct CoreModesResponse: Decodable { var modes: [CoreModeInfo]? }
private struct CoreAuthStatusResponse: Decodable { var modes: [String: CoreAuthState]? }
private struct CoreChannelsResponse: Decodable { var channels: [CoreChannelTab]? }
private struct CoreSearchResponse: Decodable { var sections: [CoreSearchSection]? }
private struct CoreEmotesResponse: Decodable { var packages: [CoreEmotePackage]? }
private struct CoreDanmakuResponse: Decodable { var items: [CoreDanmakuItem]? }
private struct CoreSuggestResponse: Decodable {
    var suggestions: [String]?
    var hot: [String]?
    var recent: [String]?
}
private struct CoreOKResponse: Decodable { var ok: Bool? }
private struct CoreCommentLikeResponse: Decodable { var liked: Bool? }
private struct CoreErrorEnvelope: Decodable {
    struct Verify: Decodable { var pageUrl: String?; var probeUrl: String? }
    struct Body: Decodable {
        var code: String?
        var message: String?
        var action: String?
        var verify: Verify?
    }
    var error: Body?
}

// MARK: - Client

/// 只跟本机内核说话：先 `MyDouyinCoreStart` 拿 `apiBaseUrl`，之后所有请求打本地 HTTP。
actor CoreModeClient {
    static let shared = CoreModeClient()

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 45
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    func modeInfo(_ mode: String) async throws -> CoreModeInfo? {
        let response: CoreModesResponse = try await get("/api/v1/modes")
        return response.modes?.first { $0.id == mode }
    }

    func channels(_ mode: String) async throws -> [CoreChannelTab] {
        let response: CoreChannelsResponse = try await get("/api/v1/modes/\(mode)/channels")
        return response.channels ?? []
    }

    /// - Parameters:
    ///   - filter: 内核筛选串，如精选分类 `tab=3`、作者定位 `at=<videoId>`。
    ///   - photos: true 时带 `X-MyDouyin-Photos: 1`，图文帖才进列表。
    ///     只给能展示图文的页面（抖音全屏流）开；网格页不开，避免点进去只有配乐。
    func feed(_ mode: String, channel: String, cursor: String,
              filter: String = "", photos: Bool = false) async throws -> CoreFeedPage {
        var query = [URLQueryItem(name: "channel", value: channel)]
        if !cursor.isEmpty { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        if !filter.isEmpty { query.append(URLQueryItem(name: "filter", value: filter)) }
        return try await get("/api/v1/modes/\(mode)/feed", query: query, photos: photos)
    }

    func detail(_ mode: String, id: String) async throws -> CoreDetail {
        try await get("/api/v1/modes/\(mode)/detail", query: [URLQueryItem(name: "id", value: id)])
    }

    func play(_ mode: String, id: String, episodeIndex: Int, routeID: String,
              quality: String = "", photos: Bool = false) async throws -> CorePlaySession {
        var body: [String: Any] = ["source": mode, "id": id, "episodeIndex": max(0, episodeIndex)]
        if !routeID.isEmpty { body["routeId"] = routeID }
        if !quality.isEmpty { body["quality"] = quality }
        return try await post("/api/v1/play", body: body, photos: photos)
    }

    /// 释放播放会话（预加载池淘汰/切频道时调用，失败无所谓）。
    func closePlay(sessionId: String) async {
        guard !sessionId.isEmpty else { return }
        let _: CoreOKResponse? = try? await send("/api/v1/play/\(sessionId)",
                                                  query: [], method: "DELETE", body: nil, photos: false)
    }

    func search(_ mode: String, keyword: String, cursor: String) async throws -> [CoreMediaCard] {
        try await searchSections(mode, keyword: keyword, cursor: cursor)
            .flatMap { $0.items ?? [] }
    }

    /// 单模式搜索的分类结果（视频/用户/直播等 section），抖音搜索页用。
    func searchSections(_ mode: String, keyword: String, cursor: String) async throws -> [CoreSearchSection] {
        var query = [
            URLQueryItem(name: "mode", value: mode),
            URLQueryItem(name: "q", value: keyword)
        ]
        if !cursor.isEmpty { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        let response: CoreSearchResponse = try await get("/api/v1/search", query: query, photos: true)
        return response.sections ?? []
    }

    /// 搜索建议 + 热搜 + 最近搜索。
    func searchSuggest(_ mode: String, keyword: String) async throws -> (suggestions: [String], hot: [String], recent: [String]) {
        let response: CoreSuggestResponse = try await get(
            "/api/v1/search/suggest",
            query: [URLQueryItem(name: "mode", value: mode), URLQueryItem(name: "q", value: keyword)]
        )
        return (response.suggestions ?? [], response.hot ?? [], response.recent ?? [])
    }

    /// 文本模式的章节正文（番茄小说 / 微信读书 / 漫画）。
    func chapter(mode: String, book: String, item: String) async throws -> CoreChapter {
        var query = [URLQueryItem(name: "book", value: book)]
        if !item.isEmpty { query.append(URLQueryItem(name: "item", value: item)) }
        return try await get("/api/v1/modes/\(mode)/chapter", query: query)
    }

    // MARK: 互动（写）

    /// 真互动：`like` / `collect` / `follow` / `dislike`（不感兴趣，本地生效）。
    /// 返回内核确认后的 actions；撞风控抛 `CoreAPIError`（`isNeedVerify`）。
    func interact(mode: String, id: String, authorId: String,
                  action: String, on: Bool) async throws -> CorePlayActions {
        var body: [String: Any] = ["source": mode, "id": id, "action": action, "on": on]
        if !authorId.isEmpty { body["authorId"] = authorId }
        return try await post("/api/v1/play/interact", body: body)
    }

    /// 观看历史回写：内核记 hub 历史并上报平台（抖音观看历史）。失败静默。
    func reportProgress(mode: String, card: CoreMediaCard,
                        positionSec: Int, durationSec: Int, finished: Bool) async {
        var cardBody: [String: Any] = ["source": mode, "id": card.id]
        if let title = card.title { cardBody["title"] = title }
        if let author = card.author { cardBody["author"] = author }
        if let authorId = card.authorId { cardBody["authorId"] = authorId }
        if let cover = card.cover { cardBody["cover"] = cover }
        if let isLive = card.isLive { cardBody["isLive"] = isLive }
        let body: [String: Any] = [
            "source": mode, "id": card.id, "episodeIndex": 0,
            "positionSec": max(0, positionSec),
            "durationSec": max(0, durationSec),
            "finished": finished, "card": cardBody
        ]
        let _: CoreOKResponse? = try? await post("/api/v1/play/progress", body: body)
    }

    // MARK: 评论 / 表情 / 弹幕

    func comments(mode: String, id: String, cursor: String) async throws -> CoreCommentPage {
        var query = [URLQueryItem(name: "id", value: id)]
        if !cursor.isEmpty { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await get("/api/v1/modes/\(mode)/comments", query: query)
    }

    /// 楼中楼：展开某条评论的二级回复。
    func commentReplies(mode: String, id: String, replyId: String, cursor: String) async throws -> CoreCommentPage {
        var query = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "replyId", value: replyId)]
        if !cursor.isEmpty { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await get("/api/v1/modes/\(mode)/comments", query: query)
    }

    /// 发评论/回复（`replyId` 是楼层，`replyToReplyId` 是楼中楼里具体那条）。
    func postComment(mode: String, id: String, text: String,
                     replyId: String = "", replyToReplyId: String = "") async throws -> CoreComment {
        var body: [String: Any] = ["id": id, "text": text]
        if !replyId.isEmpty { body["replyId"] = replyId }
        if !replyToReplyId.isEmpty { body["replyToReplyId"] = replyToReplyId }
        return try await post("/api/v1/modes/\(mode)/comments", body: body)
    }

    func likeComment(mode: String, id: String, commentId: String, like: Bool) async throws {
        let _: CoreCommentLikeResponse = try await post(
            "/api/v1/modes/\(mode)/comments/like",
            body: ["id": id, "commentId": commentId, "like": like]
        )
    }

    func emotes(mode: String) async throws -> [CoreEmotePackage] {
        let response: CoreEmotesResponse = try await get("/api/v1/modes/\(mode)/emotes")
        return response.packages ?? []
    }

    /// 点播弹幕（VOD）。`segment` 是内核分段序号，抖音一段约覆盖整条短视频，传 0。
    func danmaku(mode: String, id: String, episode: Int = 0, segment: Int = 0) async throws -> [CoreDanmakuItem] {
        let response: CoreDanmakuResponse = try await get("/api/v1/danmaku", query: [
            URLQueryItem(name: "source", value: mode),
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "ep", value: String(episode)),
            URLQueryItem(name: "seg", value: String(segment))
        ])
        return response.items ?? []
    }

    // MARK: Auth

    func authState(_ mode: String) async throws -> CoreAuthState? {
        let response: CoreAuthStatusResponse = try await get("/api/v1/auth/status")
        return response.modes?[mode]
    }

    /// 导入网页登录拿到的 Cookie，内核自己校验并保存。
    func importCookies(_ mode: String, cookieHeader: String) async throws -> CoreAuthState {
        let info = try await MyDouyinCoreRuntime.shared.info()
        guard let url = URL(string: info.apiBaseURL + "/api/v1/auth/\(mode)/import") else {
            throw ProviderError.invalid("内核地址无效：\(info.apiBaseURL)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data(cookieHeader.utf8)
        request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if !info.token.isEmpty { request.setValue("Bearer \(info.token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw Self.apiError(data: data, status: status, fallback: "导入登录失败（HTTP \(status)）")
        }
        guard let state = try? JSONDecoder().decode(CoreAuthState.self, from: data) else {
            throw ProviderError.upstream("内核返回的登录状态无法解析")
        }
        return state
    }

    // MARK: Transport

    // internal（非 private）：阶段 C 扩展文件复用同一传输层。
    func get<T: Decodable>(_ path: String, query: [URLQueryItem] = [],
                                   photos: Bool = false) async throws -> T {
        try await send(path, query: query, method: "GET", body: nil, photos: photos)
    }

    func post<T: Decodable>(_ path: String, body: [String: Any],
                                    photos: Bool = false) async throws -> T {
        let data = try JSONSerialization.data(withJSONObject: body)
        return try await send(path, query: [], method: "POST", body: data, photos: photos)
    }

    func send<T: Decodable>(_ path: String, query: [URLQueryItem], method: String,
                                    body: Data?, photos: Bool) async throws -> T {
        let info = try await MyDouyinCoreRuntime.shared.info()
        guard var components = URLComponents(string: info.apiBaseURL + path) else {
            throw ProviderError.invalid("内核地址无效：\(info.apiBaseURL)")
        }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw ProviderError.invalid("请求地址无效：\(path)") }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if photos { request.setValue("1", forHTTPHeaderField: "X-MyDouyin-Photos") }
        if !info.token.isEmpty { request.setValue("Bearer \(info.token)", forHTTPHeaderField: "Authorization") }

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw Self.apiError(data: data, status: status, fallback: "内核 HTTP \(status)")
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw ProviderError.upstream("内核返回无法解析：\(error.localizedDescription)")
        }
    }

    private static func apiError(data: Data, status: Int, fallback: String) -> CoreAPIError {
        let envelope = try? JSONDecoder().decode(CoreErrorEnvelope.self, from: data)
        let body = envelope?.error
        let raw = String(decoding: data.prefix(200), as: UTF8.self)
        return CoreAPIError(
            code: body?.code ?? "http_\(status)",
            message: body?.message ?? (raw.isEmpty ? fallback : "\(fallback) · \(raw)"),
            action: body?.action,
            status: status,
            verifyPageURL: body?.verify?.pageUrl
        )
    }
}
