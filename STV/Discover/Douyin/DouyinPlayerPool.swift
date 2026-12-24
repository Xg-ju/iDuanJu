import AVFoundation
import SwiftUI

/// 全屏流播放器池：当前条 + 相邻条预创建 `AVPlayer`（预取 play 会话并缓冲），
/// 滑过去直接播；池外条目淘汰并释放内核会话。只做播/停/循环/进度/倍速/画质，
/// 不接 App 的多引擎播放器——竖滑流不需要那套。
@MainActor
final class DouyinPlayerPool: ObservableObject {
    struct Entry {
        var card: CoreMediaCard
        var session: CorePlaySession
        var player: AVPlayer?
        var quality: String
    }

    @Published private(set) var entries: [String: Entry] = [:]
    @Published private(set) var loadingIds: Set<String> = []
    @Published private(set) var failed: [String: String] = [:]
    /// 各条播放进度 0...1（进度条用）。
    @Published private(set) var progress: [String: Double] = [:]
    /// 当前条的播放秒数（弹幕对时用，只更新正在播的那条）。
    @Published private(set) var activeTime: Double = 0
    @Published private(set) var activeId: String?
    @Published var rate: Float = DouyinPrefs.playbackRate {
        didSet {
            DouyinPrefs.playbackRate = rate
            applyRate()
        }
    }
    /// 长按临时倍速（松手恢复 `rate`）。
    @Published var holdRate: Float? {
        didSet { applyRate() }
    }

    /// play 会话回来时回调（校准互动状态等）。
    var onSession: ((CoreMediaCard, CorePlaySession) -> Void)?
    /// 一条播完（循环前）回调（历史回写 finished）。
    var onFinished: ((CoreMediaCard) -> Void)?

    private var observers: [String: Any] = [:]
    private var loopObservers: [String: NSObjectProtocol] = [:]
    private var preparing: Set<String> = []
    private let mode: String

    init(mode: String) {
        self.mode = mode
    }

    func entry(_ id: String) -> Entry? { entries[id] }
    func isLoading(_ id: String) -> Bool { loadingIds.contains(id) && entries[id] == nil }
    func isPlaying(_ id: String) -> Bool {
        guard activeId == id, let player = entries[id]?.player else { return false }
        return player.rate > 0
    }

    /// 预取一条：拿 play 会话 + 建 player 并缓冲（不自动播，播由 `activate` 决定）。
    func prepare(card: CoreMediaCard, quality: String = "") {
        let id = card.id
        if let existing = entries[id], quality.isEmpty || existing.quality == quality { return }
        guard !preparing.contains(id) else { return }
        preparing.insert(id)
        loadingIds.insert(id)
        failed[id] = nil
        let resumeAt = entries[id]?.player?.currentTime().seconds ?? 0
        Task {
            defer {
                preparing.remove(id)
                loadingIds.remove(id)
            }
            do {
                let session = try await CoreModeClient.shared.play(
                    mode, id: id, episodeIndex: 0, routeID: "",
                    quality: quality, photos: true
                )
                attach(card: card, session: session, quality: quality, resumeAt: resumeAt)
                onSession?(card, session)
            } catch {
                if entries[id] == nil {
                    failed[id] = error.localizedDescription
                }
            }
        }
    }

    /// 切画质：同条重新取会话并续播到原位置。
    func switchQuality(card: CoreMediaCard, quality: String) {
        prepare(card: card, quality: quality)
    }

    /// 让某条成为当前播放条（其余全部暂停）。
    func activate(id: String) {
        activeId = id
        for (entryId, entry) in entries {
            if entryId == id {
                entry.player?.play()
                applyRate()
            } else {
                entry.player?.pause()
            }
        }
    }

    func pause(id: String) {
        entries[id]?.player?.pause()
    }

    func resume(id: String) {
        guard activeId == id else { return }
        entries[id]?.player?.play()
        applyRate()
    }

    func pauseAll() {
        for entry in entries.values { entry.player?.pause() }
    }

    func position(of id: String) -> (position: Double, duration: Double) {
        guard let entry = entries[id], let player = entry.player else { return (0, 0) }
        let duration = player.currentItem?.duration.seconds ?? Double(entry.session.durationSec ?? 0)
        return (player.currentTime().seconds, duration.isFinite ? duration : 0)
    }

    /// 淘汰池外条目：停播、拆观察者、释放内核会话。
    func prune(keeping ids: Set<String>) {
        for id in Array(entries.keys) where !ids.contains(id) {
            teardown(id: id)
        }
    }

    func teardownAll() {
        for id in Array(entries.keys) { teardown(id: id) }
        activeId = nil
        activeTime = 0
    }

    private func teardown(id: String) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        if let observer = observers.removeValue(forKey: id), let player = entry.player {
            player.removeTimeObserver(observer)
        }
        if let loop = loopObservers.removeValue(forKey: id) {
            NotificationCenter.default.removeObserver(loop)
        }
        entry.player?.pause()
        entry.player?.replaceCurrentItem(with: nil)
        progress[id] = nil
        if let sessionId = entry.session.sessionId, !sessionId.isEmpty {
            Task { await CoreModeClient.shared.closePlay(sessionId: sessionId) }
        }
    }

    private func attach(card: CoreMediaCard, session: CorePlaySession,
                        quality: String, resumeAt: Double) {
        let id = card.id
        let wasActive = activeId == id
        if entries[id] != nil { teardown(id: id) }

        var player: AVPlayer?
        if let text = session.streamUrl, !text.isEmpty, let url = Self.streamURL(text) {
            var options: [String: Any] = [:]
            if let headers = session.headers, !headers.isEmpty {
                options["AVURLAssetHTTPHeaderFieldsKey"] = headers
            }
            let asset = AVURLAsset(url: url, options: options)
            let item = AVPlayerItem(asset: asset)
            // 预缓冲：相邻条提前拉一段，滑过去不转圈。
            item.preferredForwardBufferDuration = 8
            let created = AVPlayer(playerItem: item)
            created.actionAtItemEnd = .none
            created.automaticallyWaitsToMinimizeStalling = true
            player = created

            if resumeAt > 1 {
                created.seek(to: CMTime(seconds: resumeAt, preferredTimescale: 600))
            }

            loopObservers[id] = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.onFinished?(card)
                    created.seek(to: .zero)
                    if self.activeId == id {
                        created.play()
                        self.applyRate()
                    }
                }
            }

            observers[id] = created.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
            ) { [weak self] time in
                Task { @MainActor [weak self] in
                    guard let self, self.entries[id] != nil else { return }
                    let total = item.duration.seconds
                    if total.isFinite, total > 0 {
                        self.progress[id] = max(0, min(1, time.seconds / total))
                    }
                    if self.activeId == id {
                        self.activeTime = time.seconds
                    }
                }
            }
        } else if (session.photos ?? []).isEmpty {
            failed[id] = "没有拿到播放地址（可能需要登录，或该内容暂不可播）"
        }

        entries[id] = Entry(card: card, session: session, player: player, quality: quality)
        if wasActive {
            player?.play()
            applyRate()
        }
    }

    private func applyRate() {
        guard let activeId, let player = entries[activeId]?.player, player.rate > 0 else { return }
        player.rate = holdRate ?? rate
    }

    static func streamURL(_ raw: String) -> URL? {
        if raw.hasPrefix("//") { return URL(string: "https:" + raw) }
        if raw.hasPrefix("http") { return URL(string: raw) }
        return nil
    }
}

// MARK: - 视频画面

final class DouyinPlayerHostView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

struct DouyinVideoSurface: UIViewRepresentable {
    let player: AVPlayer?
    let gravity: AVLayerVideoGravity

    func makeUIView(context: Context) -> DouyinPlayerHostView {
        let view = DouyinPlayerHostView()
        view.backgroundColor = .clear
        view.playerLayer.videoGravity = gravity
        return view
    }

    func updateUIView(_ uiView: DouyinPlayerHostView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        if uiView.playerLayer.videoGravity != gravity {
            uiView.playerLayer.videoGravity = gravity
        }
    }
}

// MARK: - 点播弹幕层

/// VOD 弹幕：按当前播放秒数把弹幕从右往左送过画面。只画窗口内的条目并限量，
/// 避免长视频几千条弹幕拖垮竖滑流。
struct DouyinDanmakuOverlay: View {
    let items: [CoreDanmakuItem]
    let time: Double

    private static let travel: Double = 7 // 一条弹幕穿屏秒数
    private static let lanes = 6

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                ForEach(visible, id: \.offset) { pair in
                    let item = pair.element
                    let elapsed = time - item.timeSec
                    let fraction = elapsed / Self.travel
                    Text(item.text)
                        .font(.stv(14, weight: .semibold))
                        .foregroundStyle(color(of: item))
                        .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
                        .lineLimit(1)
                        .fixedSize()
                        .offset(
                            x: geo.size.width * (1 - CGFloat(fraction)) - 40,
                            y: 64 + CGFloat(lane(of: pair.offset)) * 26
                        )
                }
            }
        }
        .allowsHitTesting(false)
        .clipped()
    }

    private var visible: [(offset: Int, element: CoreDanmakuItem)] {
        var out: [(offset: Int, element: CoreDanmakuItem)] = []
        for (index, item) in items.enumerated() {
            let elapsed = time - item.timeSec
            if elapsed >= 0, elapsed < Self.travel {
                out.append((index, item))
                if out.count >= 36 { break }
            }
        }
        return out
    }

    private func lane(of index: Int) -> Int { index % Self.lanes }

    private func color(of item: CoreDanmakuItem) -> Color {
        guard let raw = item.color, raw.hasPrefix("#"), raw.count == 7,
              let value = UInt32(raw.dropFirst(), radix: 16) else {
            return .white.opacity(0.92)
        }
        return Color(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        ).opacity(0.95)
    }
}
