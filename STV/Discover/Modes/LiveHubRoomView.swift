import SwiftUI
import AVFoundation
import Combine

/// 直播间（L3 全屏页）：播放 + 弹幕 WS + 发评论 + 关注主播。
///
/// 内核语义（mode_live.go / live_comment.go）：
/// - play 返回本机代理流（FLV 已由内核转封装为 AVFoundation 能播的 HLS/fMP4），
///   `danmaku.wsEndpoint` 是相对路径，拼 token 后连 WS 收 DanmakuItem JSON。
/// - 发评论只有抖音房支持（虎牙/斗鱼/B站内核明确 unsupported），且要已登录抖音；
///   输入框对其他平台直接禁用并说明，不点了才报错。
/// - 关注走 interact follow（写内核关注列表），与首页频道同源。
/// - 未开播 play 会抛 room_offline：先用 detail 判断状态，未开播只展示信息+关注。
struct LiveHubRoomView: View {
    let card: CoreMediaCard
    var onClose: () -> Void

    @StateObject private var model = LiveHubRoomModel()
    @State private var commentDraft = ""
    @FocusState private var commentFocused: Bool

    private var isDouyinRoom: Bool { card.livePlatform == "douyin" }

    var body: some View {
        VStack(spacing: 0) {
            videoArea
            infoBar
            Divider().overlay(STVTheme.glassBorder)
            danmakuList
            commentBar
        }
        .background(Color.black.ignoresSafeArea())
        .task { await model.start(card: card) }
        .onDisappear { model.teardown() }
        .accessibilityIdentifier("screen.liveRoom")
    }

    // MARK: 视频区

    private var videoArea: some View {
        ZStack {
            Color.black
            if let player = model.player {
                LiveHubPlayerLayerView(player: player)
            } else {
                LiveAudioCover(url: model.detail?.card.cover ?? card.cover,
                               symbol: "antenna.radiowaves.left.and.right",
                               cornerRadius: 0)
                    .opacity(0.55)
            }

            // 弹幕叠加：最近几条压在画面左下（完整列表在下方聊天区）。
            if model.showOverlayDanmaku, model.player != nil {
                VStack(alignment: .leading, spacing: 4) {
                    Spacer()
                    ForEach(model.lines.suffix(5)) { line in
                        Text(line.text)
                            .font(.stv(13, weight: .medium))
                            .foregroundStyle(line.color)
                            .shadow(color: .black.opacity(0.8), radius: 2, y: 1)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
                .allowsHitTesting(false)
            }

            if model.loading {
                VStack(spacing: DS.Space.s10) {
                    DSSpinner(tint: .white)
                    Text("正在进直播间…")
                        .font(.stv(13))
                        .foregroundStyle(.white.opacity(0.85))
                }
            } else if let message = model.playError {
                VStack(spacing: DS.Space.s10) {
                    Image(systemName: model.isOffline ? "moon.zzz" : "exclamationmark.triangle")
                        .font(.stv(24, weight: .light))
                        .foregroundStyle(.white.opacity(0.8))
                    Text(message)
                        .font(.stv(14, weight: .medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                    Button {
                        Task { await model.retry() }
                    } label: {
                        Text(model.isOffline ? "刷新状态" : "重新连接")
                            .font(.stv(14, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 20)
                            .frame(height: 38)
                            .background(Color.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            // 顶栏：关闭 + 平台/状态 + 弹幕开关
            VStack {
                HStack(spacing: 8) {
                    Button {
                        DS.tick()
                        onClose()
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.stv(15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(Color.black.opacity(0.45), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("退出直播间")

                    if let label = card.livePlatformLabel {
                        Text(label)
                            .font(.stv(12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .background(Color.black.opacity(0.45), in: Capsule())
                    }
                    if model.isOnline {
                        HStack(spacing: 4) {
                            Circle().fill(Color.red).frame(width: 6, height: 6)
                            Text("直播中")
                                .font(.stv(12, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(Color.black.opacity(0.45), in: Capsule())
                    }
                    Spacer()
                    Button {
                        model.showOverlayDanmaku.toggle()
                        DS.tick()
                    } label: {
                        Image(systemName: model.showOverlayDanmaku ? "text.bubble.fill" : "text.bubble")
                            .font(.stv(15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(Color.black.opacity(0.45), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(model.showOverlayDanmaku ? "隐藏画面弹幕" : "显示画面弹幕")
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                Spacer()
            }
        }
        .aspectRatio(DS.Poster.wideAspect, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipped()
    }

    // MARK: 信息栏（标题/主播/关注/线路/清晰度）

    private var infoBar: some View {
        HStack(alignment: .center, spacing: DS.Space.s10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(model.session?.title ?? model.detail?.card.title ?? card.title ?? "直播间")
                    .font(.stv(15, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(infoSubtitle)
                    .font(.stv(12))
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)

            if let qualities = model.session?.qualities, qualities.count > 1 {
                Menu {
                    ForEach(qualities) { quality in
                        Button {
                            Task { await model.switchQuality(quality.id) }
                        } label: {
                            if quality.active == true {
                                Label(quality.label, systemImage: "checkmark")
                            } else {
                                Text(quality.label)
                            }
                        }
                    }
                } label: {
                    Text(model.session?.qualities?.first { $0.active == true }?.label ?? "清晰度")
                        .font(.stv(12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(Color.white.opacity(0.14), in: Capsule())
                }
            }
            if let routes = model.session?.routes, routes.count > 1 {
                Menu {
                    ForEach(routes) { route in
                        Button {
                            Task { await model.switchRoute(route.id) }
                        } label: {
                            if route.active == true {
                                Label(route.name ?? route.id, systemImage: "checkmark")
                            } else {
                                Text(route.name ?? route.id)
                            }
                        }
                    }
                } label: {
                    Text("线路")
                        .font(.stv(12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(Color.white.opacity(0.14), in: Capsule())
                }
            }

            Button {
                Task { await model.toggleFollow() }
            } label: {
                HStack(spacing: 5) {
                    if model.followBusy { DSSpinner(tint: model.followed ? .white : .black) }
                    Text(model.followed ? "已关注" : "关注")
                        .font(.stv(13, weight: .semibold))
                }
                .foregroundStyle(model.followed ? .white : .black)
                .padding(.horizontal, DS.Space.page)
                .frame(height: 34)
                .background(model.followed ? Color.white.opacity(0.18) : Color.white,
                            in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(model.followBusy)
        }
        .padding(.horizontal, DS.Space.page)
        .padding(.vertical, 10)
        .background(Color(white: 0.07))
    }

    private var infoSubtitle: String {
        var parts: [String] = []
        if let author = model.session?.author ?? model.detail?.card.author ?? card.author,
           !author.isEmpty {
            parts.append(author)
        }
        if let subtitle = model.session?.subtitle ?? model.detail?.card.subtitle ?? card.subtitle,
           !subtitle.isEmpty {
            parts.append(subtitle)
        }
        if let roomId = card.liveRoomId { parts.append("房间 \(roomId)") }
        return parts.joined(separator: " · ")
    }

    // MARK: 弹幕列表

    private var danmakuList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 7) {
                    if model.lines.isEmpty {
                        Text(model.danmakuStatusText)
                            .font(.stv(13))
                            .foregroundStyle(.white.opacity(0.5))
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, 28)
                    }
                    ForEach(model.lines) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            if let user = line.user, !user.isEmpty {
                                Text(user)
                                    .font(.stv(12, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.55))
                                    .lineLimit(1)
                            }
                            Text(line.text)
                                .font(.stv(13))
                                .foregroundStyle(line.isMine ? STVTheme.accent : .white.opacity(0.92))
                        }
                        .id(line.id)
                    }
                }
                .padding(.horizontal, DS.Space.page)
                .padding(.vertical, 10)
            }
            .scrollIndicators(.hidden)
            .onChange(of: model.lines.count) { _ in
                if let last = model.lines.last {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
        .background(Color(white: 0.04))
    }

    // MARK: 发评论

    private var commentBar: some View {
        VStack(spacing: 6) {
            if let message = model.commentError {
                Text(message)
                    .font(.stv(12))
                    .foregroundStyle(STVTheme.accentWarm)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 8) {
                TextField(isDouyinRoom ? "说点什么…" : "只有抖音直播间支持发评论",
                          text: $commentDraft)
                    .textInputAutocapitalization(.never)
                    .font(.stv(14))
                    .foregroundStyle(.white)
                    .submitLabel(.send)
                    .focused($commentFocused)
                    .disabled(!isDouyinRoom || model.commentBusy)
                    .onSubmit { sendComment() }
                    .padding(.horizontal, DS.Space.page)
                    .frame(height: 40)
                    .background(Color.white.opacity(0.10), in: Capsule())
                Button {
                    sendComment()
                } label: {
                    if model.commentBusy {
                        DSSpinner(tint: .white)
                            .frame(width: 40, height: 40)
                    } else {
                        Image(systemName: "paperplane.fill")
                            .font(.stv(15, weight: .semibold))
                            .foregroundStyle(canSend ? .black : .white.opacity(0.4))
                            .frame(width: 40, height: 40)
                            .background(canSend ? Color.white : Color.white.opacity(0.12),
                                        in: Circle())
                    }
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .accessibilityLabel("发送评论")
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(Color(white: 0.07))
    }

    private var canSend: Bool {
        isDouyinRoom && !model.commentBusy
            && !commentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func sendComment() {
        let text = commentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend else { return }
        commentDraft = ""
        Task { await model.sendComment(text) }
    }
}

// MARK: - 模型

struct LiveHubDanmakuLine: Identifiable, Equatable {
    let id = UUID()
    var user: String?
    var text: String
    var colorHex: String?
    var isMine = false

    var color: Color {
        guard let colorHex, colorHex.hasPrefix("#"), colorHex.count == 7,
              let value = UInt32(colorHex.dropFirst(), radix: 16) else { return .white }
        return Color(red: Double((value >> 16) & 0xFF) / 255,
                     green: Double((value >> 8) & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255)
    }
}

@MainActor
final class LiveHubRoomModel: ObservableObject {
    @Published private(set) var detail: LiveAudioDetail?
    @Published private(set) var session: LiveAudioPlaySession?
    @Published private(set) var player: AVPlayer?
    @Published private(set) var loading = false
    @Published private(set) var playError: String?
    @Published private(set) var isOffline = false
    @Published private(set) var isOnline = false
    @Published private(set) var followed = false
    @Published private(set) var followBusy = false
    @Published private(set) var lines: [LiveHubDanmakuLine] = []
    @Published private(set) var danmakuConnected = false
    @Published private(set) var commentBusy = false
    @Published private(set) var commentError: String?
    @Published var showOverlayDanmaku = true

    private var card: CoreMediaCard?
    private var quality = ""
    private var routeId = ""
    private var wsTask: URLSessionWebSocketTask?
    private var wsGeneration = 0
    private var itemStatusCancellable: AnyCancellable?
    private var ownerCancellable: AnyCancellable?
    private var tornDown = false

    var danmakuStatusText: String {
        if isOffline { return "主播未开播，开播后弹幕会出现在这里" }
        return danmakuConnected ? "弹幕已连接，等第一条…" : "弹幕连接中…"
    }

    func start(card: CoreMediaCard) async {
        guard self.card == nil else { return }
        self.card = card
        isOnline = card.isRoomOnline
        await load()
    }

    func retry() async {
        await load()
    }

    private func load() async {
        guard let card else { return }
        loading = true
        playError = nil
        // detail 先行：拿到关注态与真实开播状态，未开播就不调 play 挨 room_offline。
        if let fetched = try? await CoreModeClient.shared.liveAudioDetail("live", id: card.id) {
            detail = fetched
            followed = fetched.followed ?? followed
            isOnline = fetched.card.isRoomOnline
        }
        if !isOnline {
            isOffline = true
            loading = false
            playError = "主播还没开播"
            return
        }
        isOffline = false
        await play()
        loading = false
    }

    private func play() async {
        guard let card else { return }
        do {
            var extra: [String: Any] = [:]
            if let rawCover = card.extra?["rawCover"]?.stringValue {
                extra["rawCover"] = rawCover
            }
            let fetched = try await CoreModeClient.shared.liveAudioPlay(
                "live", id: card.id, routeId: routeId, quality: quality, extra: extra)
            if let oldSessionId = session?.sessionId, oldSessionId != fetched.sessionId {
                await CoreModeClient.shared.closePlay(sessionId: oldSessionId)
            }
            session = fetched
            if let actions = fetched.actions, let value = actions.followed {
                followed = value
            }
            guard let streamUrl = fetched.streamUrl, let url = URL(string: streamUrl) else {
                throw ProviderError.upstream("没有拿到直播流地址")
            }
            startPlayer(url: url, headers: fetched.headers ?? [:])
            playError = nil
            isOnline = true
            if let endpoint = fetched.danmaku?.wsEndpoint, fetched.danmaku?.supported == true {
                connectDanmaku(endpointPath: endpoint)
            }
        } catch {
            if error.isStaleAccount { return }
            let apiError = error as? CoreAPIError
            if apiError?.code == "room_offline" {
                isOffline = true
                isOnline = false
                playError = "主播还没开播"
            } else {
                playError = liveAudioErrorText(error)
            }
        }
    }

    private func startPlayer(url: URL, headers: [String: String]) {
        AppAudioArbiter.shared.claim(.video)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)

        let asset: AVURLAsset
        if headers.isEmpty {
            asset = AVURLAsset(url: url)
        } else {
            asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        }
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 2
        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.automaticallyWaitsToMinimizeStalling = true
        player = newPlayer
        newPlayer.play()

        // 音乐等其他音源抢占时暂停直播（videoHooks 单槽位归播放协调器，这里自己听 owner）。
        ownerCancellable = AppAudioArbiter.shared.$activeOwner
            .receive(on: DispatchQueue.main)
            .sink { [weak self] owner in
                guard let self, !self.tornDown, owner != .video, owner != .none,
                      self.player != nil else { return }
                self.player?.pause()
                self.playError = "播放已被其他音频打断，点重新连接恢复"
            }
        itemStatusCancellable = item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self, status == .failed, !self.tornDown else { return }
                // 直播流地址会过期/断线：不自动无限重连，给手动重新连接（重新 play 拿新地址）。
                self.playError = "直播流中断了，点重新连接试试"
            }
    }

    func switchQuality(_ qualityId: String) async {
        quality = qualityId
        loading = true
        await play()
        loading = false
    }

    func switchRoute(_ route: String) async {
        routeId = route
        loading = true
        await play()
        loading = false
    }

    // MARK: 关注 / 评论

    func toggleFollow() async {
        guard let card, !followBusy else { return }
        followBusy = true
        do {
            let actions = try await CoreModeClient.shared.interact(
                mode: "live", id: card.id, authorId: "",
                action: "follow", on: !followed)
            followed = actions.followed ?? !followed
        } catch {
            if !error.isStaleAccount { commentError = liveAudioErrorText(error) }
        }
        followBusy = false
    }

    func sendComment(_ text: String) async {
        guard let card, !commentBusy else { return }
        commentBusy = true
        commentError = nil
        do {
            let item = try await CoreModeClient.shared.sendLiveComment(
                source: "live", id: card.id, text: text)
            append(LiveHubDanmakuLine(user: item.user, text: item.text,
                                      colorHex: item.color, isMine: true))
        } catch {
            // need_login / companion 等内核文案原样展示（如「登录抖音后才能…」）。
            if !error.isStaleAccount { commentError = liveAudioErrorText(error) }
        }
        commentBusy = false
    }

    // MARK: 弹幕 WS

    private func connectDanmaku(endpointPath: String) {
        wsGeneration += 1
        let generation = wsGeneration
        wsTask?.cancel(with: .goingAway, reason: nil)
        Task {
            var attempt = 0
            while !tornDown, generation == wsGeneration, attempt < 4 {
                do {
                    let url = try await CoreModeClient.shared.liveDanmakuWebSocketURL(
                        endpointPath: endpointPath)
                    let task = URLSession.shared.webSocketTask(with: url)
                    wsTask = task
                    task.resume()
                    danmakuConnected = true
                    while !tornDown, generation == wsGeneration {
                        let message = try await task.receive()
                        switch message {
                        case .string(let text):
                            ingest(text)
                        case .data(let data):
                            ingest(String(decoding: data, as: UTF8.self))
                        @unknown default:
                            break
                        }
                    }
                    return
                } catch {
                    danmakuConnected = false
                    attempt += 1
                    if tornDown || generation != wsGeneration { return }
                    try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_500_000_000)
                }
            }
            danmakuConnected = false
        }
    }

    private func ingest(_ text: String) {
        guard let data = text.data(using: .utf8),
              let item = try? JSONDecoder().decode(CoreDanmakuItem.self, from: data),
              !item.text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        append(LiveHubDanmakuLine(user: item.user, text: item.text, colorHex: item.color))
    }

    private func append(_ line: LiveHubDanmakuLine) {
        lines.append(line)
        if lines.count > 200 {
            lines.removeFirst(lines.count - 200)
        }
    }

    func teardown() {
        guard !tornDown else { return }
        tornDown = true
        wsGeneration += 1
        wsTask?.cancel(with: .goingAway, reason: nil)
        wsTask = nil
        itemStatusCancellable?.cancel()
        ownerCancellable?.cancel()
        player?.pause()
        player = nil
        if let sessionId = session?.sessionId {
            Task { await CoreModeClient.shared.closePlay(sessionId: sessionId) }
        }
        AppAudioArbiter.shared.release(.video)
    }
}

/// AVPlayerLayer 宿主（与抖音流同款做法，不用 VideoPlayer 以免自带控件抢手势）。
private struct LiveHubPlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> LiveHubPlayerUIView {
        let view = LiveHubPlayerUIView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ uiView: LiveHubPlayerUIView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }
}

private final class LiveHubPlayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
