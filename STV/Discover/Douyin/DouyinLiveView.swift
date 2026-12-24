import AVFoundation
import SwiftUI
import UIKit

// MARK: - 直播频道网格（live / follow_live）

/// 内核 `live`（直播广场）与 `follow_live`（关注直播，需登录）频道：
/// 卡片 id 形如 `live:<webRID>`，点入直播间。关注频道网格里置顶的直播卡也走同一入口。
struct DouyinLiveGridView: View {
    let mode: String
    /// "live" 或 "follow_live"。
    let channelId: String
    let channelTitle: String
    let bottomPad: CGFloat
    var topPad: CGFloat = 64
    var reloadToken: Int = 0
    @ObservedObject var authStore: DouyinAuthStore
    var onPickLive: (CoreMediaCard) -> Void
    var onLogin: () -> Void
    var onAccounts: () -> Void

    @State private var items: [CoreMediaCard] = []
    @State private var cursor = ""
    @State private var hasMore = true
    @State private var loading = true
    @State private var loadingMore = false
    @State private var failure: Failure?
    @State private var loadMoreFailure: String?
    @State private var generation = 0
    /// 账号代次观察：常驻层切账号后旧账号的关注直播列表立刻失效重拉。
    @ObservedObject private var accountSession = CoreAccountSession.shared
    @State private var inFlightResetKey: String?
    @State private var emptyAutoPages = 0
    @Environment(\.layoutMetrics) private var layout

    private struct Failure {
        var message: String
        var needLogin: Bool
        var needVerify: Bool
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if case .expired = authStore.health {
                    expiredBanner
                }
                content
            }
            .padding(.top, topPad)
            .padding(.bottom, bottomPad)
        }
        .scrollIndicators(.hidden)
        .refreshable { await load(reset: true) }
        .task { await load(reset: true) }
        .onChange(of: reloadToken) { _ in
            invalidateForAccountChange()
        }
        .onChange(of: accountSession.generation(for: mode)) { _ in
            invalidateForAccountChange()
        }
        .onChange(of: channelId) { _ in
            Task { await load(reset: true) }
        }
        .accessibilityIdentifier("douyin.liveGrid")
    }

    private var expiredBanner: some View {
        Button {
            DS.tick()
            onLogin()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "person.crop.circle.badge.exclamationmark")
                    .font(.stv(13, weight: .semibold))
                Text("登录已失效，关注直播可能不全 · 重新登录")
                    .font(.stv(12.5, weight: .semibold))
                Image(systemName: "chevron.right")
                    .font(.stv(10, weight: .bold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 13)
            .frame(height: 36)
            .background(Color(red: 1.0, green: 0.23, blue: 0.36).opacity(0.85), in: Capsule())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private var content: some View {
        if let failure, items.isEmpty {
            failureView(failure)
        } else if loading, items.isEmpty {
            ProgressView()
                .tint(.white)
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
        } else if items.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.stv(30, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
                Text(channelId == "follow_live" ? "关注的人暂时没有在直播" : "暂时没有直播")
                    .font(.stv(14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Text("下拉可以刷新。")
                    .font(.stv(12))
                    .foregroundStyle(.white.opacity(0.55))
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 60)
        } else {
            // 卡片是 3:4 竖海报，列数按竖版标准宽（旧横版列数把卡拉成 174×232）。
            LazyVGrid(columns: layout.posterGridItems(spacing: 10), spacing: 14) {
                ForEach(items, id: \.id) { card in
                    Button {
                        DS.tick()
                        onPickLive(card)
                    } label: {
                        DouyinGridCard(card: card)
                    }
                    .buttonStyle(.plain)
                    .onAppear {
                        if card.id == items.suffix(8).first?.id { loadMore() }
                    }
                }
            }
            .padding(.horizontal, layout.pagePadding)
            if loadingMore {
                ProgressView().tint(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            } else if let loadMoreFailure {
                VStack(spacing: 8) {
                    Text("加载更多失败：\(loadMoreFailure)")
                        .font(.stv(12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                        .multilineTextAlignment(.center)
                    Button {
                        DS.tick()
                        self.loadMoreFailure = nil
                        loadMore()
                    } label: {
                        Text("重试加载")
                            .font(.stv(13, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 8)
                            .background(.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
        }
    }

    private func failureView(_ failure: Failure) -> some View {
        VStack(spacing: 12) {
            Image(systemName: failure.needLogin
                  ? "person.crop.circle.badge.exclamationmark"
                  : "wifi.exclamationmark")
                .font(.stv(32, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
            Text(failure.needVerify ? "抖音要求先完成验证"
                 : failure.needLogin ? "登录后查看\(channelTitle)" : "加载失败")
                .font(.stv(16, weight: .semibold))
                .foregroundStyle(.white)
            Text(failure.message)
                .font(.stv(12.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 44)
            HStack(spacing: 10) {
                if failure.needLogin {
                    Button {
                        DS.tick()
                        onLogin()
                    } label: {
                        Text("去登录")
                            .font(.stv(14, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                            .background(.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    Button {
                        DS.tick()
                        onAccounts()
                    } label: {
                        Text("切换账号")
                            .font(.stv(14, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().stroke(.white.opacity(0.15), lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        DS.tick()
                        Task { await load(reset: true) }
                    } label: {
                        Text("重新加载")
                            .font(.stv(14, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                            .background(.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    private func loadMore() {
        guard hasMore, !loading, !loadingMore else { return }
        Task { await load(reset: false) }
    }

    private func invalidateForAccountChange() {
        items = []
        cursor = ""
        hasMore = true
        failure = nil
        loadMoreFailure = nil
        loading = true
        Task { await load(reset: true) }
    }

    private func load(reset: Bool) async {
        let resetKey = reset
            ? accountSession.accountKey(mode: mode, accountId: authStore.activeAccount?.id)
                + "|\(channelId)"
            : nil
        if let resetKey {
            guard inFlightResetKey != resetKey else { return }
            inFlightResetKey = resetKey
        }
        generation += 1
        let gen = generation
        let accountGen = accountSession.generation(for: mode)
        if reset {
            cursor = ""
            hasMore = true
            loading = true
            failure = nil
            loadMoreFailure = nil
        } else {
            guard hasMore, !loadingMore else { return }
            loadingMore = true
            loadMoreFailure = nil
        }
        defer {
            if let resetKey, inFlightResetKey == resetKey { inFlightResetKey = nil }
            if gen == generation {
                loading = false
                loadingMore = false
            }
        }
        do {
            let page = try await CoreModeClient.shared.feed(
                mode, channel: channelId, cursor: reset ? "" : cursor)
            guard gen == generation,
                  accountGen == accountSession.generation(for: mode) else { return }
            // 只留直播卡：频道里混入的非直播卡不进直播间网格。
            let fresh = (page.items ?? []).filter(\.isLiveCard)
            if reset {
                items = fresh
            } else {
                let known = Set(items.map(\.id))
                items += fresh.filter { !known.contains($0.id) }
            }
            cursor = page.nextCursor ?? ""
            hasMore = (page.hasMore ?? !cursor.isEmpty) && !(page.items ?? []).isEmpty
            // 过滤后整页无直播卡但还有下一页：自动续拉（上限 3 页），
            // 不留假空网格让人以为没直播。
            if fresh.isEmpty, hasMore, emptyAutoPages < 3 {
                emptyAutoPages += 1
                let gen = generation
                Task {
                    try? await Task.sleep(nanoseconds: 60_000_000)
                    if gen == generation { loadMore() }
                }
            } else if !fresh.isEmpty {
                emptyAutoPages = 0
            }
            failure = nil
            loadMoreFailure = nil
            if channelId == "follow_live" { authStore.noteSuccess() }
        } catch {
            guard gen == generation, !error.isStaleAccount,
                  accountGen == accountSession.generation(for: mode) else { return }
            authStore.note(error: error)
            if reset || items.isEmpty {
                let api = error as? CoreAPIError
                failure = Failure(
                    message: error.localizedDescription,
                    needLogin: api?.isNeedLogin ?? false,
                    needVerify: api?.isNeedVerify ?? false)
                if reset { items = [] }
                hasMore = false
            } else {
                loadMoreFailure = error.localizedDescription // 保留游标可重试
            }
        }
    }
}

// MARK: - 直播弹幕 WS

/// `GET /api/v1/danmaku/ws?source=douyin&roomId=<webRID>`：每帧一个 DanmakuItem。
/// 内核在主播下播/房间不存在时以 WS close reason 带回原因（如「主播已下播」），
/// 这里原样展示，不假装还在连。断线不自动重连刷屏，给手动重连。
@MainActor
final class DouyinLiveDanmakuClient: ObservableObject {
    enum State: Equatable {
        case idle
        case connecting
        case connected
        case ended(String)
    }

    @Published private(set) var messages: [CoreDanmakuItem] = []
    @Published private(set) var state: State = .idle

    private var task: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var generation = 0
    private let cap = 200

    func start(mode: String, roomId: String, wsEndpoint: String?) {
        stop()
        generation += 1
        let gen = generation
        state = .connecting
        Task {
            do {
                let url = try await CoreModeClient.shared.liveDanmakuURL(
                    mode: mode, roomId: roomId, wsEndpoint: wsEndpoint)
                guard gen == generation else { return }
                var request = URLRequest(url: url)
                request.timeoutInterval = 20
                let socket = URLSession.shared.webSocketTask(with: request)
                task = socket
                socket.resume()
                state = .connected
                receiveLoop(socket: socket, generation: gen)
            } catch {
                guard gen == generation else { return }
                state = .ended("弹幕连接失败：\(error.localizedDescription)")
            }
        }
    }

    func stop() {
        generation += 1
        receiveTask?.cancel()
        receiveTask = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        if state != .idle { state = .idle }
    }

    /// 本地追加自己刚发成功的一条（内核确认后才调用）。
    func appendOwn(_ item: CoreDanmakuItem) {
        messages.append(item)
        if messages.count > cap { messages.removeFirst(messages.count - cap) }
    }

    private func receiveLoop(socket: URLSessionWebSocketTask, generation gen: Int) {
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await socket.receive()
                    guard let self, gen == self.generation else { return }
                    let data: Data?
                    switch message {
                    case .data(let value): data = value
                    case .string(let text): data = Data(text.utf8)
                    @unknown default: data = nil
                    }
                    if let data,
                       let item = try? JSONDecoder().decode(CoreDanmakuItem.self, from: data),
                       !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.messages.append(item)
                        if self.messages.count > self.cap {
                            self.messages.removeFirst(self.messages.count - self.cap)
                        }
                    }
                } catch {
                    guard let self, gen == self.generation else { return }
                    let reason = socket.closeReason
                        .flatMap { String(data: $0, encoding: .utf8) }?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    self.state = .ended(
                        (reason?.isEmpty == false) ? reason! : "弹幕已断开")
                    return
                }
            }
        }
    }
}

// MARK: - 直播间

/// 直播间全屏页：复用阶段 A 播放器池播 live 会话（HLS），WS 弹幕聊天区，
/// 发评论走 `POST /live/comment`（内核确认后才上屏），关注主播走 interact follow。
/// 直播点赞内核没有接口（shortActions 对 live 的 canLike=false），
/// 点心只明确提示不支持，不做假动画冒充已点赞。
struct DouyinLiveRoomView: View {
    let mode: String
    let card: CoreMediaCard
    @ObservedObject var authStore: DouyinAuthStore
    var onLogin: () -> Void
    var onClose: () -> Void

    @StateObject private var pool: DouyinPlayerPool
    @StateObject private var danmaku = DouyinLiveDanmakuClient()
    @State private var session: CorePlaySession?
    @State private var followed: Bool?
    @State private var followBusy = false
    @State private var draft = ""
    @State private var sending = false
    @ObservedObject private var danmakuPrefs = DouyinDanmakuPrefs.shared
    @State private var paused = false
    @State private var toast: String?
    @State private var riskPrompt: DouyinRiskPrompt?
    @State private var showShareSheet = false
    @FocusState private var inputFocused: Bool

    /// 内核直播评论上限（dy.LiveCommentLimit）。
    private let commentLimit = 50

    init(mode: String, card: CoreMediaCard, authStore: DouyinAuthStore,
         onLogin: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.mode = mode
        self.card = card
        self.authStore = authStore
        self.onLogin = onLogin
        self.onClose = onClose
        _pool = StateObject(wrappedValue: DouyinPlayerPool(mode: mode))
    }

    private var roomId: String {
        // 真房号在 extra.roomId（字符串/数字都可能）；card.id 可能是作品 id
        // 或 live:<非房号>，只在 extra 缺失时才从 id 兜底剥前缀。
        if let roomId = card.liveRoomId { return roomId }
        return card.id.hasPrefix("live:") ? String(card.id.dropFirst(5)) : card.id
    }

    private var authorName: String {
        session?.author ?? card.author ?? "主播"
    }

    private var authorId: String {
        session?.authorId ?? card.authorId ?? ""
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            videoLayer
            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                if danmakuPrefs.enabled {
                    chatList
                }
                inputBar
            }
            if let toast {
                Text(toast)
                    .font(.stv(12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(.black.opacity(0.62), in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .center)
                    .allowsHitTesting(false)
            }
        }
        .task {
            pool.onSession = { _, newSession in
                session = newSession
                if followed == nil { followed = newSession.actions?.followed }
                // 直播播放不需登录，会话成功不证明 Cookie 有效，不清失效状态。
            }
            pool.prepare(card: card)
            pool.activate(id: card.id)
            danmaku.start(mode: mode, roomId: roomId, wsEndpoint: nil)
        }
        .onDisappear {
            danmaku.stop()
            pool.teardownAll()
        }
        .alert(item: $riskPrompt) { prompt in riskAlert(prompt) }
        .sheet(isPresented: $showShareSheet) {
            DouyinShareSheet(
                card: card,
                shareURL: URL(string: "https://live.douyin.com/\(roomId)"),
                shareText: "\(authorName) 的直播间",
                onLogin: { onClose(); onLogin() },
                onToast: { flash($0) })
        }
        .accessibilityIdentifier("douyin.liveRoom")
    }

    // MARK: 视频层

    @ViewBuilder
    private var videoLayer: some View {
        ZStack {
            // 官方直播间布局：横版画面完整显示，上下以封面模糊填充——
            // 明亮提饱和、不压黑（旧版 fit 封面压在纯黑上，上下阴沉）。
            ZStack {
                LinearGradient(colors: [Color(white: 0.24), Color(white: 0.10)],
                               startPoint: .top, endPoint: .bottom)
                CoverBackdrop(url: session?.cover ?? card.cover ?? "")
                    .saturation(1.18)
                    .brightness(0.04)
            }
            .ignoresSafeArea()
            if pool.entry(card.id)?.player == nil {
                DouyinRemoteImage(rawURL: session?.cover ?? card.cover, contentMode: .fit,
                                  maxPixelSize: CoverPixels.hero) {
                    Color.clear
                }
                .ignoresSafeArea()
                .clipped()
            }
            if let player = pool.entry(card.id)?.player {
                GeometryReader { geo in
                    DouyinVideoSurface(
                        player: player,
                        gravity: DouyinVideoGravity.resolve(
                            videoAspect: session?.aspectRatio,
                            isVertical: session?.isVertical ?? card.isVertical,
                            isLive: true,
                            containerSize: geo.size
                        )
                    )
                }
                .ignoresSafeArea()
            }
            LinearGradient(
                colors: [.black.opacity(0.32), .clear, .clear, .black.opacity(0.42)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)

            if let failed = pool.failed[card.id] {
                VStack(spacing: 12) {
                    Image(systemName: "dot.radiowaves.left.and.right.slash")
                        .font(.stv(32, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    Text("直播间暂时打不开")
                        .font(.stv(16, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(failed)
                        .font(.stv(12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 44)
                    Button {
                        DS.tick()
                        retryPlay()
                    } label: {
                        Text("重试")
                            .font(.stv(14, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 10)
                            .background(.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(20)
                .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(.horizontal, 32)
            } else if pool.entry(card.id)?.player == nil {
                VStack(spacing: 10) {
                    ProgressView().tint(.white)
                    Text("正在进入直播间…")
                        .font(.stv(12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                }
            } else if paused {
                Image(systemName: "play.circle.fill")
                    .font(.stv(54))
                    .foregroundStyle(.white.opacity(0.9))
                    .shadow(color: .black.opacity(0.4), radius: 8, y: 2)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            inputFocused = false
            togglePause()
        }
    }

    private func togglePause() {
        guard pool.entry(card.id)?.player != nil else { return }
        paused = pool.toggleUserPause(id: card.id)
    }

    private func retryPlay() {
        pool.teardownAll()
        session = nil
        paused = false
        pool.prepare(card: card)
        pool.activate(id: card.id)
        danmaku.start(mode: mode, roomId: roomId, wsEndpoint: nil)
    }

    // MARK: 顶栏（主播 + 关注 + 画质/弹幕开关 + 关闭）

    private var topBar: some View {
        HStack(spacing: 10) {
            DouyinRemoteImage(rawURL: session?.authorAvatar ?? card.authorAvatar,
                              contentMode: .fill, maxPixelSize: CoverPixels.thumb) {
                Circle().fill(Color(white: 0.25))
            }
            .frame(width: 38, height: 38)
            .clipShape(Circle())
            .overlay(Circle().stroke(.white.opacity(0.3), lineWidth: 0.7))

            VStack(alignment: .leading, spacing: 1) {
                Text(authorName)
                    .font(.stv(14.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(topSubtitle)
                    .font(.stv(11))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            }

            followButton

            Spacer(minLength: 0)

            if let qualities = session?.qualities, qualities.count > 1 {
                Menu {
                    ForEach(qualities) { quality in
                        Button {
                            DS.tick()
                            pool.switchQuality(card: card, quality: quality.id)
                            pool.activate(id: card.id)
                        } label: {
                            if quality.active ?? false {
                                Label(quality.label, systemImage: "checkmark")
                            } else {
                                Text(quality.label)
                            }
                        }
                    }
                } label: {
                    Text("画质")
                        .font(.stv(12, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
                        .frame(height: 34)
                        .contentShape(Rectangle())
                }
            }

            Button {
                DS.tick()
                danmakuPrefs.enabled.toggle()
            } label: {
                Image(systemName: danmakuPrefs.enabled ? "text.bubble.fill" : "text.bubble")
                    .font(.stv(14, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
                    .frame(width: 38, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(danmakuPrefs.enabled ? "隐藏弹幕" : "显示弹幕")

            Button {
                DS.tick()
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.stv(14, weight: .bold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
                    .frame(width: 38, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("退出直播间")
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
    }

    private var topSubtitle: String {
        var parts: [String] = []
        if let subtitle = session?.subtitle, !subtitle.isEmpty {
            parts.append(subtitle)
        } else if let subtitle = card.subtitle, !subtitle.isEmpty {
            parts.append(subtitle)
        }
        switch danmaku.state {
        case .connecting: parts.append("弹幕连接中")
        case .ended(let reason): parts.append(reason)
        case .idle, .connected: break
        }
        return parts.isEmpty ? "直播中" : parts.joined(separator: " · ")
    }

    private var followButton: some View {
        Button {
            DS.tick()
            toggleFollow()
        } label: {
            if followBusy {
                ProgressView().tint(.white)
                    .frame(width: 62, height: 32)
            } else {
                Text(followed == true ? "已关注" : "关注")
                    .font(.stv(13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 62, height: 32)
            }
        }
        .background(
            followed == true
                ? AnyShapeStyle(Color.white.opacity(0.18))
                : AnyShapeStyle(Color(red: 1.0, green: 0.23, blue: 0.36)),
            in: Capsule()
        )
        .buttonStyle(.plain)
        .disabled(followBusy)
    }

    private func toggleFollow() {
        guard !authorId.isEmpty else {
            flash("这个直播间没有主播信息，暂时无法关注")
            return
        }
        let target = !(followed ?? false)
        followBusy = true
        Task {
            defer { followBusy = false }
            do {
                let actions = try await CoreModeClient.shared.interact(
                    mode: mode, id: card.id, authorId: authorId,
                    action: "follow", on: target)
                followed = actions.followed ?? target
                authStore.noteSuccess()
                flash(target ? "已关注主播" : "已取消关注")
            } catch {
                if error.isStaleAccount { return }
                authStore.note(error: error)
                riskPrompt = DouyinRiskPrompt.from(error, actionName: "关注主播")
            }
        }
    }

    // MARK: 弹幕聊天区 + 输入

    private var chatList: some View {
        VStack(alignment: .leading, spacing: 5) {
            if case .ended(let reason) = danmaku.state {
                HStack(spacing: 8) {
                    Text(reason)
                        .font(.stv(11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                    Button {
                        DS.tick()
                        danmaku.start(mode: mode, roomId: roomId,
                                      wsEndpoint: session?.danmaku?.wsEndpoint)
                    } label: {
                        Text("重连弹幕")
                            .font(.stv(11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .background(.white.opacity(0.2), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.black.opacity(0.4), in: Capsule())
            }
            ForEach(Array(danmaku.messages.suffix(8).enumerated()), id: \.offset) { pair in
                chatRow(pair.element)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func chatRow(_ item: CoreDanmakuItem) -> some View {
        HStack(alignment: .top, spacing: 5) {
            if let badge = item.badge, !badge.isEmpty {
                Text(badge)
                    .font(.stv(10, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color(red: 1.0, green: 0.23, blue: 0.36).opacity(0.85),
                                in: Capsule())
            }
            Text(chatText(item))
                .font(.stv(13, weight: .medium))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.6), radius: 2, y: 1)
                .lineLimit(2)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .frame(maxWidth: 320, alignment: .leading)
    }

    private func chatText(_ item: CoreDanmakuItem) -> String {
        if let user = item.user, !user.isEmpty {
            return "\(user)：\(item.text)"
        }
        return item.text
    }

    private var inputBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                TextField("说点什么…", text: $draft)
                    .font(.stv(14))
                    .foregroundStyle(.white)
                    .submitLabel(.send)
                    .focused($inputFocused)
                    .onSubmit { sendComment() }
                    .onChange(of: draft) { new in
                        if new.count > commentLimit {
                            draft = String(new.prefix(commentLimit))
                        }
                    }
                if !draft.isEmpty {
                    Text("\(draft.count)/\(commentLimit)")
                        .font(.stv(10.5))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 42)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.15), lineWidth: 0.6))

            Button {
                DS.tick()
                showShareSheet = true
            } label: {
                Image(systemName: "arrowshape.turn.up.right.fill")
                    .font(.stv(15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(.black.opacity(0.36), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("转发直播间")

            Button {
                DS.tick()
                flash("内核暂不支持直播点赞")
            } label: {
                Image(systemName: "heart")
                    .font(.stv(17, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
                    .frame(width: 38, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("直播点赞（内核暂不支持）")

            Button {
                DS.tick()
                sendComment()
            } label: {
                if sending {
                    ProgressView().tint(.black)
                        .frame(width: 58, height: 42)
                } else {
                    Text("发送")
                        .font(.stv(14, weight: .semibold))
                        .foregroundStyle(canSend ? .black : .white.opacity(0.5))
                        .frame(width: 58, height: 42)
                }
            }
            .background(canSend ? AnyShapeStyle(Color.white)
                                : AnyShapeStyle(Color.white.opacity(0.18)),
                        in: Capsule())
            .buttonStyle(.plain)
            .disabled(!canSend || sending)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func sendComment() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending else { return }
        sending = true
        Task {
            defer { sending = false }
            do {
                // 内核确认后才上屏并清空输入；失败保留草稿并讲清原因。
                let item = try await CoreModeClient.shared.sendLiveComment(
                    mode: mode, id: card.id, text: text)
                danmaku.appendOwn(item)
                draft = ""
                authStore.noteSuccess()
            } catch {
                if error.isStaleAccount { return }
                authStore.note(error: error)
                riskPrompt = DouyinRiskPrompt.from(error, actionName: "发送直播评论")
            }
        }
    }

    private func flash(_ text: String) {
        withAnimation(.easeOut(duration: 0.18)) { toast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            withAnimation(.easeIn(duration: 0.2)) { toast = nil }
        }
    }

    private func riskAlert(_ prompt: DouyinRiskPrompt) -> Alert {
        switch prompt.kind {
        case .verify:
            return Alert(
                title: Text(prompt.title), message: Text(prompt.message),
                primaryButton: .default(Text("去网页版抖音")) {
                    if let url = URL(string: "https://www.douyin.com/") {
                        UIApplication.shared.open(url)
                    }
                },
                secondaryButton: .cancel(Text("知道了"))
            )
        case .login:
            return Alert(
                title: Text(prompt.title), message: Text(prompt.message),
                primaryButton: .default(Text("去登录")) {
                    onClose()
                    onLogin()
                },
                secondaryButton: .cancel(Text("知道了"))
            )
        case .failed:
            return Alert(
                title: Text(prompt.title), message: Text(prompt.message),
                dismissButton: .default(Text("知道了"))
            )
        }
    }
}
