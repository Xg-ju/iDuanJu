import SwiftUI

/// 平台内容的形态：视频用现有详情页 + 播放器，书/笔记走文本详情与阅读器。
enum DiscoverKind: String, Hashable {
    case video
    case book
    case note

    var badge: String {
        switch self {
        case .video: return "视频"
        case .book: return "小说"
        case .note: return "笔记"
        }
    }

    var symbol: String {
        switch self {
        case .video: return "play.rectangle.fill"
        case .book: return "book.fill"
        case .note: return "square.text.square.fill"
        }
    }
}

/// 「发现」里的一张平台卡：以后接新平台只往 `all` 里加一条，不改界面结构。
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
    /// 网页登录入口；nil 表示这个平台不提供网页登录（只靠内核会话或扫码）。
    let loginURL: String?
    /// 登录后要取回的 Cookie 域名后缀。
    let cookieHost: String?

    static let all: [DiscoverPlatform] = [
        DiscoverPlatform(
            id: "douyin",
            name: "抖音",
            subtitle: "短剧 · 推荐 · 精选 · 直播",
            detail: "内核直连抖音，竖屏短剧与合集都在",
            symbol: "play.rectangle.fill",
            tint: Color(red: 0.98, green: 0.13, blue: 0.32),
            source: .douyin,
            mode: "douyin",
            kind: .video,
            loginURL: "https://www.douyin.com/",
            cookieHost: "douyin.com"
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
            loginURL: nil,
            cookieHost: nil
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
            loginURL: "https://fanqienovel.com/",
            cookieHost: "fanqienovel.com"
        ),
        DiscoverPlatform(
            id: "dongpian",
            name: "懂片帝",
            subtitle: "短剧 · 合集",
            detail: "懂片短剧源",
            symbol: "film.fill",
            tint: Color(red: 0.35, green: 0.72, blue: 0.95),
            source: .dongpian,
            mode: "dongpian",
            kind: .video,
            loginURL: nil,
            cookieHost: nil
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
            loginURL: nil,
            cookieHost: nil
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
            loginURL: "https://www.xiaohongshu.com/",
            cookieHost: "xiaohongshu.com"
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
            loginURL: "https://weread.qq.com/",
            cookieHost: "weread.qq.com"
        )
    ]

    static func find(_ id: String) -> DiscoverPlatform? { all.first { $0.id == id } }

    static func kind(of source: DramaSource) -> DiscoverKind {
        all.first { $0.source == source }?.kind ?? .video
    }

    static func platform(of source: DramaSource) -> DiscoverPlatform? {
        all.first { $0.source == source }
    }

    /// 平台是否支持「网页登录 → 导入 Cookie」。
    var supportsCookieLogin: Bool {
        !(loginURL ?? "").isEmpty && !(cookieHost ?? "").isEmpty
    }
}

/// 平台在内核里的实时状态，只用来给卡片点一盏灯，不影响进入。
final class DiscoverStatusStore: ObservableObject {
    enum State: Equatable {
        case unknown
        case ready
        case needsLogin
        case notLinked
        case failed(String)

        var text: String {
            switch self {
            case .unknown: return "检查中"
            case .ready: return "可用"
            case .needsLogin: return "可用 · 登录后更全"
            case .notLinked: return "内核未内置"
            case .failed(let m): return m
            }
        }

        var color: Color {
            switch self {
            case .ready, .needsLogin: return STVTheme.ok
            case .notLinked: return STVTheme.tertiary
            case .failed: return STVTheme.accentWarm
            case .unknown: return STVTheme.tertiary
            }
        }

        var symbol: String {
            switch self {
            case .ready: return "checkmark.circle.fill"
            case .needsLogin: return "person.crop.circle.badge.questionmark"
            case .notLinked: return "minus.circle"
            case .failed: return "exclamationmark.triangle.fill"
            case .unknown: return "clock"
            }
        }
    }

    @Published private(set) var states: [String: State] = [:]

    func state(_ mode: String) -> State { states[mode] ?? .unknown }

    func refresh() async {
        guard MyDouyinCoreBuiltin.isLinked else {
            for platform in DiscoverPlatform.all { states[platform.mode] = .notLinked }
            return
        }
        do {
            _ = try await MyDouyinCoreRuntime.shared.info()
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            for platform in DiscoverPlatform.all { states[platform.mode] = .failed(message) }
            return
        }
        for platform in DiscoverPlatform.all {
            do {
                let info = try await CoreModeClient.shared.modeInfo(platform.mode)
                guard let info else {
                    states[platform.mode] = .failed("内核里没有 \(platform.mode) 模式")
                    continue
                }
                let needsLogin = info.needsLogin ?? false
                let signedIn = info.signedIn ?? false
                states[platform.mode] = (needsLogin && !signedIn) ? .needsLogin : .ready
            } catch {
                states[platform.mode] = .failed("连不上内核")
            }
        }
    }
}
