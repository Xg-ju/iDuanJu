import SwiftUI

/// 平台内容的形态：视频用现有详情页 + 播放器，书/笔记走文本详情与阅读器，
/// 直播/音频走通用详情 + 播放器（直播间与听书的专属骨架在各自阶段细化）。
enum DiscoverKind: String, Hashable {
    case video
    case book
    case note
    case live
    case audio

    var badge: String {
        switch self {
        case .video: return "视频"
        case .book: return "小说"
        case .note: return "笔记"
        case .live: return "直播"
        case .audio: return "音频"
        }
    }

    var symbol: String {
        switch self {
        case .video: return "play.rectangle.fill"
        case .book: return "book.fill"
        case .note: return "square.text.square.fill"
        case .live: return "dot.radiowaves.left.and.right"
        case .audio: return "headphones"
        }
    }

    /// 是否走文本详情 / 阅读器（其余形态走通用详情 + 播放器）。
    var isText: Bool { self == .book || self == .note }
}

/// 发现页的形态分组：用户先想「刷视频 / 看直播 / 读书 / 看笔记 / 听」，
/// 再在组内选平台。分组决定页面骨架，不按品牌分。
enum DiscoverForm: String, CaseIterable, Hashable {
    case video
    case live
    case read
    case note
    case audio

    var title: String {
        switch self {
        case .video: return "视频"
        case .live: return "直播"
        case .read: return "阅读"
        case .note: return "图文"
        case .audio: return "听"
        }
    }

    var symbol: String {
        switch self {
        case .video: return "play.rectangle.fill"
        case .live: return "dot.radiowaves.left.and.right"
        case .read: return "book.fill"
        case .note: return "square.text.square.fill"
        case .audio: return "headphones"
        }
    }
}

/// 「发现」里的一张平台卡：以后接新平台只往 `all` 里加一条，不改界面结构。
/// 平台插件装的插件不在 `all` 里，由 `DiscoverStatusStore` 按内核模式列表
/// 动态生成（见 `Modes/PlatformCatalog.swift`），装上即成为入口。
struct DiscoverPlatform: Identifiable, Hashable {
    let id: String
    let name: String
    let subtitle: String
    let detail: String
    let symbol: String
    let tint: Color
    let source: DramaSource
    /// 对应的 MyDouyin 内核模式（`douyin` / `hongguo` / `xhs` …）。
    let mode: String
    let kind: DiscoverKind
    /// 形态分组（切换 sheet 的组）。
    var form: DiscoverForm = .video
    /// 网页登录入口；nil 表示这个平台不提供网页登录（只靠内核会话或扫码）。
    let loginURL: String?
    /// 登录后要取回的 Cookie 域名后缀。
    let cookieHost: String?
    /// 需要海外代理才能用（TikTok / YouTube）：未配代理时先弹代理设置。
    var requiresProxy: Bool = false
    /// 由内核插件提供：未安装时不进空壳页，引导去平台插件安装。
    /// 懂片帝 / 微信读书是预装插件，同样适用（被卸载后走同一引导）。
    var pluginBacked: Bool = false
    /// 本地平台（电视直播）：内容来自用户导入、本机解析，不经内核，
    /// 因此不受「插件未装 / 内核未内置」状态影响，永远可进入。
    var isLocal: Bool = false
    /// 竖屏内容（动态插件按内核 `isVertical` 填）。
    var isVertical: Bool = false
    /// 内核给的强调色（`#RRGGBB`），动态平台持久化用。
    var accentHex: String? = nil

    static let all: [DiscoverPlatform] = [
        DiscoverPlatform(
            id: "douyin",
            name: "抖音",
            subtitle: "短剧 · 推荐 · 精选 · 直播",
            detail: "直连抖音，竖屏短剧与合集都在",
            symbol: "play.rectangle.fill",
            tint: Color(red: 0.98, green: 0.13, blue: 0.32),
            source: .douyin,
            mode: "douyin",
            kind: .video,
            form: .video,
            loginURL: "https://www.douyin.com/",
            cookieHost: "douyin.com",
            isVertical: true
        ),
        DiscoverPlatform(
            id: "hongguo",
            name: "红果短剧",
            subtitle: "短剧 · 免费 · 榜单",
            detail: "红果官方片库，全部竖屏短剧",
            symbol: "flame.fill",
            tint: Color(red: 1.0, green: 0.31, blue: 0.20),
            source: .hongguo,
            mode: "hongguo",
            kind: .video,
            form: .video,
            loginURL: nil,
            cookieHost: nil,
            isVertical: true
        ),
        DiscoverPlatform(
            id: "bili",
            name: "哔哩哔哩",
            subtitle: "番剧 · 影视 · 纪录片",
            detail: "B站真实接口，长视频横屏",
            symbol: "play.tv.fill",
            tint: Color(red: 0.98, green: 0.45, blue: 0.60),
            source: .bili,
            mode: "bili",
            kind: .video,
            form: .video,
            loginURL: "https://www.bilibili.com/",
            cookieHost: "bilibili.com"
        ),
        DiscoverPlatform(
            id: "renren",
            name: "人人视频",
            subtitle: "美剧 · 英剧 · 韩剧 · 日剧",
            detail: "人人影视的海外剧集片库",
            symbol: "tv.fill",
            tint: Color(red: 0.0, green: 0.66, blue: 1.0),
            source: .renren,
            mode: "renren",
            kind: .video,
            form: .video,
            loginURL: nil,
            cookieHost: nil
        ),
        DiscoverPlatform(
            id: "dongpian",
            name: "懂片帝",
            subtitle: "短剧 · 合集",
            detail: "懂片短剧片源",
            symbol: "film.fill",
            tint: Color(red: 0.35, green: 0.72, blue: 0.95),
            source: .dongpian,
            mode: "dongpian",
            kind: .video,
            form: .video,
            loginURL: nil,
            cookieHost: nil,
            pluginBacked: true
        ),
        DiscoverPlatform(
            id: "tvbox",
            name: "TVBox",
            subtitle: "TVBox 订阅 · 影视 · 直播",
            detail: "TVBox 订阅片源，片源在本机管理",
            symbol: "play.square.stack.fill",
            tint: Color(red: 0.05, green: 0.65, blue: 0.91),
            source: .tvbox,
            mode: "tvbox",
            kind: .video,
            form: .video,
            loginURL: nil,
            cookieHost: nil
        ),
        DiscoverPlatform(
            id: "tiktok",
            name: "TikTok",
            subtitle: "For You · 关注 · 直播",
            detail: "海外版抖音，需代理",
            symbol: "music.note",
            tint: Color(red: 0.15, green: 0.95, blue: 0.93),
            source: .tiktok,
            mode: "tiktok",
            kind: .video,
            form: .video,
            loginURL: "https://www.tiktok.com/",
            cookieHost: "tiktok.com",
            requiresProxy: true,
            isVertical: true
        ),
        DiscoverPlatform(
            id: "youtube",
            name: "YouTube",
            subtitle: "视频 · 直播 · 订阅",
            detail: "YouTube 官方内容，需代理",
            symbol: "play.rectangle.on.rectangle.fill",
            tint: Color(red: 1.0, green: 0.0, blue: 0.20),
            source: .youtube,
            mode: "youtube",
            kind: .video,
            form: .video,
            loginURL: nil,
            cookieHost: nil,
            requiresProxy: true
        ),
        DiscoverPlatform(
            id: "live",
            name: "聚合直播",
            subtitle: "斗鱼 · 虎牙 · B站 · 抖音",
            detail: "各平台直播间聚合，弹幕同开",
            symbol: "dot.radiowaves.left.and.right",
            tint: Color(red: 0.06, green: 0.73, blue: 0.51),
            source: .live,
            mode: "live",
            kind: .live,
            form: .live,
            loginURL: nil,
            cookieHost: nil
        ),
        DiscoverPlatform(
            id: "iptv",
            name: "电视直播",
            subtitle: "自备 m3u · 频道 · 收藏",
            detail: "导入你自己的 m3u 频道列表观看，App 不内置任何直播源",
            symbol: "tv.fill",
            tint: Color(red: 0.20, green: 0.55, blue: 0.95),
            source: .iptv,
            mode: "iptv",
            kind: .live,
            form: .live,
            loginURL: nil,
            cookieHost: nil,
            isLocal: true
        ),
        DiscoverPlatform(
            id: "fanqie",
            name: "番茄小说",
            subtitle: "小说 · 长篇 · 连载",
            detail: "番茄书库，章节在 App 内直接读",
            symbol: "book.fill",
            tint: Color(red: 1.0, green: 0.42, blue: 0.18),
            source: .fanqie,
            mode: "fanqie",
            kind: .book,
            form: .read,
            loginURL: "https://fanqienovel.com/",
            cookieHost: "fanqienovel.com"
        ),
        DiscoverPlatform(
            id: "weread",
            name: "微信读书",
            subtitle: "出版 · 网文 · 书架",
            detail: "微信读书书库，章节在 App 内直接读",
            symbol: "books.vertical.fill",
            tint: Color(red: 0.20, green: 0.62, blue: 0.93),
            source: .weread,
            mode: "weread",
            kind: .book,
            form: .read,
            loginURL: "https://weread.qq.com/",
            cookieHost: "weread.qq.com",
            pluginBacked: true
        ),
        DiscoverPlatform(
            id: "xhs",
            name: "小红书",
            subtitle: "图文 · 短视频 · 生活",
            detail: "小红书笔记瀑布流，图片与文案原样打开",
            symbol: "square.text.square.fill",
            tint: Color(red: 0.94, green: 0.16, blue: 0.25),
            source: .xhs,
            mode: "xhs",
            kind: .note,
            form: .note,
            loginURL: "https://www.xiaohongshu.com/",
            cookieHost: "xiaohongshu.com",
            pluginBacked: true
        ),
        DiscoverPlatform(
            id: "zhihu",
            name: "知乎",
            subtitle: "回答 · 文章 · 想法",
            detail: "知乎信息流，图文原样打开",
            symbol: "text.bubble.fill",
            tint: Color(red: 0.02, green: 0.40, blue: 1.0),
            source: .zhihu,
            mode: "zhihu",
            kind: .note,
            form: .note,
            loginURL: "https://www.zhihu.com/",
            cookieHost: "zhihu.com",
            pluginBacked: true
        ),
        DiscoverPlatform(
            id: "ximalaya",
            name: "喜马拉雅",
            subtitle: "有声书 · 相声 · 播客",
            detail: "喜马拉雅音频库",
            symbol: "headphones",
            tint: Color(red: 0.97, green: 0.39, blue: 0.26),
            source: .ximalaya,
            mode: "ximalaya",
            kind: .audio,
            form: .audio,
            loginURL: "https://www.ximalaya.com/",
            cookieHost: "ximalaya.com"
        )
    ]

    /// 平台插件装好后动态生成的平台（内核模式列表里有、静态目录里没有的）。
    /// 冷启动先读上次持久化的，状态店刷新后再覆盖。
    nonisolated(unsafe) static var dynamic: [DiscoverPlatform] = DiscoverPlatform.loadDynamicCache()

    static func find(_ id: String) -> DiscoverPlatform? {
        all.first { $0.id == id } ?? dynamic.first { $0.id == id }
    }

    static func kind(of source: DramaSource) -> DiscoverKind {
        platform(of: source)?.kind ?? .video
    }

    static func platform(of source: DramaSource) -> DiscoverPlatform? {
        if let hit = all.first(where: { $0.source == source }) { return hit }
        if let hit = dynamic.first(where: { $0.source == source }) { return hit }
        // 动态插件的历史条目在缓存被清后仍要能按形态路由：按 mode 找。
        if let mode = source.coreModeID {
            return dynamic.first { $0.mode == mode }
        }
        return nil
    }

    /// 平台是否支持「网页登录 → 导入 Cookie」。
    var supportsCookieLogin: Bool {
        !(loginURL ?? "").isEmpty && !(cookieHost ?? "").isEmpty
    }

    /// 是否给账号/登录入口：除本地平台（电视直播）外都给——免登录平台
    /// （红果/人人）是可选登录（扫码），内核不支持登录的平台点开后在
    /// 登录页给诚实说明，而不是入口缺失或点了无反应。实际登录方式
    /// 以内核 auth/status 的 canQr/canImport 为准（见 CoreLoginSheet）。
    var offersOptionalLogin: Bool { !isLocal }
}

/// 平台在内核里的实时状态，只用来给卡片点一盏灯，不影响进入——
/// 唯二例外是插件未装（引导安装）与需代理未配（先弹代理设置），
/// 这两个状态点了也进不去，提前拦下来比进空壳页强。
final class DiscoverStatusStore: ObservableObject {
    static let shared = DiscoverStatusStore()

    enum State: Equatable {
        case unknown
        case ready
        case needsLogin
        case notInstalled
        case notLinked
        case failed(String)

        var text: String {
            switch self {
            case .unknown: return "检查中"
            case .ready: return "可用"
            case .needsLogin: return "可用 · 登录后更全"
            case .notInstalled: return "需安装插件"
            case .notLinked: return "此版本暂不支持"
            case .failed(let m): return m
            }
        }

        var color: Color {
            switch self {
            case .ready, .needsLogin: return STVTheme.ok
            case .notInstalled: return STVTheme.accentWarm
            case .notLinked: return STVTheme.tertiary
            case .failed: return STVTheme.accentWarm
            case .unknown: return STVTheme.tertiary
            }
        }

        var symbol: String {
            switch self {
            case .ready: return "checkmark.circle.fill"
            case .needsLogin: return "person.crop.circle.badge.questionmark"
            case .notInstalled: return "arrow.down.circle"
            case .notLinked: return "minus.circle"
            case .failed: return "exclamationmark.triangle.fill"
            case .unknown: return "clock"
            }
        }
    }

    /// 内核模式表（内置 + 已装插件）；nil = 还没拉到。
    @Published private(set) var modeInfos: [String: CoreModeInfo]?
    /// 平台插件列表；拉取失败时为空（不影响已装模式的状态灯）。
    @Published private(set) var market: [CoreMarketPlugin] = []
    /// 内核当前代理（`settings.proxyUrl`）；nil = 还没拉到，空串 = 未设置。
    @Published private(set) var proxyUrl: String?
    @Published private(set) var failure: String?
    /// 市场列表拉取失败原因（收敛批6：不再 try? 吞掉——空市场与拉不到
    /// 必须可区分，市场页据此给人话 + 真重试）。
    @Published private(set) var marketFailure: String?
    @Published private(set) var refreshing = false
    private var lastRefreshAt: Date?

    var isLinked: Bool { MyDouyinCoreBuiltin.isLinked }

    func info(_ mode: String) -> CoreModeInfo? { modeInfos?[mode] }

    func marketPlugin(_ mode: String) -> CoreMarketPlugin? {
        market.first { $0.id == mode }
    }

    /// 模式是否已在内核里（内置或插件已装）。还没拉到模式表时按「在」处理，
    /// 不误拦；拉到后以模式表为准。
    func isInstalled(_ platform: DiscoverPlatform) -> Bool {
        if platform.isLocal { return true }
        guard isLinked, let modeInfos else { return true }
        return modeInfos[platform.mode] != nil
    }

    /// 平台级状态：本地平台（电视直播）不经内核，永远可用；
    /// 其余按内核模式状态。
    func state(for platform: DiscoverPlatform) -> State {
        platform.isLocal ? .ready : state(platform.mode)
    }

    func state(_ mode: String) -> State {
        guard isLinked else { return .notLinked }
        guard let modeInfos else {
            return failure.map(State.failed) ?? .unknown
        }
        guard let info = modeInfos[mode] else { return .notInstalled }
        let needsLogin = info.needsLogin ?? false
        let signedIn = info.signedIn ?? false
        return (needsLogin && !signedIn) ? .needsLogin : .ready
    }

    /// 状态还新鲜（60s 内）就跳过：切换弹窗打开即呈现，不为刷新卡首帧。
    func refreshIfStale() async {
        if let lastRefreshAt, Date().timeIntervalSince(lastRefreshAt) < 60,
           modeInfos != nil {
            return
        }
        await refresh()
    }

    func refresh() async {
        guard isLinked else {
            modeInfos = nil
            market = []
            proxyUrl = nil
            failure = nil
            return
        }
        if refreshing { return }
        refreshing = true
        defer { refreshing = false }
        do {
            _ = try await MyDouyinCoreRuntime.shared.info()
            let modes = try await CoreModeClient.shared.modes()
            modeInfos = Dictionary(modes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            failure = nil
            DiscoverPlatform.adoptDynamicModes(modes)
            CoreModeLabels.remember(Dictionary(uniqueKeysWithValues: modes.compactMap { info in
                (info.label ?? info.name).map { (info.id, $0) }
            }))
        } catch {
            // 切账号期间的旧汇总结果被丢弃：不写失败态，下轮刷新拿新账号状态。
            if !error.isStaleAccount {
                let message = userMessage(error)
                if modeInfos == nil { failure = message }
            }
        }
        lastRefreshAt = Date()
        // 市场与代理是附加信息：拉不到不拖垮状态灯，但失败原因要留痕，
        // 旧列表/旧代理不清空（不把「拉不到」伪装成「没有」）。
        do {
            let plugins = try await CoreModeClient.shared.marketPlugins()
            market = plugins
            marketFailure = nil
            CoreModeLabels.remember(Dictionary(plugins.map { ($0.id, $0.displayName) }, uniquingKeysWith: { first, _ in first }))
        } catch {
            if !error.isStaleAccount { marketFailure = userMessage(error) }
        }
        do {
            let settings = try await CoreModeClient.shared.coreSettings()
            proxyUrl = settings.proxyUrl ?? ""
        } catch {
            // 代理读不到保留旧认知；首次读不到 proxyUrl 保持 nil（未知），
            // 设置页据此显示「还没读到」而不是误报未设置。
            NSLog("[STV] coreSettings refresh failed: %@", userMessage(error))
        }
    }

    /// 代理保存后立刻更新本地认知，切换 sheet 不用等下一轮刷新。
    func noteProxy(_ url: String) { proxyUrl = url }
}
