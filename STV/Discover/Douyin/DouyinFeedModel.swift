import Combine
import Foundation
import SwiftUI

// MARK: - 偏好（记住上次平台/频道等）

/// 发现页与抖音流的持久化偏好。键名集中在这里，避免各处散写 UserDefaults。
enum DouyinPrefs {
    private static let defaults = UserDefaults.standard

    /// 上次停留的发现平台 id（首次为抖音）。
    static var lastPlatformId: String {
        get { defaults.string(forKey: "discover.lastPlatform") ?? "douyin" }
        set { defaults.set(newValue, forKey: "discover.lastPlatform") }
    }

    /// 上次停留的抖音频道 id（首次为推荐）。
    static var lastChannelId: String {
        get { defaults.string(forKey: "douyin.lastChannel") ?? "recommend" }
        set { defaults.set(newValue, forKey: "douyin.lastChannel") }
    }

    /// 播放倍速（长按临时 2x 不写这里）。
    static var playbackRate: Float {
        get {
            let value = defaults.float(forKey: "douyin.playbackRate")
            return value > 0 ? value : 1
        }
        set { defaults.set(newValue, forKey: "douyin.playbackRate") }
    }

    /// 弹幕开关的持久化读写收口到 `DouyinDanmakuPrefs`（Observable）；
    /// 这里保留同名入口只是转发，UI 必须观察那个对象才会即时刷新。
    @MainActor static var danmakuEnabled: Bool {
        get { DouyinDanmakuPrefs.shared.enabled }
        set { DouyinDanmakuPrefs.shared.setEnabled(newValue) }
    }
}

/// 抖音弹幕跟随全局弹幕总开关（收敛批7）：不再有抖音自己的持久化开关，
/// 全屏流「弹」钮、更多菜单、直播间拨动的都是 DanmakuSettings.enabled，
/// 与播放器/设置页同一真相。存量 `douyin.danmaku` 迁移：任一处关过则全局关，
/// 偏好不丢失，迁移后删旧键。
@MainActor
final class DouyinDanmakuPrefs: ObservableObject {
    static let shared = DouyinDanmakuPrefs()
    @Published private(set) var enabled: Bool
    private var cancellable: AnyCancellable?

    private init() {
        let global = DanmakuSettings.shared
        if let legacy = UserDefaults.standard.object(forKey: "douyin.danmaku") as? Bool {
            if !legacy && global.enabled { global.enabled = false }
            UserDefaults.standard.removeObject(forKey: "douyin.danmaku")
        }
        enabled = global.enabled
        cancellable = global.$enabled
            .sink { [weak self] value in self?.enabled = value }
    }

    func setEnabled(_ on: Bool) { DanmakuSettings.shared.enabled = on }
    func toggle() { DanmakuSettings.shared.enabled.toggle() }
}

/// 计数格式化：1234 → 1234，12345 → 1.2万，1.2亿。
enum DouyinCount {
    static func text(_ value: Int64?) -> String? {
        guard let value, value > 0 else { return nil }
        if value >= 100_000_000 {
            return trim(Double(value) / 100_000_000) + "亿"
        }
        if value >= 10_000 {
            return trim(Double(value) / 10_000) + "万"
        }
        return "\(value)"
    }

    private static func trim(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        if rounded == rounded.rounded() { return "\(Int(rounded))" }
        return String(format: "%.1f", rounded)
    }
}

// MARK: - 风控 / 登录提示

/// 写操作被拦下时的可恢复提示：不假装成功，引导去网页/官方 App 验证或重新登录。
///
/// 失败先分类再措辞（已登录时取消点赞等操作失败曾被一律误报「需要登录」）：
/// - 真过期：内核 need_login 且带强证据（抖音 status_code 8「用户未登录」/
///   「抖音说没登录」/登录已失效等，见上游 dy/write.go outcome 与
///   core/mode_douyin.go dyErr）→ 才弹登录引导；
/// - 弱 need_login（「登录后才能…」这类内核前置检查）：先向内核复核登录态，
///   本地还登录着就不是过期，按普通失败静默回滚+人话小提示，绝不误报；
/// - 风控验证（need_verify/8610/passport/验证码）→ 验证引导；
/// - 签名失败（a_bogus/msToken/签名未就绪/没有签名素材/403 拒绝）→ 小提示；
/// - 网络（URLError/timeout）→ 小提示说网络；
/// - 其余普通失败 → 静默回滚+人话小提示，不弹原始内核错误。
struct DouyinRiskPrompt: Identifiable {
    enum Kind { case verify, login, failed }
    let id = UUID()
    var kind: Kind
    var title: String
    var message: String

    enum Failure: Equatable {
        /// 强证据的登录失效（status 8 等）。
        case loginExpired
        /// 弱 need_login：需复核本地登录态才能定性。
        case loginUnconfirmed
        case verify
        case signature
        case network
        case other
    }

    /// 失败呈现：弹窗引导（登录/验证）或不弹窗的小提示（其余）。
    enum Presentation {
        case prompt(DouyinRiskPrompt)
        case notice(String)
    }

    private static func rawText(_ error: Error) -> String {
        if let api = error as? CoreAPIError {
            return api.code + " " + api.message + " " + (api.action ?? "")
        }
        return error.localizedDescription // 仅供分类匹配，不上屏
    }

    /// 内核签名（a_bogus/msToken 等）失败：对用户只说人话，且不弹窗。
    /// 内核措辞不固定（sign_failed / a-bogus / 验签失败 / ms_token invalid /
    /// 签名尚未就绪 / 没有签名素材…），按归一化分词匹配，漏认就会把
    /// 原始内核错误弹给用户。「没有签名素材，可能没登录」是签名页没就绪，
    /// 不是登录过期——必须先于登录类判定。
    static func isSignatureFailure(_ error: Error) -> Bool {
        let text = rawText(error).lowercased()
        if ["签名", "验签", "signature", "bogus", "mstoken", "ms_token", "ms-token"]
            .contains(where: { text.contains($0) }) {
            return true
        }
        // sign 作为独立词出现（sign_failed / sign error / invalid sign）；
        // 不用裸子串，免得 "not signed in" 这类登录错误被误判。
        let tokens = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return tokens.contains("sign") || tokens.contains("signing")
    }

    static func classify(_ error: Error) -> Failure {
        if isSignatureFailure(error) { return .signature }
        let text = rawText(error)
        let lower = text.lowercased()
        // 风控/验证：need_verify、8610、passport 身份验证、验证码。
        if let api = error as? CoreAPIError, api.isNeedVerify { return .verify }
        if ["8610", "passport", "验证码", "captcha", "身份验证", "完成验证", "风控"]
            .contains(where: { lower.contains($0) }) {
            return .verify
        }
        // 403 拒绝写操作（上游关注 403 文案含「确认登录和验证状态」）：
        // 已登录也会撞，是风控/签名侧拒绝，不等于登录过期。
        if text.contains("403"), text.contains("拒绝") { return .signature }
        // 强证据真过期：status_code 8 / 用户未登录 / 抖音说没登录 / 已失效。
        let strongLogin = ["用户未登录", "抖音说没登录", "登录已失效", "登录已过期",
                           "登录状态已失效", "cookie 已失效", "cookie已失效",
                           "session expired", "not logged in"]
            .contains(where: { lower.contains($0) })
            || lower.contains("status_code\":8") || lower.contains("status_code: 8")
            || lower.contains("status_code=8") || lower.contains("status 8")
        if strongLogin { return .loginExpired }
        if let api = error as? CoreAPIError, api.isNeedLogin {
            return .loginUnconfirmed
        }
        if error is URLError { return .network }
        if let api = error as? CoreAPIError, api.code == "timeout" { return .network }
        if ["网络", "超时", "timeout", "timed out", "连接失败", "connection"]
            .contains(where: { lower.contains($0) }) {
            return .network
        }
        return .other
    }

    /// 需要用户去登录/验证才可恢复（强证据口径；弱 need_login 不算，
    /// 要先复核登录态，见 resolve）。
    static func needsUserAction(_ error: Error) -> Bool {
        switch classify(error) {
        case .loginExpired, .verify: return true
        default: return false
        }
    }

    static func signatureNotice(actionName: String) -> String {
        "\(actionName)没成功，抖音那边暂时不接受这次操作，已恢复原状，稍后再试。"
    }

    /// 不弹窗小提示的人话文案（按失败类别区分，不一律甩锅登录）。
    static func noticeText(_ error: Error, actionName: String) -> String {
        switch classify(error) {
        case .signature:
            return signatureNotice(actionName: actionName)
        case .network:
            return "\(actionName)没成功，网络不太顺，已恢复原状，稍后再试。"
        case .loginUnconfirmed:
            // 复核后仍登录着（或复核不了）才走到这里：不误报需要登录。
            return "\(actionName)没成功，抖音没接受这次操作，已恢复原状，稍后再试。"
        case .verify:
            return "\(actionName)被抖音风控拦下了，没有生效，稍后再试。"
        case .loginExpired:
            return "登录已失效，\(actionName)没有生效，请重新登录后再试。"
        case .other:
            return "\(actionName)没成功，已恢复原状，稍后再试。"
        }
    }

    /// 定性并决定呈现：弱 need_login 先复核内核登录态——还登录着就按
    /// 普通失败小提示（不误报），确实没登录才弹登录引导；
    /// 复核请求本身失败时也不误报，宁可小提示。
    static func resolve(_ error: Error, actionName: String, mode: String) async -> Presentation {
        switch classify(error) {
        case .loginExpired, .verify:
            return .prompt(from(error, actionName: actionName))
        case .loginUnconfirmed:
            let state = (try? await CoreModeClient.shared.authState(mode)) ?? nil
            if let state, state.signedIn == false {
                return .prompt(DouyinRiskPrompt(
                    kind: .login,
                    title: "需要登录抖音",
                    message: "\(actionName)需要登录后才能生效。请登录后再试。"))
            }
            return .notice(noticeText(error, actionName: actionName))
        case .signature, .network, .other:
            return .notice(noticeText(error, actionName: actionName))
        }
    }

    static func from(_ error: Error, actionName: String) -> DouyinRiskPrompt {
        switch classify(error) {
        case .verify:
            return DouyinRiskPrompt(
                kind: .verify,
                title: "抖音要求先完成验证",
                message: "\(actionName)被抖音风控拦下了，没有生效。\n请先在抖音网页版或官方 App 里刷一会儿、按提示完成验证，再回来重试。"
            )
        case .loginExpired:
            return DouyinRiskPrompt(
                kind: .login,
                title: "登录已失效",
                message: "抖音说当前登录已失效，\(actionName)没有生效。请重新登录后再试。"
            )
        case .loginUnconfirmed:
            // 未复核登录态的同步路径（账号页等）：不武断说已失效，
            // 只说可能需要重新登录；互动写操作走 resolve 复核版。
            return DouyinRiskPrompt(
                kind: .login,
                title: "需要登录抖音",
                message: "\(actionName)需要登录后才能生效；如果已经登录，可能是登录状态失效了。请重新登录后再试。"
            )
        case .signature, .network, .other:
            if error is CoreRuntimeError {
                return DouyinRiskPrompt(
                    kind: .failed,
                    title: "抖音暂时不可用",
                    message: userMessage(error)
                )
            }
            return DouyinRiskPrompt(kind: .failed, title: "\(actionName)没成功",
                                    message: noticeText(error, actionName: actionName))
        }
    }
}

// MARK: - 互动状态

/// 一条作品的互动状态：卡片 extra 给初始计数，play 的 actions 校准，
/// 本地乐观更新先行、内核返回后对齐、失败回滚。
struct DouyinInteractionState: Equatable {
    var liked: Bool?
    var collected: Bool?
    var followed: Bool?
    var likeCount: Int64?
    var collectCount: Int64?
    var commentCount: Int64?
    var shareCount: Int64?
    var canLike: Bool?
    var canCollect: Bool?
    var canFollow: Bool?
}

@MainActor
final class DouyinInteractionStore: ObservableObject {
    @Published private(set) var states: [String: DouyinInteractionState] = [:]
    /// 按作者记的关注状态：同一作者的多条作品共用。
    @Published private(set) var authorFollowed: [String: Bool] = [:]
    @Published var riskPrompt: DouyinRiskPrompt?
    /// 不弹窗的小提示（签名失败静默回滚等）：父级以 toast 呈现，id 变化即重播。
    @Published private(set) var transientNotice: TransientNotice?

    struct TransientNotice: Identifiable, Equatable {
        let id = UUID()
        var text: String
    }

    private var inFlight: Set<String> = []
    /// 本地账号代次：reset 后旧账号在途互动的回调（成功对齐/失败回滚/提示）
    /// 一律作废——回滚尤其危险，会把旧账号的 previous 写进新账号状态。
    private var accountGeneration = 0

    /// 切账号/重新登录：互动状态全部清零，绝不把上一个账号的点赞收藏关注串到新账号。
    func resetForAccountChange() {
        accountGeneration += 1
        states = [:]
        authorFollowed = [:]
        inFlight = []
        riskPrompt = nil
        transientNotice = nil
    }

    /// 作者页 hero 自带的关注态播种：不播种时第一次点「已关注」会被当成去关注，取消不掉。
    func seedFollowed(authorId: String, followed: Bool) {
        guard !authorId.isEmpty, authorFollowed[authorId] == nil else { return }
        authorFollowed[authorId] = followed
    }

    func state(for card: CoreMediaCard) -> DouyinInteractionState {
        var merged = DouyinInteractionState(
            likeCount: card.likeCount,
            collectCount: card.collectCount,
            commentCount: card.commentCount,
            shareCount: card.shareCount
        )
        if let stored = states[card.id] {
            merged.liked = stored.liked
            merged.collected = stored.collected
            merged.followed = stored.followed
            merged.canLike = stored.canLike
            merged.canCollect = stored.canCollect
            merged.canFollow = stored.canFollow
            if let value = stored.likeCount { merged.likeCount = value }
            if let value = stored.collectCount { merged.collectCount = value }
            if let value = stored.commentCount { merged.commentCount = value }
            if let value = stored.shareCount { merged.shareCount = value }
        }
        if merged.followed == nil, let authorId = card.authorId {
            merged.followed = authorFollowed[authorId]
        }
        return merged
    }

    /// play 会话回来后用内核的 actions 校准（不覆盖正在乐观更新的开关态由调用方保证时序）。
    func apply(actions: CorePlayActions?, card: CoreMediaCard) {
        guard let actions else { return }
        var state = states[card.id] ?? DouyinInteractionState()
        if state.liked == nil { state.liked = actions.liked }
        if state.collected == nil { state.collected = actions.collected }
        if state.followed == nil { state.followed = actions.followed }
        state.canLike = actions.canLike
        state.canCollect = actions.canCollect
        state.canFollow = actions.canFollow
        if let value = actions.likeCount, value > 0 { state.likeCount = value }
        if let value = actions.favoriteCount, value > 0 { state.collectCount = value }
        if let value = actions.commentCount, value > 0 { state.commentCount = value }
        if let value = actions.shareCount, value > 0 { state.shareCount = value }
        states[card.id] = state
        if let followed = actions.followed, let authorId = card.authorId, !authorId.isEmpty,
           authorFollowed[authorId] == nil {
            authorFollowed[authorId] = followed
        }
    }

    /// 发评论成功后计数 +1。基准必须含卡片自带计数：旧版只看本地 state，
    /// 没播种时 (nil ?? 0) + 1 把几万的评论数瞬间打成 1。
    func noteCommentPosted(card: CoreMediaCard) {
        var state = states[card.id] ?? DouyinInteractionState()
        if let base = state.commentCount ?? card.commentCount {
            state.commentCount = base + 1
        }
        states[card.id] = state
    }

    // MARK: 真互动（乐观更新 + 失败回滚）

    func toggleLike(mode: String, card: CoreMediaCard) {
        let current = state(for: card)
        if current.canLike == false {
            transientNotice = TransientNotice(text: "这条暂时不能点赞，稍后再试。")
            return
        }
        let target = !(current.liked ?? false)
        perform(mode: mode, card: card, action: "like", on: target, actionName: "点赞") { state in
            state.liked = target
            state.likeCount = max(0, (state.likeCount ?? card.likeCount ?? 0) + (target ? 1 : -1))
        }
    }

    /// 双击只点赞、不取消（与抖音一致）。
    func likeFromDoubleTap(mode: String, card: CoreMediaCard) {
        guard state(for: card).liked != true else { return }
        toggleLike(mode: mode, card: card)
    }

    func toggleCollect(mode: String, card: CoreMediaCard) {
        let current = state(for: card)
        if current.canCollect == false {
            transientNotice = TransientNotice(text: "这条暂时不能收藏，稍后再试。")
            return
        }
        let target = !(current.collected ?? false)
        perform(mode: mode, card: card, action: "collect", on: target, actionName: "收藏") { state in
            state.collected = target
            state.collectCount = max(0, (state.collectCount ?? card.collectCount ?? 0) + (target ? 1 : -1))
        }
    }

    func toggleFollow(mode: String, card: CoreMediaCard) {
        let current = state(for: card)
        if current.canFollow == false {
            transientNotice = TransientNotice(text: "暂时不能关注这个作者，稍后再试。")
            return
        }
        let target = !(current.followed ?? false)
        perform(mode: mode, card: card, action: "follow", on: target, actionName: "关注") { state in
            state.followed = target
        }
    }

    /// 不感兴趣：内核本地保存，成功后由调用方把这条从流里移除。
    func dislike(mode: String, card: CoreMediaCard, onDone: @escaping (Bool) -> Void) {
        let gen = accountGeneration
        Task {
            do {
                _ = try await CoreModeClient.shared.interact(
                    mode: mode, id: card.id, authorId: card.authorId ?? "",
                    action: "dislike", on: true
                )
                // 切账号后回来的成功不移除新账号流里的条目。
                onDone(gen == accountGeneration)
            } catch {
                if !error.isStaleAccount, gen == accountGeneration {
                    switch await DouyinRiskPrompt.resolve(
                        error, actionName: "不感兴趣", mode: mode) {
                    case .prompt(let prompt): riskPrompt = prompt
                    case .notice(let text):
                        transientNotice = TransientNotice(text: text)
                    }
                }
                onDone(false)
            }
        }
    }

    private func perform(mode: String, card: CoreMediaCard, action: String, on: Bool,
                         actionName: String,
                         optimistic: (inout DouyinInteractionState) -> Void) {
        let key = "\(card.id)|\(action)"
        guard !inFlight.contains(key) else { return }
        inFlight.insert(key)

        let previous = states[card.id]
        let previousFollow = card.authorId.flatMap { authorFollowed[$0] }
        var optimisticState = state(for: card)
        optimistic(&optimisticState)
        states[card.id] = optimisticState
        if action == "follow", let authorId = card.authorId, !authorId.isEmpty {
            authorFollowed[authorId] = on
        }

        let gen = accountGeneration
        Task {
            // 旧代次的 defer 不得摘掉新账号同 key 的在途标记。
            defer { if gen == accountGeneration { inFlight.remove(key) } }
            do {
                let actions = try await CoreModeClient.shared.interact(
                    mode: mode, id: card.id, authorId: card.authorId ?? "",
                    action: action, on: on
                )
                guard gen == accountGeneration else { return }
                // 内核确认值对齐（计数以服务端为准；开关态以本次操作为准，
                // 避免内核缓存的旧视频对象把刚切换的状态盖回去）。
                var confirmed = states[card.id] ?? optimisticState
                if let value = actions.likeCount, value > 0 { confirmed.likeCount = value }
                if let value = actions.favoriteCount, value > 0 { confirmed.collectCount = value }
                if let value = actions.commentCount, value > 0 { confirmed.commentCount = value }
                if let value = actions.shareCount, value > 0 { confirmed.shareCount = value }
                confirmed.canLike = actions.canLike
                confirmed.canCollect = actions.canCollect
                confirmed.canFollow = actions.canFollow
                states[card.id] = confirmed
            } catch {
                // 旧账号的失败不回滚、不提示：状态已清零，回滚会把旧值写进新账号。
                guard gen == accountGeneration, !error.isStaleAccount else { return }
                // 回滚乐观更新，并把原因讲清楚（风控/登录/其他）。
                states[card.id] = previous
                if action == "follow", let authorId = card.authorId, !authorId.isEmpty {
                    authorFollowed[authorId] = previousFollow
                }
                // 先分类再呈现：真过期/风控才弹窗引导；签名/网络/普通失败
                // （含已登录时撞的弱 need_login）静默回滚+人话小提示，
                // 不误报「需要登录」、不弹原始内核错误。
                switch await DouyinRiskPrompt.resolve(
                    error, actionName: actionName, mode: mode) {
                case .prompt(let prompt):
                    riskPrompt = prompt
                case .notice(let text):
                    transientNotice = TransientNotice(text: text)
                }
            }
        }
    }
}

// MARK: - 频道与流数据

/// 抖音频道（与内核 dyChannels 同序）：推荐/App推荐全屏流，精选/关注/历史网格，
/// 关注直播/直播进直播网格与直播间，我的进个人中心（阶段 B）。
struct DouyinChannel: Identifiable, Hashable {
    enum Kind: Hashable {
        /// 全屏竖滑流。
        case feed
        /// 视频网格（精选/关注/历史）。
        case grid
        /// 直播间网格（关注直播/直播），内容由 DouyinLiveGridView 自己拉。
        case live
        /// 个人中心（我的），内容由 DouyinMineView 自己拉。
        case mine
    }

    let id: String
    let title: String
    let isGrid: Bool
    var kind: Kind = .grid

    static let all: [DouyinChannel] = [
        DouyinChannel(id: "recommend", title: "推荐", isGrid: false, kind: .feed),
        DouyinChannel(id: "app", title: "App推荐", isGrid: false, kind: .feed),
        DouyinChannel(id: "picks", title: "精选", isGrid: true, kind: .grid),
        DouyinChannel(id: "follow", title: "关注", isGrid: true, kind: .grid),
        DouyinChannel(id: "follow_live", title: "关注直播", isGrid: false, kind: .live),
        DouyinChannel(id: "live", title: "直播", isGrid: false, kind: .live),
        DouyinChannel(id: "history", title: "历史", isGrid: true, kind: .grid),
        DouyinChannel(id: "mine", title: "我的", isGrid: false, kind: .mine)
    ]

    static func find(_ id: String) -> DouyinChannel {
        all.first { $0.id == id } ?? all[0]
    }
}

@MainActor
final class DouyinFeedModel: ObservableObject {
    enum Phase: Equatable {
        case loading
        case ready
        case empty
        /// 内核未链接/起不来：优雅降级，不空白不崩。
        case kernelUnavailable(String)
        case failed(message: String, needLogin: Bool)
    }

    @Published private(set) var channel: DouyinChannel
    @Published private(set) var items: [CoreMediaCard] = []
    @Published private(set) var phase: Phase = .loading
    /// 分页状态机（收敛批6 CursorPager）。
    @Published private(set) var pager = CursorPager()
    var loadingMore: Bool { pager.isLoadingMore }
    /// 分页（loadMore）失败原因：显形给重试，不静默把 hasMore 关死。
    var loadMoreFailure: String? { pager.loadMoreFailure }
    @Published private(set) var signedIn = false
    /// auth/status 给的当前账号名（可能为空，账号列表里有更全的信息）。
    @Published private(set) var accountName = ""
    /// 本地有登录 Cookie 却被需登录接口回 need_login：Cookie 已被抖音作废。
    /// 与 signedIn 分开记，UI 显示「登录已失效」而不是假装还登录着。
    @Published private(set) var authExpired = false
    /// 精选的分类筛选（内核 filters）。
    @Published private(set) var filters: [CoreFilterOption] = []
    @Published private(set) var selectedFilter: String = ""

    let mode: String
    private var didStart = false

    /// 频道快照：切分类/切平台回来不重拉、不回顶——每个频道（+筛选）
    /// 的列表/游标/筛选都留一份，切回直接恢复。静态跨实例共享：
    /// 发现页切到其他平台再切回、视图重建时首帧就有内容（常驻预加载）。
    /// 换账号/重新登录时整表失效（refreshAfterLogin 清）。
    struct ChannelSnapshot {
        var items: [CoreMediaCard]
        var cursor: String
        var hasMore: Bool
        var filters: [CoreFilterOption]
        var phase: Phase
    }
    private static var sharedSnapshots: [String: ChannelSnapshot] = [:]
    private var snapshotKey: String { "\(mode)|\(channel.id)|\(selectedFilter)" }

    private func saveSnapshot() {
        guard channel.kind == .feed || channel.kind == .grid else { return }
        guard phase == .ready || phase == .empty else { return }
        Self.sharedSnapshots[snapshotKey] = ChannelSnapshot(
            items: items, cursor: pager.cursor, hasMore: pager.hasMore,
            filters: filters, phase: phase)
    }

    @discardableResult
    private func restoreSnapshot() -> Bool {
        guard let snap = Self.sharedSnapshots[snapshotKey] else { return false }
        items = snap.items
        pager.restore(cursor: snap.cursor, hasMore: snap.hasMore, seenIDs: snap.items.map(\.id))
        filters = snap.filters
        phase = snap.phase
        return true
    }

    init(mode: String) {
        self.mode = mode
        self.channel = DouyinChannel.find(DouyinPrefs.lastChannelId)
        // 常驻缓存命中：首帧直接 ready，不等网络（切到发现页不转圈）。
        _ = restoreSnapshot()
    }

    func start() {
        guard !didStart else { return }
        didStart = true
        Task { await bootstrap() }
    }

    /// 显式重试/下拉刷新：强制重拉当前频道（不吃快照）；
    /// 内核不可用时走 bootstrap 重新检查内核。
    func retry() {
        Task { await retryAndWait() }
    }

    /// 下拉刷新等待首屏（.refreshable 菊花跟着真实请求走）。
    func retryAndWait() async {
        if case .kernelUnavailable = phase {
            await bootstrap()
        } else {
            await load(reset: true)
        }
    }

    /// 登录回来后刷新登录态并重拉当前频道。账号可能已换：快照整表失效，
    /// 不把上一个账号的列表留给新账号。
    func refreshAfterLogin() {
        Self.sharedSnapshots = Self.sharedSnapshots.filter { !$0.key.hasPrefix("\(mode)|") }
        Task {
            await refreshAuth()
            await load(reset: true)
        }
    }

    func selectChannel(_ next: DouyinChannel) {
        guard next.id != channel.id else { return }
        saveSnapshot() // 离开前存好当前频道，切回原样恢复
        pager.invalidate() // 作废在途加载，别盖掉恢复的快照
        channel = next
        DouyinPrefs.lastChannelId = next.id
        selectedFilter = ""
        filters = []
        if channel.kind == .live || channel.kind == .mine {
            items = []
            pager.restore(cursor: "", hasMore: false, seenIDs: [])
            phase = .ready
            return
        }
        if restoreSnapshot() { return } // 切回不重拉
        items = []
        phase = .loading
        Task { await load(reset: true) }
    }

    func selectFilter(_ value: String) {
        guard value != selectedFilter else { return }
        saveSnapshot()
        pager.invalidate()
        selectedFilter = value
        if restoreSnapshot() { return }
        items = []
        phase = .loading
        Task { await load(reset: true) }
    }

    func loadMoreIfNeeded(currentIndex: Int) {
        // 距尾 8 条就提前拉，快速连滑不见底转圈。
        guard currentIndex >= items.count - 8, pager.hasMore, !loadingMore,
              loadMoreFailure == nil, phase == .ready else { return }
        loadMore()
    }

    func retryLoadMore() {
        guard phase == .ready, pager.beginRetryLoadMore() != nil else { return }
        Task { await fetchMore() }
    }

    func loadMore() {
        guard phase == .ready, pager.beginLoadMore() != nil else { return }
        Task { await fetchMore() }
    }

    /// 从搜索/作者/网格挑中一条时插到流前面（已在流里则不动，由调用方定位）。
    func prepend(_ card: CoreMediaCard) {
        guard !items.contains(where: { $0.id == card.id }) else { return }
        items.insert(card, at: 0)
        pager.noteSeen([card.id])
        if phase != .ready { phase = .ready }
        saveSnapshot()
    }

    func remove(id: String) {
        items.removeAll { $0.id == id }
        if items.isEmpty, phase == .ready { phase = .empty }
        saveSnapshot()
    }

    private func bootstrap() async {
        guard MyDouyinCoreBuiltin.isLinked else {
            phase = .kernelUnavailable(
                "此版本暂不支持抖音，抖音流暂时打不开。其他平台不受影响。"
            )
            return
        }
        do {
            _ = try await MyDouyinCoreRuntime.shared.info()
        } catch {
            let message = userMessage(error)
            phase = .kernelUnavailable(message)
            return
        }
        await refreshAuth()
        if items.isEmpty {
            await load(reset: true)
        }
        prefetchAdjacentChannel()
    }

    /// 常驻预加载：首个频道就绪后后台预取相邻全屏频道（推荐↔App推荐），
    /// 横滑/点按切过去时已有快照、直接显内容不转圈。只预取一份、不抢当前带宽
    /// 太久（单请求），失败静默（切过去时正常加载）。
    private func prefetchAdjacentChannel() {
        let adjacentId: String?
        switch channel.id {
        case "recommend": adjacentId = "app"
        case "app": adjacentId = "recommend"
        default: adjacentId = nil
        }
        guard let adjacentId,
              Self.sharedSnapshots["\(mode)|\(adjacentId)|"] == nil else { return }
        let mode = self.mode
        Task {
            guard let page = try? await CoreModeClient.shared.feed(
                mode, channel: adjacentId, cursor: "", filter: "", photos: true)
            else { return }
            var fresh = page.items ?? []
            if fresh.isEmpty { fresh = (page.shelves ?? []).flatMap { $0.items ?? [] } }
            guard !fresh.isEmpty else { return }
            Self.sharedSnapshots["\(mode)|\(adjacentId)|"] = ChannelSnapshot(
                items: fresh, cursor: page.nextCursor ?? "",
                hasMore: (page.hasMore ?? !(page.nextCursor ?? "").isEmpty),
                filters: [], phase: .ready)
        }
    }

    private func refreshAuth() async {
        if let state = (try? await CoreModeClient.shared.authState(mode)) ?? nil {
            signedIn = state.signedIn ?? false
            accountName = state.account ?? ""
            if !signedIn { authExpired = false }
        }
    }

    private func load(reset: Bool) async {
        // 直播/我的频道由各自的页面拉数据，这里只清掉上一频道的残留列表，
        // 避免全屏流同步播放逻辑拿旧 items 误播。
        if channel.kind == .live || channel.kind == .mine {
            items = []
            filters = []
            pager.restore(cursor: "", hasMore: false, seenIDs: [])
            phase = .ready
            return
        }
        if reset {
            let gen = pager.reset()
            phase = .loading
            await fetchPages(generation: gen, cursor: "", replacing: true)
        } else {
            loadMore()
        }
    }

    private func fetchMore() async {
        await fetchPages(generation: pager.generation, cursor: pager.cursor, replacing: false)
    }

    private func fetchPages(generation gen: Int, cursor startCursor: String, replacing: Bool) async {
        var cursor = startCursor
        var replacing = replacing
        while true {
            do {
                let filter = selectedFilter.isEmpty ? "" : "tab=\(selectedFilter)"
                let page = try await CoreModeClient.shared.feed(
                    mode, channel: channel.id, cursor: cursor,
                    filter: filter, photos: true)
                guard gen == pager.generation else { return }
                if let group = page.filters?.first(where: { $0.key == "tab" }) {
                    filters = group.options ?? []
                }
                var incoming = page.items ?? []
                if incoming.isEmpty { incoming = (page.shelves ?? []).flatMap { $0.items ?? [] } }
                let outcome = pager.apply(
                    ids: incoming.map(\.id), nextCursor: page.nextCursor,
                    pageHasMore: (page.hasMore ?? !(page.nextCursor ?? "").isEmpty) && !incoming.isEmpty,
                    generation: gen, replacing: replacing)
                switch outcome {
                case .stale:
                    return
                case .continueLoading:
                    cursor = pager.cursor
                    replacing = false
                    continue
                case .duplicateLimit:
                    phase = items.isEmpty ? .empty : .ready
                    saveSnapshot()
                    return
                case .applied(let fresh):
                    let freshSet = Set(fresh)
                    let freshCards = incoming.filter { freshSet.contains($0.id) }
                    items = replacing ? freshCards : items + freshCards
                    phase = items.isEmpty ? .empty : .ready
                    saveSnapshot()
                    // 只有需登录频道（关注/历史）成功才证明 Cookie 还有效；
                    // 推荐等公开频道成功不能洗白已确认的失效状态。
                    if channel.id == "follow" || channel.id == "history" {
                        authExpired = false
                    }
                    return
                }
            } catch {
                // 旧账号在途请求的失败不写新账号的 phase（重拉由切账号流程触发）。
                guard gen == pager.generation, !error.isStaleAccount else {
                    _ = pager.fail(error, generation: gen, replacing: replacing)
                    return
                }
                _ = pager.fail(error, generation: gen, replacing: replacing)
                if error is CoreRuntimeError {
                    phase = .kernelUnavailable(userMessage(error))
                } else if replacing || items.isEmpty {
                    let needLogin = (error as? CoreAPIError)?.isNeedLogin ?? false
                    // 本地有 Cookie 还被拒 = 登录已失效，与「从没登录」分开提示。
                    if needLogin, signedIn { authExpired = true }
                    phase = .failed(message: userMessage(error), needLogin: needLogin)
                }
                // 分页失败：pager 已保留 cursor 并写 loadMoreFailure，footer 重试。
                return
            }
        }
    }
}
