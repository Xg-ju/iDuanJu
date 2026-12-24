import Foundation

// MARK: - Wire models (contract §6 of MyDouyin's local API)
//
// 字段对齐上游 `internal/core/model.go`。全部可选 + 解码容错：内核比 App 新
// （字段只增）或旧（字段缺失）都不能让整页解码失败。

/// `extra` 是内核的开放字典（计数、作者头像、图文张数、作者卡粉丝数……），
/// 值类型不固定，用小枚举兜住 string / number / bool。
enum CoreExtraValue: Decodable, Hashable {
    case string(String)
    /// 整数单独存：房间号等长 ID 走 Double 会丢精度（>2^53 舍入），
    /// 先按 Int64 解，解不出（小数/超范围）再落 Double。
    case int(Int64)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let value = try? c.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? c.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? c.decode(Double.self) {
            self = .number(value)
        } else if let value = try? c.decode(String.self) {
            self = .string(value)
        } else {
            self = .null // 嵌套对象/数组用不到，按空处理而不是整卡失败
        }
    }

    var stringValue: String? { if case .string(let v) = self { return v }; return nil }
    /// ID 类字段（roomId 等）内核可能给字符串也可能给数字，两种都认：
    /// 字符串去空白、空串按缺失；数字只认整数值，不拼出 "123.0"。
    var idStringValue: String? {
        switch self {
        case .string(let v):
            let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        case .int(let v):
            return String(v)
        case .number(let v) where v.isFinite && v == v.rounded():
            return String(format: "%.0f", v)
        default:
            return nil
        }
    }
    var intValue: Int64? {
        switch self {
        case .int(let v): return v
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
    /// 发布时间（内核 extra["pubTime"]）→ 作者名后的相对日期文案。
    /// 内核给的类型不固定：数字（秒/毫秒/微秒时间戳）、数字串、日期串
    /// （"2026-12-13" / "2026-12-13 10:30:00" / ISO8601 / "2026/12/13"）、
    /// 甚至现成相对串（"3天前"）都要认——旧版数字串长度 ≥10 时先被
    /// yyyy-MM-dd 分支吞掉解析失败，日期就不显示了。
    var pubTimeText: String? {
        guard let raw = extra?["pubTime"] else { return nil }
        switch raw {
        case .int(let value):
            return Self.relativeText(epoch: Double(value), hasTime: true)
        case .number(let value):
            return Self.relativeText(epoch: value, hasTime: true)
        case .string(let text):
            return Self.pubTimeText(fromString: text)
        case .bool, .null:
            return nil
        }
    }

    private static func pubTimeText(fromString raw: String) -> String? {
        let text = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: "\"")))
        guard !text.isEmpty else { return nil }
        // 内核已给相对串：直接用，不再解析。
        if text == "刚刚" || text == "今天" || text == "昨天"
            || (text.hasSuffix("前") && text.count <= 8) {
            return text
        }
        // 纯数字串（含小数）：秒/毫秒/微秒时间戳。必须先于日期串判断，
        // 10 位秒级串和 "2026-12-13" 一样长。
        if text.allSatisfy({ $0.isNumber || $0 == "." }),
           let value = Double(text), value > 0 {
            return relativeText(epoch: value, hasTime: true)
        }
        // ISO8601（带 T 与时区，含/不含小数秒）。
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: text) {
            return relativeText(date: date, hasTime: true)
        }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: text) {
            return relativeText(date: date, hasTime: true)
        }
        // 常见日期/日期时间串；只有日期的 hasTime=false，不冒充"几小时前"。
        let formats: [(String, Bool)] = [
            ("yyyy-MM-dd HH:mm:ss", true), ("yyyy-MM-dd HH:mm", true),
            ("yyyy/MM/dd HH:mm:ss", true), ("yyyy/MM/dd HH:mm", true),
            ("yyyy-MM-dd", false), ("yyyy/MM/dd", false), ("yyyy.MM.dd", false),
            ("yyyy年M月d日", false)
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        for (format, hasTime) in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) {
                return relativeText(date: date, hasTime: hasTime)
            }
            // 日期时间串尾巴带多余部分时退到日期部分再试。
            if !hasTime, text.count > 10,
               let date = formatter.date(from: String(text.prefix(10))) {
                return relativeText(date: date, hasTime: false)
            }
        }
        return nil
    }

    /// 时间戳量级归一：≥1e14 微秒、≥1e11 毫秒、其余秒。
    private static func relativeText(epoch value: Double, hasTime: Bool) -> String? {
        guard value > 0, value.isFinite else { return nil }
        let seconds: Double
        if value >= 100_000_000_000_000 { seconds = value / 1_000_000 }
        else if value >= 100_000_000_000 { seconds = value / 1_000 }
        else { seconds = value }
        return relativeText(date: Date(timeIntervalSince1970: seconds), hasTime: hasTime)
    }

    private static func relativeText(date: Date, hasTime: Bool) -> String? {
        let now = Date()
        // 明显垃圾值（1970 前后/远未来）不显示，免得作者名后挂怪日期。
        guard date.timeIntervalSince1970 > 946_684_800,
              date.timeIntervalSince(now) < 2 * 86_400 else { return nil }
        let cal = Calendar.current
        if hasTime {
            let elapsed = now.timeIntervalSince(date)
            if elapsed < 60 { return "刚刚" }
            if elapsed < 3_600 { return "\(Int(elapsed / 60))分钟前" }
            if elapsed < 86_400 { return "\(Int(elapsed / 3_600))小时前" }
        }
        if cal.isDateInToday(date) { return "今天" }
        if cal.isDateInYesterday(date) { return "昨天" }
        let days = cal.dateComponents([.day],
                                      from: cal.startOfDay(for: date),
                                      to: cal.startOfDay(for: now)).day ?? 0
        if days > 1, days <= 6 { return "\(days)天前" }
        let parts = cal.dateComponents([.year, .month, .day], from: date)
        guard let month = parts.month, let day = parts.day else { return nil }
        if parts.year == cal.component(.year, from: now) { return "\(month)月\(day)日" }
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

// MARK: - 账号代次守卫（切账号在途回调不串号）

/// 每个模式的「账号代次」：切换/删除/退出/导入登录成功后递增。
/// 传输层在发请求前记下代次、回包后复核：代次变了说明这份结果是旧账号的
/// （内核在切换前用旧 Cookie 执行的），抛 `CoreStaleAccountError` 丢弃，
/// 绝不让旧账号的列表/计数/登录态写进新账号的页面。错误回包同理丢弃，
/// 调用方 catch 里见 `error.isStaleAccount` 直接 return，不写失败态/提示。
/// UI 也可观察它：任何入口（账号页/登录页/「我的」页）切了账号，
/// 常驻页面都能收到失效信号，不依赖各入口手动递 reloadToken。
@MainActor
final class CoreAccountSession: ObservableObject {
    static let shared = CoreAccountSession()
    @Published private(set) var generations: [String: Int] = [:]
    /// 见过的模式（守卫/UI 查询时登记）：伴侣同步这类全模式账号变更要能
    /// 把每个模式的代次都推进，包括还没切过账号、代次为 0 的模式。
    private var knownModes: Set<String> = []

    func generation(for mode: String) -> Int {
        knownModes.insert(mode)
        return generations[mode] ?? 0
    }

    /// 缓存键用的账号标识：模式 + 代次 + 账号 id（id 未知时只靠代次区分）。
    func accountKey(mode: String, accountId: String?) -> String {
        "\(mode)#\(generation(for: mode))#\(accountId ?? "-")"
    }

    /// 账号变更成功时原子地「复核代次未被别的变更推进 + 递增」：
    /// 返回 false 说明期间已有别的变更，这份回包已过期。
    func noteAccountChanged(mode: String, ifGeneration expected: Int) -> Bool {
        guard generation(for: mode) == expected else { return false }
        generations[mode, default: 0] += 1
        return true
    }

    /// 全模式账号变更（伴侣配对/同步/切换伴侣会同步电脑端登录）：
    /// 所有已知模式代次一起推进，在途回调全部作废。
    /// 原子版：快照已被别的变更推进时返回 false（这份回包过期，不再递增）。
    func noteAllAccountsChanged(ifSnapshot snapshot: [String: Int]) -> Bool {
        guard generations == snapshot else { return false }
        for mode in knownModes.union(generations.keys) {
            generations[mode, default: 0] += 1
        }
        return true
    }
}

/// 在途请求的结果属于切换前的旧账号，已被传输层丢弃。不是真失败：
/// 页面应静默等待新账号的重拉，不要上屏、不要回滚新账号的状态。
struct CoreStaleAccountError: LocalizedError {
    var errorDescription: String? { "账号已切换，旧账号的结果已丢弃" }
}

extension Error {
    var isStaleAccount: Bool { self is CoreStaleAccountError }
}

/// 一次请求的账号守卫快照（传输层内部用，三个 transport 共用同一套语义）。
struct CoreAccountGuard {
    enum Kind {
        /// 与账号无关（伴侣/市场/设置/TVBox/释放播放会话）：不守卫。
        case none
        /// 绑定单个模式账号的普通请求。
        case mode(String)
        /// 全模式汇总（auth/status、modes 列表含各模式 signedIn）：任一模式切账号都丢弃。
        case allModes
        /// 账号变更操作本身（switch/remove/logout/import）：成功后递增代次，
        /// 自己的回包不被自己丢弃；失败时若代次已被别的变更推进，错误也丢弃。
        case accountChange(String)
        /// 全模式账号变更（伴侣同步登录）：成功后所有模式代次一起推进。
        case accountChangeAll
    }

    var kind: Kind
    /// 发请求时的代次快照（.allModes 时是全表，.none 时为空）。
    var snapshot: [String: Int]

    /// 按路径/query/body 判定请求绑定的模式。判定不了的按无关处理，
    /// 宁可漏守卫伴侣/市场这类无账号请求，也不误杀它们。
    static func classify(path: String, query: [URLQueryItem], body: Data?,
                         method: String) async -> CoreAccountGuard {
        let parts = path.split(separator: "/").map(String.init)
        // /api/v1/auth/status、/api/v1/modes：全模式登录态汇总。
        if path == "/api/v1/auth/status" || path == "/api/v1/modes" {
            return CoreAccountGuard(
                kind: .allModes,
                snapshot: await CoreAccountSession.shared.generations)
        }
        // 伴侣配对/同步/切换会把电脑端登录同步下来，等于全模式换账号。
        if (path == "/api/v1/companion/pair" && method == "POST")
            || path == "/api/v1/companion/sync"
            || path == "/api/v1/companion/activate" {
            return CoreAccountGuard(
                kind: .accountChangeAll,
                snapshot: await CoreAccountSession.shared.generations)
        }
        var mode: String?
        var isChange = false
        if parts.count >= 4, parts[0] == "api", parts[1] == "v1",
           parts[2] == "modes" || parts[2] == "auth" {
            mode = parts[3]
            if parts[2] == "auth" {
                // switch/remove/logout/import 是账号变更；accounts 列表/verified 是普通请求。
                // qr/poll 确认时内核已完成登录，同样是账号变更（waiting
                // 轮询由调用方传 accountChanged=false，不递增代次）。
                isChange = parts.last == "switch" || parts.last == "logout"
                    || parts.last == "import"
                    || (parts.last == "poll" && parts.contains("qr"))
                    || (method == "DELETE" && parts.count >= 6 && parts[4] == "accounts")
            }
        }
        if mode == nil {
            // search/suggest 带 mode query，danmaku 带 source query。
            mode = query.first(where: { $0.name == "mode" || $0.name == "source" })?.value
        }
        if mode == nil, let body,
           let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            // play/interact/progress/live-comment 带 source 字段。
            mode = (object["source"] as? String) ?? (object["mode"] as? String)
        }
        if mode == nil, parts.count >= 3, parts[2] == "live" {
            // live/follows 不带 source，关注的是抖音直播账号。
            mode = "douyin"
        }
        guard let mode, !mode.isEmpty else {
            return CoreAccountGuard(kind: .none, snapshot: [:])
        }
        let generation = await CoreAccountSession.shared.generation(for: mode)
        return CoreAccountGuard(
            kind: isChange ? .accountChange(mode) : .mode(mode),
            snapshot: [mode: generation])
    }

    private func isStale() async -> Bool {
        switch kind {
        case .none:
            return false
        case .accountChange(let mode):
            // 变更操作自己的成功回包不算过期（走 verifySuccess 递增）；
            // 但若期间别的变更已推进代次，它的失败错误仍要丢弃，见 verifyFailure。
            return await CoreAccountSession.shared.generation(for: mode)
                != (snapshot[mode] ?? 0)
        case .accountChangeAll:
            return await CoreAccountSession.shared.generations != snapshot
        case .mode(let mode):
            return await CoreAccountSession.shared.generation(for: mode)
                != (snapshot[mode] ?? 0)
        case .allModes:
            let current = await CoreAccountSession.shared.generations
            return current != snapshot
        }
    }

    /// 成功回包复核：普通请求过期抛 stale；账号变更成功则递增代次，
    /// 让所有更早发出的在途请求在回包时被丢弃。
    /// - Parameter accountChanged: 账号变更操作是否真的换了账号
    ///   （导入回包 signedIn=false 时内核没切换，不递增代次，只做过期复核）。
    func verifySuccess(accountChanged: Bool = true) async throws {
        if case .accountChange(let mode) = kind, accountChanged {
            // 期间已有别的账号变更：这份回包描述的已不是当前账号，丢弃且不再递增。
            let advanced = await CoreAccountSession.shared.noteAccountChanged(
                mode: mode, ifGeneration: snapshot[mode] ?? 0)
            if !advanced { throw CoreStaleAccountError() }
            return
        }
        if case .accountChangeAll = kind, accountChanged {
            let advanced = await CoreAccountSession.shared
                .noteAllAccountsChanged(ifSnapshot: snapshot)
            if !advanced { throw CoreStaleAccountError() }
            return
        }
        if await isStale() { throw CoreStaleAccountError() }
    }

    /// 失败复核：过期请求的错误（need_login/风控/网络）同样属于旧账号，
    /// 换成 stale 丢弃，避免旧账号的失效提示盖到新账号头上。
    func verifyFailure(_ error: Error) async throws -> Never {
        if await isStale() { throw CoreStaleAccountError() }
        throw error
    }
}

// MARK: - Client

/// 只跟本机内核说话：先 `MyDouyinCoreStart` 拿 `apiBaseUrl`，之后所有请求打本地 HTTP。
actor CoreModeClient {
    static let shared = CoreModeClient()

    /// 回环直连会话：关系统代理（VPN/代理 App 不能劫持 127.0.0.1 内核），
    /// 连接失败自动恢复内核重试，见 CoreLoopbackNet。
    private let session: URLSession = CoreLoopbackNet.makeSession()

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
        // 导入是账号变更：成功且真登录上才递增代次，旧账号在途回调随之作废。
        let accountGuard = await CoreAccountGuard.classify(
            path: "/api/v1/auth/\(mode)/import", query: [], body: nil, method: "POST")
        do {
            let (data, response) = try await CoreLoopbackNet.perform(session: session) { info in
                guard let url = URL(string: info.apiBaseURL + "/api/v1/auth/\(mode)/import") else {
                    throw ProviderError.invalid("内核地址无效：\(info.apiBaseURL)")
                }
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.httpBody = Data(cookieHeader.utf8)
                request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                if !info.token.isEmpty { request.setValue("Bearer \(info.token)", forHTTPHeaderField: "Authorization") }
                return request
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                throw Self.apiError(data: data, status: status, fallback: "导入登录失败（HTTP \(status)）")
            }
            guard let state = try? JSONDecoder().decode(CoreAuthState.self, from: data) else {
                throw ProviderError.upstream("内核返回的登录状态无法解析")
            }
            try await accountGuard.verifySuccess(accountChanged: state.signedIn ?? false)
            return state
        } catch {
            try await accountGuard.verifyFailure(error)
        }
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
        // 账号代次守卫：回包时账号已切换就丢弃这份旧账号结果（见 CoreAccountGuard）。
        let accountGuard = await CoreAccountGuard.classify(
            path: path, query: query, body: body, method: method)
        do {
            // 请求在 perform 里按当前内核地址现拼：连接失败恢复内核换端口后
            // 能用新地址重试，而不是重打死端口。
            let (data, response) = try await CoreLoopbackNet.perform(session: session) { info in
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
                return request
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                throw Self.apiError(data: data, status: status, fallback: "内核 HTTP \(status)")
            }
            let decoded: T
            do {
                decoded = try JSONDecoder().decode(T.self, from: data)
            } catch {
                throw ProviderError.upstream("内核返回无法解析：\(error.localizedDescription)")
            }
            try await accountGuard.verifySuccess()
            return decoded
        } catch {
            try await accountGuard.verifyFailure(error)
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
