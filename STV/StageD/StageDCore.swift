import Foundation
import SwiftUI

// MARK: - 阶段 D（应用融合）共享核心
//
// 首页混合流 / 全局搜索 / 片库汇聚 / 下载统一四页共用的模型与小工具。
// 原则：只复用现有数据源（片源插件、MyDouyin 内核模式、音乐/小说/漫画本机店），
// 任一路失败只降级该路并显形原因，绝不造假数据填充。

/// 混合流 / 聚合结果的来源平台。徽章文案与配色只在这里定义，四页一致。
enum StageDPlatform: String, Hashable, CaseIterable {
    case shortDrama
    case douyin
    case hongguo
    case filmTV
    case novel
    case music
    case user
    case live
    case manga
    case local

    var label: String {
        switch self {
        case .shortDrama: return "短剧"
        case .douyin: return "抖音"
        case .hongguo: return "红果"
        case .filmTV: return "影视"
        case .novel: return "小说"
        case .music: return "音乐"
        case .user: return "用户"
        case .live: return "直播"
        case .manga: return "漫画"
        case .local: return "本机"
        }
    }

    var symbol: String {
        switch self {
        case .shortDrama: return "film.stack.fill"
        case .douyin: return "play.rectangle.fill"
        case .hongguo: return "flame.fill"
        case .filmTV: return "play.tv.fill"
        case .novel: return "book.fill"
        case .music: return "music.note"
        case .user: return "person.crop.circle.fill"
        case .live: return "dot.radiowaves.left.and.right"
        case .manga: return "books.vertical.fill"
        case .local: return "iphone"
        }
    }

    var tint: Color {
        switch self {
        case .shortDrama: return Color(red: 0.55, green: 0.36, blue: 0.96)
        case .douyin: return Color(red: 0.98, green: 0.13, blue: 0.32)
        case .hongguo: return Color(red: 1.0, green: 0.31, blue: 0.20)
        case .filmTV: return Color(red: 0.05, green: 0.65, blue: 0.91)
        case .novel: return Color(red: 1.0, green: 0.42, blue: 0.18)
        case .music: return Color(red: 0.20, green: 0.72, blue: 0.45)
        case .user: return Color(red: 0.35, green: 0.56, blue: 0.96)
        case .live: return Color(red: 0.06, green: 0.73, blue: 0.51)
        case .manga: return Color(red: 0.62, green: 0.48, blue: 0.95)
        case .local: return Color(red: 0.45, green: 0.48, blue: 0.55)
        }
    }
}

/// 平台徽章：封面左上角小胶囊。`detail` 是更具体的来源名（插件名 / B站 / TVBox…），
/// 有 detail 时显示「平台 · 来源」，没有只显示平台名。
struct StageDPlatformBadge: View {
    let platform: StageDPlatform
    var detail: String? = nil

    private var text: String {
        if let detail, !detail.isEmpty, detail != platform.label {
            return "\(platform.label) · \(detail)"
        }
        return platform.label
    }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: platform.symbol)
                .font(.stv(9, weight: .bold))
            Text(text)
                .font(.stv(10.5, weight: .bold))
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(platform.tint.opacity(0.92), in: Capsule())
        .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
        .accessibilityLabel("来源 \(text)")
    }
}

/// 一路数据源的降级记录：哪一路、为什么。UI 显形给重试，不静默吞掉。
struct StageDSourceFailure: Identifiable, Hashable {
    var id: String { sourceKey }
    let sourceKey: String
    let sourceLabel: String
    let message: String
    var needLogin: Bool = false
}

enum StageDErrorText {
    /// 把任意错误压成一句人话；需登录单独标记，UI 可给登录入口。
    static func describe(_ error: Error) -> (message: String, needLogin: Bool) {
        if let api = error as? CoreAPIError {
            if api.isNeedLogin { return ("需要登录后才能看", true) }
            if api.isNeedVerify { return ("平台要求先完成验证，稍后再试", false) }
            return (api.message.isEmpty ? "加载失败" : api.message, false)
        }
        if error is CoreRuntimeError {
            return ("内核不可用（这个安装包未内置或启动失败）", false)
        }
        if let urlError = error as? URLError, urlError.code == .timedOut {
            return ("请求超时", false)
        }
        let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return (text.isEmpty ? "加载失败" : text, false)
    }

    static var kernelUnavailable: String { "内核未内置，这一路暂时打不开" }
}

/// 单路请求超时：到点先把 UI 放行（迟到结果丢弃），不让一路挂死拖住整页。
/// 底层请求若不响应取消会在后台自行结束，结果不再被采用。
enum StageDTimeout {
    struct TimedOut: LocalizedError {
        var errorDescription: String? { "请求超时" }
    }

    private final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Error>?
        init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }
        func resume(_ result: Result<T, Error>) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(with: result)
        }
    }

    static func run<T: Sendable>(seconds: Double,
                                 operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            let box = Box(continuation)
            Task {
                do { box.resume(.success(try await operation())) }
                catch { box.resume(.failure(error)) }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(max(0.1, seconds) * 1_000_000_000))
                box.resume(.failure(TimedOut()))
            }
        }
    }
}

/// 混排：各桶轮转取一条（短剧→抖音→红果→短剧…），桶内保持原序，
/// 全局按 id 去重。纯函数，单测覆盖。
enum StageDInterleave {
    static func merge<T>(_ buckets: [[T]], id: (T) -> String) -> [T] {
        var out: [T] = []
        var seen = Set<String>()
        let maxLen = buckets.map(\.count).max() ?? 0
        for i in 0..<maxLen {
            for bucket in buckets where i < bucket.count {
                let item = bucket[i]
                if seen.insert(id(item)).inserted { out.append(item) }
            }
        }
        return out
    }
}

/// 内核卡片分类：用户卡 / 直播卡 / 普通内容。全局搜索分组与片库汇聚共用，
/// 口径与抖音搜索页一致（`user:` 前缀 = 用户，`live:`/isLive = 直播）。
enum StageDCardKind: Hashable {
    case user
    case live
    case content

    static func of(_ card: CoreMediaCard) -> StageDCardKind {
        if card.id.hasPrefix("user:") { return .user }
        if card.isLiveCard { return .live }
        return .content
    }
}

/// 内核 feed 取数小工具：items 为空时摊平 shelves（与 ModeBrowser / DouyinFeedModel 同口径），
/// 过滤 B站动态图文死胡同卡（dyn:/opus:）。
enum StageDCoreFeed {
    static func cards(from page: CoreFeedPage) -> [CoreMediaCard] {
        var cards = page.items ?? []
        if cards.isEmpty { cards = (page.shelves ?? []).flatMap { $0.items ?? [] } }
        if cards.isEmpty, let hero = page.hero { cards = [hero] }
        return deduped(cards)
    }

    static func shelfCards(from page: CoreFeedPage, titleContains keywords: [String]) -> [CoreMediaCard] {
        let shelves = (page.shelves ?? []).filter { shelf in
            let title = shelf.title ?? ""
            return keywords.contains { title.contains($0) }
        }
        return deduped(shelves.flatMap { $0.items ?? [] })
    }

    static func deduped(_ cards: [CoreMediaCard]) -> [CoreMediaCard] {
        var seen = Set<String>()
        return cards.filter {
            !$0.id.hasPrefix("dyn:") && !$0.id.hasPrefix("opus:")
                && seen.insert($0.id).inserted
        }
    }

    /// 内核是否可用：未链接直接降级，不发请求。
    static var kernelLinked: Bool { MyDouyinCoreBuiltin.isLinked }
}

/// 统一海报卡（混合流 / 搜索网格 / 片库网格共用）：3:4 封面 + 平台徽章 + 标题 + 次行。
struct StageDPosterCard: View {
    let title: String
    let cover: String
    let platform: StageDPlatform
    var detail: String? = nil
    var meta: String = ""
    var subtitle: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(DS.Poster.aspect, contentMode: .fit)
                .overlay { CoverView(url: cover, corner: 0, maxPixelSize: CoverPixels.poster) }
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [.clear, .black.opacity(0.55)],
                                   startPoint: .center, endPoint: .bottom)
                        .allowsHitTesting(false)
                }
                .overlay(alignment: .topLeading) {
                    StageDPlatformBadge(platform: platform, detail: detail)
                        .padding(6)
                }
                .overlay(alignment: .bottomTrailing) {
                    if !meta.isEmpty {
                        Text(meta)
                            .font(.stv(11, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            Text(title.isEmpty ? "未命名" : title)
                .dsFont(13, .semibold, relativeTo: .footnote)
                .foregroundStyle(STVTheme.text)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .dsFont(11, relativeTo: .caption2)
                    .foregroundStyle(STVTheme.secondary)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }
}

/// 统一横封面卡（直播间等 16:9 内容）。
struct StageDWideCard: View {
    let title: String
    let cover: String
    let platform: StageDPlatform
    var detail: String? = nil
    var meta: String = ""
    var subtitle: String = ""
    var liveNow: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(DS.Poster.wideAspect, contentMode: .fit)
                .overlay { CoverView(url: cover, corner: 0, maxPixelSize: CoverPixels.wide) }
                .overlay(alignment: .topLeading) {
                    HStack(spacing: 5) {
                        StageDPlatformBadge(platform: platform, detail: detail)
                        if liveNow {
                            HStack(spacing: 4) {
                                Circle().fill(Color.red).frame(width: 6, height: 6)
                                Text("直播中").font(.stv(10.5, weight: .bold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.55), in: Capsule())
                        }
                    }
                    .padding(6)
                }
                .overlay(alignment: .bottomTrailing) {
                    if !meta.isEmpty {
                        Text(meta)
                            .font(.stv(11, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.45), in: Capsule())
                            .padding(6)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            Text(title.isEmpty ? "未命名" : title)
                .dsFont(13, .semibold, relativeTo: .footnote)
                .foregroundStyle(STVTheme.text)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .dsFont(11, relativeTo: .caption2)
                    .foregroundStyle(STVTheme.secondary)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }
}

/// 一路失败的显形行：来源 + 原因 + 重试（需登录时给登录入口）。
struct StageDFailureRow: View {
    let failure: StageDSourceFailure
    var onRetry: (() -> Void)? = nil
    var onLogin: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.stv(12, weight: .semibold))
                .foregroundStyle(STVTheme.accentWarm)
            Text("\(failure.sourceLabel)：\(failure.message)")
                .dsFont(12, relativeTo: .caption)
                .foregroundStyle(STVTheme.secondary)
                .lineLimit(2)
            Spacer(minLength: 4)
            if failure.needLogin, let onLogin {
                Button("去登录", action: onLogin)
                    .font(.stv(12, weight: .semibold))
                    .foregroundStyle(STVTheme.accent)
                    .buttonStyle(.plain)
            } else if let onRetry {
                Button("重试", action: onRetry)
                    .font(.stv(12, weight: .semibold))
                    .foregroundStyle(STVTheme.accent)
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(STVTheme.warmSoft, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
        .accessibilityIdentifier("staged.failure.\(failure.sourceKey)")
    }
}
