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
    /// 父级可见性门控：切平台/开遮挡页/进后台 pauseAll 后置 false，
    /// 在途会话回来 attach 时不许自动出声（串声）；activate 置 true。
    private var playbackAllowed = true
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
        // 未 ready 时 seconds 是 NaN(indefinite)，下游 Int(秒/360) 会 trap。
        let seconds = entries[id]?.player?.currentTime().seconds ?? 0
        return seconds.isFinite ? seconds : 0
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
    /// 默认画质：内核认 `最高画质`（VOD 取最细一档、直播取原画档）。
    /// 旧版传空走内核「智能」档，竖屏大屏上明显糊；手动选过档的条目
    /// quality 非空时以手动为准，空 quality 的预取不覆盖手动档。
    static let bestQuality = "最高画质"

    func prepare(card: CoreMediaCard, quality: String = "", level: PrefetchLevel = .full) {
        let id = card.id
        if level == .full { desiredLevel[id] = .full }
        let effectiveQuality = quality.isEmpty
            ? (entries[id]?.quality ?? Self.bestQuality) : quality
        if let existing = entries[id], existing.quality == effectiveQuality {
            // 图文帖同样要升级建 player 播音频（旧版把图文排除在外，
            // sessionOnly 预取过的图文滑到当前条也没有声音）。
            if level == .full, existing.player == nil,
               Self.playableSource(existing.session) != nil {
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
                    quality: effectiveQuality, photos: true
                )
                guard !Task.isCancelled else { return }
                let wantFull = level == .full || self.desiredLevel[id] == .full || self.activeId == id
                self.attach(card: card, session: session, quality: effectiveQuality,
                            resumeAt: resumeAt, buildPlayer: wantFull)
                self.onSession?(card, session)
            } catch is CancellationError {
                // 池外淘汰取消的预取：静默，不写失败态。
            } catch let error where error.isStaleAccount {
                // 切账号前预取的旧账号会话：静默丢弃，不写失败态、不进池。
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
        playbackAllowed = true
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
        guard playbackAllowed, activeId == id, userPausedId != id else { return }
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
        playbackAllowed = false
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
        guard let text = Self.playableSource(session), let url = Self.streamURL(text) else {
            // 地址不可播也要显形失败，不无声卡在封面。
            failed[id] = "播放地址不可用，请重试或切换画质"
            return
        }
        var options: [String: Any] = [:]
        if let headers = session.headers, !headers.isEmpty {
            options["AVURLAssetHTTPHeaderFieldsKey"] = headers
        }
        let asset = AVURLAsset(url: url, options: options)
        let item = AVPlayerItem(asset: asset)
        // 预缓冲：相邻条提前拉一段，滑过去不转圈。最高画质码率更高，
        // 缓冲段给足 12s，避免高清档反复降速等数据。
        item.preferredForwardBufferDuration = 12
        // 不给 HLS 自适应封顶：峰值码率/分辨率上限都放开，糊只会来自源本身。
        item.preferredPeakBitRate = 0
        item.preferredMaximumResolution = CGSize(width: 7680, height: 4320)
        let created = AVPlayer(playerItem: item)
        // 抖音流不做投屏（无投屏按钮）：关外部播放，避免系统路由把声音送走。
        created.allowsExternalPlayback = false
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
                if self.playbackAllowed, self.activeId == id, self.userPausedId != id {
                    created.play()
                    self.applyRate()
                }
            }
        }

        entries[id] = Entry(card: card, session: session, player: created, quality: quality)
        if playbackAllowed, activeId == id, userPausedId != id {
            created.play()
            applyRate()
        }
    }

    private func applyRate() {
        guard let activeId, let player = entries[activeId]?.player, player.rate > 0 else { return }
        player.rate = holdRate ?? rate
    }

    /// 可播源：视频走 streamUrl；图文帖音乐可能只在 audioUrl（streamUrl 为空），
    /// 回退到它建纯音频 player。非图文不回退，避免把分离音轨当视频播成黑屏。
    static func playableSource(_ session: CorePlaySession) -> String? {
        if let stream = session.streamUrl, !stream.isEmpty { return stream }
        if !(session.photos ?? []).isEmpty,
           let audio = session.audioUrl, !audio.isEmpty { return audio }
        return nil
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
        if isLive { return .resizeAspect } // 直播一律完整显示：横版直播 aspect 常缺失/误标竖版，fill 会裁成特写
        if aspect >= 0.95 { return .resizeAspect } // 横版/方形：完整
        let containerAspect = Double(containerSize.width / containerSize.height)
        let ratio = containerAspect / aspect
        let crop = 1 - min(ratio, 1 / ratio)
        return crop <= 0.24 ? .resizeAspectFill : .resizeAspect
    }
}

// MARK: - 点播弹幕层（Canvas + CADisplayLink 60fps）

/// VOD 弹幕独立图层：CADisplayLink 以 60fps 驱动 Canvas，每帧直读播放器时间，
/// 不经 SwiftUI 状态发布；可见窗口二分定位，轨道在装载时按进入/追尾规则
/// 一次性分配防重叠，弹幕区顶部避开顶栏（topInset 由父级按真实布局传入）。
struct DouyinDanmakuOverlay: View {
    let items: [CoreDanmakuItem] // 已按 timeSec 升序
    let player: AVPlayer?
    /// 弹幕区起点（顶栏底 + 间距），由父级传入，避免飘进顶栏/主导航胶囊区。
    var topInset: CGFloat = 116
    /// 暂停时停表（保留当前帧），不空转 60fps。
    var paused: Bool = false
    /// 作品标识：换条即重置轨道分配，避免上一条的 lane 状态串过来。
    var identity: String = ""

    private static let travel: Double = 7 // 一条滚动弹幕穿屏秒数
    private static let staticDuration: Double = 4 // 顶部/底部固定弹幕停留秒数
    private static let lanes = 6
    private static let staticLanes = 3 // 顶部/底部固定弹幕各 3 轨
    private static let laneHeight: CGFloat = 26
    private static let fontSize: CGFloat = 14

    private struct Prepared {
        var item: CoreDanmakuItem
        var lane: Int
        var textWidth: CGFloat
    }

    private struct LaneTail {
        var entryTime: Double = -Double.infinity // 尾巴完全进屏时刻
        var exitTime: Double = -Double.infinity // 完全离场时刻
        var speed: Double = 0
    }

    /// CADisplayLink 帧计数：弹幕时钟不走 TimelineView(.animation)——
    /// 它在分页 ScrollView / sheet 呈现后有停表不恢复的实测问题
    /// （弹幕整屏卡死不动、视频却在播）。DisplayLink 直驱重绘，
    /// 每帧直读 player.currentTime()，暂停时停表不空转。
    @State private var frameTick = 0
    @State private var prepared: [Prepared] = []
    /// 已做过轨道分配的源条数：新 segment 追加时只处理增量，不全量重扫。
    @State private var preparedSourceCount = 0
    @State private var preparedIdentity: String?
    @State private var preparedWidthBucket = -1
    @State private var scrollLaneTails: [LaneTail] = []
    /// 固定弹幕各轨释放时刻（顶部 mode5 / 底部 mode4 分开记）。
    @State private var staticLaneFreeAt: [Int: [Double]] = [:]

    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                _ = frameTick // 帧计数变化即重绘，时间仍直读播放器
                draw(in: &context, size: size)
            }
            .background(DouyinFrameTicker(paused: paused) { frameTick += 1 })
            .onAppear { prepareIfNeeded(width: geo.size.width) }
            .onChange(of: geo.size.width) { width in prepareIfNeeded(width: width) }
            .onChange(of: items.count) { _ in prepareIfNeeded(width: geo.size.width) }
            .onChange(of: identity) { _ in prepareIfNeeded(width: geo.size.width) }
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
        var scanned = 0
        for index in start..<end {
            if drawn >= 72 || scanned >= 240 { break }
            scanned += 1
            let entry = prepared[index]
            let item = entry.item
            let elapsed = time - item.timeSec
            let x: CGFloat
            let y: CGFloat
            if item.mode == 4 || item.mode == 5 {
                guard elapsed < Self.staticDuration else { continue }
                x = max(8, (size.width - entry.textWidth) / 2)
                // 顶部固定贴弹幕区顶，底部固定贴信息区上方，两组轨互不重叠。
                y = item.mode == 5
                    ? topInset + CGFloat(entry.lane) * Self.laneHeight
                    : size.height - 170 - CGFloat(entry.lane + 1) * Self.laneHeight
            } else {
                y = topInset + CGFloat(entry.lane) * Self.laneHeight
                if y > size.height - 120 { continue } // 不压底部信息区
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

    /// 轨道分配（增量）：新 segment 追加时只处理新增条目，lane 状态跨段延续，
    /// 不全量重扫；换作品/宽度档变化/源条数回退/新条时间倒插时才整表重排。
    /// 滚动轨：同轨上一条尾巴完全进屏、且新条不会在上一条离场前追尾才进轨；
    /// 固定轨（顶/底各 3 轨）：同轨上一条停留结束才进轨。轨都忙就丢弃（宁缺毋叠）。
    private func prepareIfNeeded(width: CGFloat) {
        let bucket = Int(width / 40)
        let timeReversed = preparedSourceCount > 0 && items.count > preparedSourceCount
            && items[preparedSourceCount].timeSec < (prepared.last?.item.timeSec ?? -Double.infinity)
        if preparedIdentity != identity || preparedWidthBucket != bucket
            || items.count < preparedSourceCount || timeReversed {
            prepared = []
            preparedSourceCount = 0
            preparedIdentity = identity
            preparedWidthBucket = bucket
            scrollLaneTails = Array(repeating: LaneTail(), count: Self.lanes)
            staticLaneFreeAt = [:]
        }
        guard items.count > preparedSourceCount else { return }
        if scrollLaneTails.count != Self.lanes {
            scrollLaneTails = Array(repeating: LaneTail(), count: Self.lanes)
        }
        let screenWidth = max(width, 320)
        var laneTail = scrollLaneTails
        var staticFree = staticLaneFreeAt
        var out: [Prepared] = []
        out.reserveCapacity(items.count - preparedSourceCount)
        for item in items[preparedSourceCount...] {
            let textWidth = Self.estimateWidth(item.text)
            if item.mode == 4 || item.mode == 5 {
                let mode = item.mode ?? 5
                var freeAt = staticFree[mode]
                    ?? Array(repeating: -Double.infinity, count: Self.staticLanes)
                guard let lane = freeAt.firstIndex(where: { item.timeSec >= $0 }) else {
                    staticFree[mode] = freeAt
                    continue // 同组三轨都还在停留，丢弃防重叠
                }
                freeAt[lane] = item.timeSec + Self.staticDuration + 0.1
                staticFree[mode] = freeAt
                out.append(Prepared(item: item, lane: lane, textWidth: textWidth))
                continue
            }
            let speed = Double(screenWidth + textWidth) / Self.travel
            var chosen: Int?
            for lane in 0..<Self.lanes {
                let tail = laneTail[lane]
                // 上一条尾巴完全进屏后新条才能进（entryTime 已含尾巴进屏时刻+间隔）。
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
            laneTail[lane] = LaneTail(
                entryTime: item.timeSec + Double(textWidth) / speed + 0.15,
                exitTime: item.timeSec + Self.travel,
                speed: speed
            )
            out.append(Prepared(item: item, lane: lane, textWidth: textWidth))
        }
        scrollLaneTails = laneTail
        staticLaneFreeAt = staticFree
        prepared += out
        preparedSourceCount = items.count
    }

    /// 文本宽估算宁可高估：低估会让同轨间隔算小、实际渲染追尾重叠。
    private static func estimateWidth(_ text: String) -> CGFloat {
        var width: CGFloat = 0
        for scalar in text.unicodeScalars {
            width += scalar.value > 0x2E7F ? fontSize * 1.05 : fontSize * 0.62
        }
        return width + 12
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


/// 60fps 帧时钟（CADisplayLink）：只负责叫醒弹幕层重绘，不持有播放状态。
/// `paused` 时停表；视图拆除时 invalidate，不泄漏、不后台空转。
private struct DouyinFrameTicker: UIViewRepresentable {
    var paused: Bool
    var onTick: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onTick: onTick) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        context.coordinator.start(paused: paused)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onTick = onTick
        context.coordinator.setPaused(paused)
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator: NSObject {
        var onTick: () -> Void
        private var link: CADisplayLink?

        init(onTick: @escaping () -> Void) { self.onTick = onTick }

        func start(paused: Bool) {
            guard link == nil else { setPaused(paused); return }
            let displayLink = CADisplayLink(target: self, selector: #selector(step))
            displayLink.preferredFramesPerSecond = 60
            displayLink.isPaused = paused
            displayLink.add(to: .main, forMode: .common)
            link = displayLink
        }

        func setPaused(_ paused: Bool) { link?.isPaused = paused }

        func stop() {
            link?.invalidate()
            link = nil
        }

        @objc private func step() { onTick() }
    }
}
