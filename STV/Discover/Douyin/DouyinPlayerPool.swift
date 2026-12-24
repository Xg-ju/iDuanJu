import AVFoundation
import SwiftUI

/// 全屏流播放器池：当前条 + 相邻条预创建 `AVPlayer`（预取 play 会话并缓冲），
/// 滑过去直接播；池外条目淘汰并释放内核会话。只做播/停/循环/进度/倍速/画质，
/// 不接 App 的多引擎播放器——竖滑流不需要那套。
///
/// 1.0.60：播放时间不再经 `@Published` 驱动 SwiftUI（旧版 0.25s 一跳 =
/// 弹幕 4fps + 全树重绘）。弹幕层/进度条各自用 TimelineView 直接读
/// `player.currentTime()`，池只发布条目进出、加载/失败、用户暂停态这类低频状态。
@MainActor
final class DouyinPlayerPool: ObservableObject {
    struct Entry {
        var card: CoreMediaCard
        var session: CorePlaySession
        var player: AVPlayer?
        var quality: String
        /// 是否已建 player 拉流（false = 只取了会话的分级预取）。
        var buffered: Bool { player != nil || (session.photos ?? []).isEmpty == false }
    }

    /// 预取分级：当前/下一条全缓冲，再下一条只取会话不拉流，避免多路并发抢带宽。
    enum PrefetchLevel {
        case full
        case sessionOnly
    }

    @Published private(set) var entries: [String: Entry] = [:]
    @Published private(set) var loadingIds: Set<String> = []
    @Published private(set) var failed: [String: String] = [:]
    @Published private(set) var activeId: String?
    /// 用户单击暂停的那条（池统一持有）：同步播放/会话回来/分页追加都不得
    /// 把它偷偷恢复播放——旧版暂停态只在 Slide 的 @State 里，feed 一 sync
    /// 就 activate 续播，表现为「显示暂停按钮但没暂停」。
    @Published private(set) var userPausedId: String?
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

    private var loopObservers: [String: NSObjectProtocol] = [:]
    private var prepareTasks: [String: Task<Void, Never>] = [:]
    private var desiredLevel: [String: PrefetchLevel] = [:]
    private let mode: String

    init(mode: String) {
        self.mode = mode
    }

    func entry(_ id: String) -> Entry? { entries[id] }
    func player(_ id: String) -> AVPlayer? { entries[id]?.player }
    func isLoading(_ id: String) -> Bool { loadingIds.contains(id) && entries[id] == nil }
    func isPlaying(_ id: String) -> Bool {
        guard activeId == id, let player = entries[id]?.player else { return false }
        return player.rate > 0
    }
    func isUserPaused(_ id: String) -> Bool { userPausedId == id }

    /// 当前播放秒数（弹幕/进度层每帧直读，不经发布）。
    func currentTime(of id: String) -> Double {
        entries[id]?.player?.currentTime().seconds ?? 0
    }

    func duration(of id: String) -> Double {
        guard let entry = entries[id] else { return 0 }
        let total = entry.player?.currentItem?.duration.seconds ?? Double(entry.session.durationSec ?? 0)
        return total.isFinite ? total : 0
    }

    /// 拖动进度条 seek（容差放宽到 0.5s，竖滑流里够准且快）。
    func seek(id: String, fraction: Double) {
        guard let player = entries[id]?.player else { return }
        let total = duration(of: id)
        guard total > 0 else { return }
        let target = max(0, min(1, fraction)) * total
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: CMTime(seconds: 0.5, preferredTimescale: 600),
                    toleranceAfter: CMTime(seconds: 0.5, preferredTimescale: 600))
    }

    /// 预取一条：拿 play 会话；`full` 再建 player 并缓冲（不自动播，播由 `activate` 决定），
    /// `sessionOnly` 只存会话，升级到 full 时复用会话直接建 player，不重打接口。
    func prepare(card: CoreMediaCard, quality: String = "", level: PrefetchLevel = .full) {
        let id = card.id
        if level == .full { desiredLevel[id] = .full }
        if let existing = entries[id], quality.isEmpty || existing.quality == quality {
            if level == .full, existing.player == nil, (existing.session.photos ?? []).isEmpty,
               let stream = existing.session.streamUrl, !stream.isEmpty {
                attachPlayer(card: card, session: existing.session, quality: existing.quality, resumeAt: 0)
            }
            return
        }
        guard prepareTasks[id] == nil else { return }
        loadingIds.insert(id)
        failed[id] = nil
        let resumeAt = entries[id]?.player?.currentTime().seconds ?? 0
        prepareTasks[id] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.prepareTasks[id] = nil
                self.loadingIds.remove(id)
            }
            do {
                let session = try await CoreModeClient.shared.play(
                    self.mode, id: id, episodeIndex: 0, routeID: "",
                    quality: quality, photos: true
                )
                guard !Task.isCancelled else { return }
                let wantFull = level == .full || self.desiredLevel[id] == .full || self.activeId == id
                self.attach(card: card, session: session, quality: quality,
                            resumeAt: resumeAt, buildPlayer: wantFull)
                self.onSession?(card, session)
            } catch is CancellationError {
                // 池外淘汰取消的预取：静默，不写失败态。
            } catch {
                if !Task.isCancelled, self.entries[id] == nil {
                    self.failed[id] = error.localizedDescription
                }
            }
        }
    }

    /// 切画质：同条重新取会话并续播到原位置。
    func switchQuality(card: CoreMediaCard, quality: String) {
        prepare(card: card, quality: quality, level: .full)
    }

    /// 让某条成为当前播放条（其余全部暂停）。用户暂停过的条不自动续播。
    func activate(id: String) {
        if activeId != id { userPausedId = nil }
        activeId = id
        for (entryId, entry) in entries {
            if entryId == id {
                if userPausedId != id {
                    entry.player?.play()
                    applyRate()
                }
            } else {
                entry.player?.pause()
            }
        }
    }

    func pause(id: String) {
        entries[id]?.player?.pause()
    }

    /// 系统恢复（弹窗关闭/回前台/滑回当前条）：尊重用户暂停，不偷偷续播。
    func resume(id: String) {
        guard activeId == id, userPausedId != id else { return }
        entries[id]?.player?.play()
        applyRate()
    }

    /// 单击暂停/恢复：立即生效，返回切换后是否暂停。
    @discardableResult
    func toggleUserPause(id: String) -> Bool {
        if userPausedId == id {
            userPausedId = nil
            if activeId == id {
                entries[id]?.player?.play()
                applyRate()
            }
            return false
        }
        userPausedId = id
        entries[id]?.player?.pause()
        return true
    }

    /// 双击点赞等场景把暂停态恢复到指定值（单击先行响应、双击再纠正）。
    func setUserPaused(id: String, paused: Bool) {
        if paused {
            userPausedId = id
            entries[id]?.player?.pause()
        } else {
            if userPausedId == id { userPausedId = nil }
            if activeId == id {
                entries[id]?.player?.play()
                applyRate()
            }
        }
    }

    func pauseAll() {
        for entry in entries.values { entry.player?.pause() }
    }

    func position(of id: String) -> (position: Double, duration: Double) {
        (currentTime(of: id), duration(of: id))
    }

    /// 淘汰池外条目：取消在途预取、停播、拆观察者、释放内核会话。
    func prune(keeping ids: Set<String>) {
        for id in Array(prepareTasks.keys) where !ids.contains(id) {
            prepareTasks[id]?.cancel()
            prepareTasks[id] = nil
            loadingIds.remove(id)
            desiredLevel[id] = nil
        }
        for id in Array(entries.keys) where !ids.contains(id) {
            teardown(id: id)
            desiredLevel[id] = nil
        }
    }

    func teardownAll() {
        for id in Array(prepareTasks.keys) {
            prepareTasks[id]?.cancel()
            prepareTasks[id] = nil
        }
        loadingIds = []
        desiredLevel = [:]
        for id in Array(entries.keys) { teardown(id: id) }
        activeId = nil
        userPausedId = nil
    }

    private func teardown(id: String) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        if let loop = loopObservers.removeValue(forKey: id) {
            NotificationCenter.default.removeObserver(loop)
        }
        entry.player?.pause()
        entry.player?.replaceCurrentItem(with: nil)
        if userPausedId == id { userPausedId = nil }
        if let sessionId = entry.session.sessionId, !sessionId.isEmpty {
            Task { await CoreModeClient.shared.closePlay(sessionId: sessionId) }
        }
    }

    private func attach(card: CoreMediaCard, session: CorePlaySession,
                        quality: String, resumeAt: Double, buildPlayer: Bool) {
        let id = card.id
        if entries[id] != nil { teardown(id: id) }
        entries[id] = Entry(card: card, session: session, player: nil, quality: quality)
        if (session.streamUrl ?? "").isEmpty, (session.photos ?? []).isEmpty {
            failed[id] = "没有拿到播放地址（可能需要登录，或该内容暂不可播）"
            return
        }
        if buildPlayer {
            attachPlayer(card: card, session: session, quality: quality, resumeAt: resumeAt)
        }
    }

    private func attachPlayer(card: CoreMediaCard, session: CorePlaySession,
                              quality: String, resumeAt: Double) {
        let id = card.id
        guard let text = session.streamUrl, !text.isEmpty, let url = Self.streamURL(text) else { return }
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

        if resumeAt > 1 {
            created.seek(to: CMTime(seconds: resumeAt, preferredTimescale: 600))
        }

        if let loop = loopObservers.removeValue(forKey: id) {
            NotificationCenter.default.removeObserver(loop)
        }
        loopObservers[id] = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.onFinished?(card)
                created.seek(to: .zero)
                if self.activeId == id, self.userPausedId != id {
                    created.play()
                    self.applyRate()
                }
            }
        }

        entries[id] = Entry(card: card, session: session, player: created, quality: quality)
        if activeId == id, userPausedId != id {
            created.play()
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

/// 填充策略：横版/直播完整画面不裁切；竖版按裁切比例分档——
/// 裁掉 ≤24% 才铺满（9:16 在手机上），接近方形/3:4/iPad 竖屏一律完整显示。
enum DouyinVideoGravity {
    static func resolve(videoAspect: Double?, isVertical: Bool?, isLive: Bool,
                        containerSize: CGSize) -> AVLayerVideoGravity {
        let aspect = videoAspect ?? (isVertical == false ? 16.0 / 9.0 : 9.0 / 16.0)
        guard aspect > 0, containerSize.width > 1, containerSize.height > 1 else {
            return aspect >= 1 ? .resizeAspect : .resizeAspectFill
        }
        if aspect >= 0.95 { return .resizeAspect } // 横版/方形：完整
        if isLive, aspect >= 0.8 { return .resizeAspect } // 直播横/方：完整
        let containerAspect = Double(containerSize.width / containerSize.height)
        let ratio = containerAspect / aspect
        let crop = 1 - min(ratio, 1 / ratio)
        return crop <= 0.24 ? .resizeAspectFill : .resizeAspect
    }
}

// MARK: - 点播弹幕层（Canvas + TimelineView 60fps）

/// VOD 弹幕独立图层：TimelineView 以 60fps 驱动 Canvas，每帧直读播放器时间，
/// 不经 SwiftUI 状态发布；可见窗口二分定位，轨道在装载时按进入/追尾规则
/// 一次性分配防重叠，弹幕区顶部避开顶栏（topInset 由父级按真实布局传入）。
struct DouyinDanmakuOverlay: View {
    let items: [CoreDanmakuItem] // 已按 timeSec 升序
    let player: AVPlayer?
    /// 弹幕区起点（顶栏底 + 间距），由父级传入，避免飘进顶栏/主导航胶囊区。
    var topInset: CGFloat = 116
    /// 暂停时停表（保留当前帧），不空转 60fps。
    var paused: Bool = false

    private static let travel: Double = 7 // 一条滚动弹幕穿屏秒数
    private static let staticDuration: Double = 4 // 顶部/底部固定弹幕停留秒数
    private static let lanes = 6
    private static let laneHeight: CGFloat = 26
    private static let fontSize: CGFloat = 14

    private struct Prepared {
        var item: CoreDanmakuItem
        var lane: Int
        var textWidth: CGFloat
    }

    @State private var prepared: [Prepared] = []
    @State private var preparedKey = ""

    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: paused)) { _ in
                Canvas { context, size in
                    draw(in: &context, size: size)
                }
            }
            .onAppear { prepareIfNeeded(width: geo.size.width) }
            .onChange(of: geo.size.width) { width in prepareIfNeeded(width: width) }
            .onChange(of: items.count) { _ in prepareIfNeeded(width: geo.size.width, force: true) }
        }
        .allowsHitTesting(false)
        .clipped()
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        guard !prepared.isEmpty, size.width > 1 else { return }
        let time = player?.currentTime().seconds ?? 0
        guard time.isFinite else { return }
        // 二分定位可见窗口 [time - travel, time]，不全量扫描。
        let start = lowerBound(time - Self.travel)
        let end = upperBound(time)
        guard start < end else { return }
        var drawn = 0
        for index in start..<end {
            if drawn >= 72 { break }
            let entry = prepared[index]
            let item = entry.item
            let elapsed = time - item.timeSec
            let y = topInset + CGFloat(entry.lane) * Self.laneHeight
            if y > size.height - 120 { continue } // 不压底部信息区
            let x: CGFloat
            if item.mode == 4 || item.mode == 5 {
                guard elapsed < Self.staticDuration else { continue }
                x = max(8, (size.width - entry.textWidth) / 2)
            } else {
                let fraction = elapsed / Self.travel
                x = size.width - (size.width + entry.textWidth) * CGFloat(fraction)
                if x + entry.textWidth < 0 { continue }
            }
            let text = Text(item.text)
                .font(.stv(Self.fontSize, weight: .semibold))
                .foregroundColor(color(of: item))
            let resolved = context.resolve(text)
            // 阴影用偏移副本，避免每条 addFilter 的离屏合成。
            var shadowContext = context
            shadowContext.opacity = 0.55
            shadowContext.draw(context.resolve(
                Text(item.text).font(.stv(Self.fontSize, weight: .semibold))
                    .foregroundColor(.black)
            ), at: CGPoint(x: x + 1, y: y + 1), anchor: .topLeading)
            context.draw(resolved, at: CGPoint(x: x, y: y), anchor: .topLeading)
            drawn += 1
        }
    }

    private func lowerBound(_ value: Double) -> Int {
        var lo = 0, hi = prepared.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if prepared[mid].item.timeSec < value { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private func upperBound(_ value: Double) -> Int {
        var lo = 0, hi = prepared.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if prepared[mid].item.timeSec <= value { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// 轨道分配：同轨上一条的尾巴完全进屏、且新条不会在上一条离场前追尾，
    /// 才进该轨；六轨都忙就丢弃这条（宁缺毋叠）。
    private func prepareIfNeeded(width: CGFloat, force: Bool = false) {
        let bucket = Int(width / 40)
        let key = "\(items.count)|\(items.first?.timeSec ?? 0)|\(items.last?.timeSec ?? 0)|\(bucket)"
        guard force || key != preparedKey else { return }
        preparedKey = key
        let screenWidth = max(width, 320)
        var laneTail: [(entryTime: Double, exitTime: Double, speed: Double)] =
            Array(repeating: (-Double.infinity, -Double.infinity, 0), count: Self.lanes)
        var out: [Prepared] = []
        out.reserveCapacity(items.count)
        for item in items {
            let textWidth = Self.estimateWidth(item.text)
            if item.mode == 4 || item.mode == 5 {
                out.append(Prepared(item: item, lane: out.count % 3, textWidth: textWidth))
                continue
            }
            let speed = Double(screenWidth + textWidth) / Self.travel
            var chosen: Int?
            for lane in 0..<Self.lanes {
                let tail = laneTail[lane]
                // 上一条尾巴进屏时刻 = entryTime + textWidth/speed（entryTime 已含此量，见下）
                guard item.timeSec >= tail.entryTime else { continue }
                // 追尾检查：新条更快时，在上一条完全离场前不得贴上它的尾巴。
                if speed > tail.speed, tail.exitTime > item.timeSec {
                    let gapAtExit = Double(screenWidth) - speed * (tail.exitTime - item.timeSec)
                    if gapAtExit < 24 { continue }
                }
                chosen = lane
                break
            }
            guard let lane = chosen else { continue }
            laneTail[lane] = (
                entryTime: item.timeSec + Double(textWidth) / speed + 0.15,
                exitTime: item.timeSec + Self.travel,
                speed: speed
            )
            out.append(Prepared(item: item, lane: lane, textWidth: textWidth))
        }
        prepared = out
    }

    private static func estimateWidth(_ text: String) -> CGFloat {
        var width: CGFloat = 0
        for scalar in text.unicodeScalars {
            width += scalar.value > 0x2E7F ? fontSize : fontSize * 0.55
        }
        return width + 4
    }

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
