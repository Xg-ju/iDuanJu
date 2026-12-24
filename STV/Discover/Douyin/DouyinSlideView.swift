import AVFoundation
import SwiftUI

/// 全屏流的一屏：视频/图文 + 右侧裸排操作栏 + 底部作者文案。
/// 互动全部走 `DouyinInteractionStore` 的真接口（乐观更新+回滚），
/// 转发对标 MyDouyin：点开「分享给朋友」面板（好友/群聊点按即发 +
/// 复制链接/系统分享），见 `DouyinShareSheet`。
/// 操作栏/信息区只依赖卡片数据即时渲染，不等 play 会话回来才出现。
struct DouyinSlideView: View {
    let card: CoreMediaCard
    let mode: String
    /// 是否当前播放条（已含 tab 活跃/弹窗等外层条件）。
    let active: Bool
    /// 底部真实安全区（主导航 Dock/指示条高度），由父级按 safeArea 传入，不写死。
    let bottomInset: CGFloat
    /// 弹幕区起点（顶栏底），避开顶栏与 iPad 顶部主导航胶囊。
    var topInset: CGFloat = 116
    @ObservedObject var store: DouyinInteractionStore
    @ObservedObject var pool: DouyinPlayerPool
    @ObservedObject private var danmakuPrefs = DouyinDanmakuPrefs.shared
    var onOpenComments: () -> Void
    var onOpenAuthor: () -> Void
    var onOpenLive: () -> Void = {}
    var onSearch: (String) -> Void
    var onDislike: () -> Void
    var onToast: (String) -> Void
    var onLogin: () -> Void = {}
    /// 图文页码上报父级：横滑切分类时父级据此判断是否在图文边缘。
    var onPhotoIndexChange: (Int, Int) -> Void = { _, _ in }

    @State private var heartPop = false
    @State private var photoIndex = 0
    @State private var danmakuItems: [CoreDanmakuItem] = []
    @State private var danmakuLoadedFor: String?
    /// 下一个待拉的弹幕 segment（内核 6 分钟一段）与是否已拉完。
    @State private var danmakuNextSegment = 0
    @State private var danmakuExhausted = false
    @State private var scrubFraction: Double?
    @State private var showShareSheet = false
    @State private var showDownloads = false
    @State private var downloadBusy = false
    // 单击立即暂停、双击点赞纠正用的序列状态。
    @State private var lastTapAt: Date?
    @State private var pausedBeforeTapSequence = false
    @State private var tapSequenceActive = false
    @State private var ignoreSingleUntil: Date?

    private var entry: DouyinPlayerPool.Entry? { pool.entry(card.id) }
    private var session: CorePlaySession? { entry?.session }
    private var state: DouyinInteractionState { store.state(for: card) }
    private var photos: [CoreSessionPhoto] { session?.photos ?? [] }
    private var isPhotos: Bool { card.isPhotosPost || !photos.isEmpty }
    private var isLive: Bool { card.isLiveCard || session?.isLive == true }
    private var userPaused: Bool { pool.isUserPaused(card.id) }

    private var authorText: String {
        let name = (session?.author ?? card.author ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "抖音创作者" : name
    }

    private var titleText: String {
        let text = (card.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "无标题" : text
    }

    var body: some View {
        ZStack {
            Color.black
            coverPlaceholder
            mediaLayer
            topFade
            bottomFade
            if active, danmakuPrefs.enabled, !danmakuItems.isEmpty, !isLive, !isPhotos {
                DouyinDanmakuOverlay(
                    items: danmakuItems,
                    player: entry?.player,
                    topInset: topInset + 8,
                    paused: userPaused,
                    identity: card.id
                )
            }
            if !isPhotos {
                tapLayer
            }
            progressBar
            centerState
            if pool.holdRate != nil, active {
                Text("2x 倍速中")
                    .font(.stv(12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.5), in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, topInset + 8)
                    .allowsHitTesting(false)
            }
            interactionRail
            infoBlock
            bottomLeadingControls
            if heartPop {
                Image(systemName: "heart.fill")
                    .font(.stv(92, weight: .bold))
                    .foregroundStyle(.white.opacity(0.92))
                    .shadow(color: .black.opacity(0.28), radius: 18, y: 8)
                    .transition(.scale(scale: 0.55).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .clipped()
        .onChange(of: active) { isActive in
            if isActive {
                reportPhotoIndex()
                pool.resume(id: card.id)
            } else {
                pool.holdRate = nil
                scrubFraction = nil
            }
        }
        .task(id: danmakuTaskKey) {
            await loadDanmakuIfNeeded()
        }
        .task(id: photoCarouselKey) {
            await advancePhotoCarousel()
        }
        .onChange(of: card.id) { _ in
            photoIndex = 0
        }
        .onOpenURL { url in
            handleTitleLink(url)
        }
        .sheet(isPresented: $showDownloads) {
            CoreDownloadsSheet()
        }
        .sheet(isPresented: $showShareSheet) {
            DouyinShareSheet(card: card, shareURL: shareURL,
                             shareText: "\(titleText) @\(authorText)",
                             onLogin: onLogin, onToast: onToast)
        }
        .onChange(of: photoIndex) { _ in reportPhotoIndex() }
        .onChange(of: photos.count) { _ in reportPhotoIndex() }
        .onAppear { reportPhotoIndex() }
    }

    private func reportPhotoIndex() {
        guard active else { return }
        onPhotoIndexChange(photoIndex, photos.count)
    }

    // MARK: 媒体层

    @Environment(\.layoutMetrics) private var layout

    private var containerSize: CGSize { CGSize(width: layout.width, height: layout.height) }

    private var videoGravity: AVLayerVideoGravity {
        DouyinVideoGravity.resolve(
            videoAspect: videoAspect,
            isVertical: session?.isVertical ?? card.isVertical,
            isLive: isLive,
            containerSize: containerSize
        )
    }

    @ViewBuilder
    private var mediaLayer: some View {
        if isPhotos, !photos.isEmpty {
            photosPager
        } else if let player = entry?.player {
            DouyinVideoSurface(player: player, gravity: videoGravity)
                .offset(y: fitBias)
                .allowsHitTesting(false)
        }
    }

    /// 完整画面（fit）时视觉重心略偏上（上留边 42%），上下模糊填充；铺满时不偏移。
    private var fitBias: CGFloat {
        guard entry?.player != nil, videoGravity == .resizeAspect else { return 0 }
        let container = containerSize
        guard container.height > container.width, container.width > 1 else { return 0 }
        guard let aspect = videoAspect, aspect > 0 else { return 0 }
        let screenAspect = Double(container.width / container.height)
        let fittedHeight = aspect > screenAspect ? Double(container.width) / aspect : Double(container.height)
        let slack = Double(container.height) - fittedHeight
        guard slack > 2 else { return 0 }
        return CGFloat(slack * (0.42 - 0.5))
    }

    private var videoAspect: Double? {
        if let ratio = session?.aspectRatio, ratio > 0 { return ratio }
        guard let raw = card.aspect?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        if raw.contains(":") {
            let parts = raw.split(separator: ":").compactMap { Double($0) }
            guard parts.count == 2, parts[0] > 0, parts[1] > 0 else { return nil }
            return parts[0] / parts[1]
        }
        return Double(raw)
    }

    /// 图文帖横滑：整屏图片完整显示（fit 不裁）+ 页码点在底部信息上方；
    /// 图片走共享缓存并带会话 headers（旧版 AsyncImage 无 headers/无缓存，常白屏）。
    private var photosPager: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $photoIndex) {
                ForEach(Array(photos.enumerated()), id: \.offset) { pair in
                    DouyinRemoteImage(
                        rawURL: pair.element.url,
                        headers: session?.headers ?? [:],
                        contentMode: .fit,
                        maxPixelSize: 1600
                    ) {
                        VStack(spacing: 8) {
                            ProgressView().tint(.white)
                            Text("图片加载中")
                                .font(.stv(12, weight: .medium))
                                .foregroundStyle(.white.opacity(0.7))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    // 单击立即暂停/恢复音频+轮播，双击点赞：与视频同一套
                    // 「单击先行、双击纠正」序列（handleSingle/DoubleTap），
                    // simultaneous 不挡 TabView 横滑翻页，滑动时 tap 自行失败。
                    .simultaneousGesture(TapGesture(count: 1).onEnded { handleSingleTap() })
                    .simultaneousGesture(TapGesture(count: 2).onEnded { handleDoubleTap() })
                    .tag(pair.offset)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            if photos.count > 1 {
                HStack(spacing: 5) {
                    ForEach(photos.indices, id: \.self) { index in
                        Capsule()
                            .fill(.white.opacity(index == photoIndex ? 0.95 : 0.35))
                            .frame(width: index == photoIndex ? 14 : 5, height: 5)
                    }
                }
                // 页码点抬到信息区（作者/标题/音乐）上方，不与底部文案重叠。
                .padding(.bottom, bottomContentInset + 102)
                .allowsHitTesting(false)
            }
        }
        // 页码徽章走 overlay 内边距定位：旧版 frame(maxHeight:.infinity)
        // 后再 padding，视图总高超出容器、居中后徽章上移压住顶栏搜索图标。
        // 现在贴顶栏下方右上角，与搜索按钮上下错开不重叠。
        .overlay(alignment: .topTrailing) {
            if photos.count > 1 {
                Text("\(photoIndex + 1)/\(photos.count)")
                    .font(.stv(11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.45), in: Capsule())
                    .padding(.top, topInset + 10)
                    .padding(.trailing, 12)
                    .allowsHitTesting(false)
            }
        }
    }

    /// 图文轮播计时键：暂停/切走/手动翻页都重启计时（手动翻页后重新等满一轮）。
    private var photoCarouselKey: String {
        "\(card.id)|\(active)|\(userPaused)|\(photos.count)|\(photoIndex)"
    }

    /// 图文自动轮播：当前条、未暂停、>1 张时每 3 秒进一张（末张回首张）；
    /// 单击暂停同时停音频（pool）与轮播（本任务被 key 变化取消）。
    private func advancePhotoCarousel() async {
        guard active, isPhotos, !userPaused, photos.count > 1 else { return }
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        guard !Task.isCancelled, active, !userPaused, photos.count > 1 else { return }
        withAnimation(.easeInOut(duration: 0.35)) {
            photoIndex = (photoIndex + 1) % photos.count
        }
    }

    /// 上下模糊填充（横版视频/直播/图文 fit 时）：封面预渲染模糊铺满，
    /// 提亮提饱和、不压黑——官方是明亮的氛围填充，旧版压 0.38 黑显得阴沉。
    @ViewBuilder
    private var blurFill: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.24), Color(white: 0.10)],
                           startPoint: .top, endPoint: .bottom)
            CoverBackdrop(url: card.cover ?? "")
                .saturation(1.18)
                .brightness(0.04)
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var coverPlaceholder: some View {
        let fit = isLive || isPhotos || videoGravity == .resizeAspect
        if fit {
            blurFill
        }
        if entry?.player == nil, photos.isEmpty {
            // 会话未到：封面即时铺底（共享缓存），按钮/信息不等待。
            // fit 时封面完整显示在模糊填充之上，不裁切横版画面。
            DouyinRemoteImage(rawURL: card.cover, contentMode: fit ? .fit : .fill,
                              maxPixelSize: CoverPixels.hero) {
                Color.clear
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .allowsHitTesting(false)
        }
    }

    // MARK: 手势（单击立即暂停 / 双击点赞 / 长按 2x）

    private var tapLayer: some View {
        DouyinTapLayer(
            onSingleTap: { handleSingleTap() },
            onDoubleTap: { handleDoubleTap() },
            onHoldChanged: { holding in
                guard active else { return }
                pool.holdRate = holding ? 2 : nil
            }
        )
    }

    private func handleSingleTap() {
        guard active else { return }
        let now = Date()
        if let ignoreSingleUntil, now < ignoreSingleUntil { return }
        if tapSequenceActive, let lastTapAt, now.timeIntervalSince(lastTapAt) < 0.35 {
            // 第二击：这是双击的第一半，纠正单击先行的暂停切换，保持原播放态。
            pool.setUserPaused(id: card.id, paused: pausedBeforeTapSequence)
            tapSequenceActive = false
            self.lastTapAt = nil
            return
        }
        pausedBeforeTapSequence = userPaused
        pool.toggleUserPause(id: card.id) // 立即暂停/恢复，不等双击判读
        tapSequenceActive = true
        lastTapAt = now
    }

    private func handleDoubleTap() {
        guard active else { return }
        if tapSequenceActive {
            // 双击先于第二击单击回调到达时同样纠正，并吞掉随后的单击。
            pool.setUserPaused(id: card.id, paused: pausedBeforeTapSequence)
            tapSequenceActive = false
            lastTapAt = nil
            ignoreSingleUntil = Date().addingTimeInterval(0.4)
        }
        doubleTapLike()
    }

    private func doubleTapLike() {
        // 直播卡双击不做假爱心：真入口在信息区「进入直播间」。
        guard !isLive else { return }
        DS.tick()
        store.likeFromDoubleTap(mode: mode, card: card)
        withAnimation(.spring(response: 0.34, dampingFraction: 0.62)) { heartPop = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.62) {
            withAnimation(.easeOut(duration: 0.24)) { heartPop = false }
        }
    }

    // MARK: 底部排版（参考抖音官方）
    //
    // 平板主导航在顶部胶囊/侧边，屏幕底部没有 Dock：进度细线贴屏幕最底边，
    // 文案/音乐行/操作栏在其上方留白（距底 28），不跟随 safeArea 抬高
    // （旧版 bottomInset 含底部留白预留时整组被顶得过高，进度条悬在音乐行下）。
    // 手机底部有悬浮 Dock：进度线贴 Dock 上沿（官方贴 tab bar 上沿同理），
    // 文案组在 Dock 上方 12。

    /// 进度线距屏幕底边的距离。
    private var progressBottom: CGFloat {
        layout.isTabletCanvas ? 0 : bottomInset
    }

    /// 文案/音乐行/操作栏底边距屏幕底边的距离：昵称+内容下移贴近底部，
    /// 只在进度线（贴底边）上方留一口气；手机避开底部 Dock 上沿。
    private var bottomContentInset: CGFloat {
        layout.isTabletCanvas ? 12 : bottomInset + 6
    }

    // MARK: 进度条（可拖 seek；直播/图文隐藏）

    @ViewBuilder
    private var progressBar: some View {
        if !isLive, !isPhotos {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0,
                                    paused: !active || (userPaused && scrubFraction == nil))) { _ in
                GeometryReader { geo in
                    let fraction = scrubFraction ?? currentFraction
                    ZStack(alignment: .bottomLeading) {
                        // 官方样式：全宽贴边细线，无圆角内缩；拖动时变粗并出圆点。
                        Rectangle().fill(.white.opacity(0.25))
                            .frame(height: scrubFraction == nil ? 2 : 4)
                        Rectangle().fill(.white.opacity(0.95))
                            .frame(width: max(0, geo.size.width * CGFloat(fraction)),
                                   height: scrubFraction == nil ? 2 : 4)
                        if scrubFraction != nil {
                            Circle().fill(.white)
                                .frame(width: 13, height: 13)
                                .offset(x: max(0, geo.size.width * CGFloat(fraction) - 6.5), y: 4.5)
                        }
                    }
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .contentShape(Rectangle())
                    // 热区内横拖优先于竖滑分页：进度条贴底边、热区向上 36，
                    // 拖动调节不被分页手势吞掉；点按同样 seek。
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                scrubFraction = max(0, min(1, Double(value.location.x / max(geo.size.width, 1))))
                            }
                            .onEnded { value in
                                let target = max(0, min(1, Double(value.location.x / max(geo.size.width, 1))))
                                pool.seek(id: card.id, fraction: target)
                                scrubFraction = nil
                            }
                    )
                }
            }
            .frame(height: 36) // 触摸热区向上延伸 36，视觉细线贴底边
            .padding(.bottom, progressBottom)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .overlay(alignment: .bottom) {
                if let scrubFraction {
                    Text("\(timeText(scrubFraction * pool.duration(of: card.id))) / \(timeText(pool.duration(of: card.id)))")
                        .font(.stv(12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(.bottom, progressBottom + 36)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private var currentFraction: Double {
        let total = pool.duration(of: card.id)
        guard total > 0 else { return 0 }
        return max(0, min(1, pool.currentTime(of: card.id) / total))
    }

    private func timeText(_ seconds: Double) -> String {
        let value = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", value / 60, value % 60)
    }

    private var topFade: some View {
        LinearGradient(colors: [.black.opacity(0.55), .clear],
                       startPoint: .top, endPoint: .bottom)
            .frame(height: 140)
            .frame(maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(false)
    }

    private var bottomFade: some View {
        LinearGradient(colors: [.clear, .black.opacity(0.72)],
                       startPoint: .top, endPoint: .bottom)
            .frame(height: 300)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private var centerState: some View {
        if let failed = pool.failed[card.id], entry == nil {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.stv(26, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.86))
                Text(failed)
                    .font(.stv(12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.78))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
                Button {
                    DS.tick()
                    pool.prepare(card: card)
                } label: {
                    Text("重试")
                        .font(.stv(13, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(.white, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        } else if pool.isLoading(card.id), active {
            ProgressView().tint(.white)
                .allowsHitTesting(false)
        } else if userPaused, active {
            Image(systemName: "play.fill")
                .font(.stv(42, weight: .semibold))
                .foregroundStyle(.white.opacity(0.82))
                .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
                .allowsHitTesting(false)
        }
    }

    // MARK: 左下「弹」开关（一键开关，与更多菜单/直播间同一状态源）

    /// 左下控件：只有弹幕开关（抖音流不做投屏，无投屏按钮）。
    private var bottomLeadingControls: some View {
        danmakuButton
            .padding(.leading, 12)
            .padding(.bottom, bottomContentInset + 88)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }

    private var danmakuButton: some View {
        Button {
            DS.tick()
            danmakuPrefs.toggle()
            onToast(danmakuPrefs.enabled ? "弹幕已开启" : "弹幕已关闭")
        } label: {
            ZStack {
                Circle().fill(.black.opacity(0.38))
                Circle().stroke(.white.opacity(0.35), lineWidth: 0.8)
                Text("弹")
                    .font(.stv(15, weight: .bold))
                    .foregroundStyle(.white.opacity(danmakuPrefs.enabled ? 0.96 : 0.45))
                if !danmakuPrefs.enabled {
                    Capsule().fill(.white.opacity(0.75))
                        .frame(width: 26, height: 1.8)
                        .rotationEffect(.degrees(-38))
                }
            }
            .frame(width: 38, height: 38)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(danmakuPrefs.enabled ? "关闭弹幕" : "开启弹幕")
        .accessibilityIdentifier("douyin.danmakuToggle")
    }

    // MARK: 右操作栏（裸排无胶囊：图标 28 / 计数 11.5 / 头像 40，间距收紧对齐官方）

    private var interactionRail: some View {
        VStack(spacing: 13) {
            avatarButton
            if isLive {
                railButton(symbol: "dot.radiowaves.left.and.right",
                           tint: Color(red: 1.0, green: 0.23, blue: 0.36),
                           count: nil, label: "进入直播间", caption: "进直播间") {
                    onOpenLive()
                }
                railButton(symbol: "ellipsis.bubble.fill",
                           tint: .white,
                           count: state.commentCount,
                           label: "进直播间评论") {
                    onOpenLive()
                }
            } else {
                railButton(symbol: state.liked == true ? "heart.fill" : "heart",
                           tint: state.liked == true ? STVTheme.accent : .white,
                           count: state.likeCount,
                           label: "点赞") {
                    store.toggleLike(mode: mode, card: card)
                }
                railButton(symbol: "ellipsis.bubble.fill",
                           tint: .white,
                           count: state.commentCount,
                           label: "评论") {
                    onOpenComments()
                }
                railButton(symbol: state.collected == true ? "star.fill" : "star",
                           tint: state.collected == true ? STVTheme.accentWarm : .white,
                           count: state.collectCount,
                           label: "收藏") {
                    store.toggleCollect(mode: mode, card: card)
                }
            }
            shareButton
            moreMenu
        }
        .frame(width: 54)
        .padding(.trailing, 6)
        .padding(.bottom, bottomContentInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
    }

    private var avatarButton: some View {
        ZStack(alignment: .bottom) {
            Button {
                DS.tick()
                onOpenAuthor()
            } label: {
                DouyinRemoteImage(rawURL: session?.authorAvatar ?? card.authorAvatar,
                                  contentMode: .fill, maxPixelSize: CoverPixels.thumb) {
                    avatarFallback
                }
                .frame(width: 40, height: 40)
                .clipShape(Circle())
                .overlay(Circle().stroke(.white.opacity(0.94), lineWidth: 1.6))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("查看\(authorText)的主页")

            if state.followed != true {
                Button {
                    DS.tick()
                    store.toggleFollow(mode: mode, card: card)
                } label: {
                    Image(systemName: "plus")
                        .font(.stv(9, weight: .black))
                        .foregroundStyle(.white)
                        .frame(width: 16, height: 16)
                        .background(Color(red: 1.0, green: 0.23, blue: 0.36), in: Circle())
                        .overlay(Circle().stroke(.black.opacity(0.55), lineWidth: 1.4))
                        // 关注态未知时先占位显示（不延迟出现），但不可点，避免误取消。
                        .opacity(state.followed == nil ? 0.55 : 1)
                }
                .buttonStyle(.plain)
                .disabled(state.followed == nil)
                .offset(y: 8)
                .accessibilityLabel("关注\(authorText)")
            }
        }
        .padding(.bottom, 8)
    }

    private var avatarFallback: some View {
        ZStack {
            Circle().fill(LinearGradient(
                colors: [Color(white: 0.92), Color(white: 0.66)],
                startPoint: .top, endPoint: .bottom
            ))
            Text(String(authorText.prefix(1)))
                .font(.stv(16, weight: .bold))
                .foregroundStyle(.black.opacity(0.62))
        }
    }

    private func railButton(symbol: String, tint: Color, count: Int64?,
                            label: String, caption: String? = nil,
                            action: @escaping () -> Void) -> some View {
        Button {
            DS.tick()
            action()
        } label: {
            VStack(spacing: 1) {
                Image(systemName: symbol)
                    .font(.stv(28, weight: .regular))
                    .foregroundStyle(tint)
                    .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
                    .frame(width: 40, height: 32)
                if let text = DouyinCount.text(count) ?? caption {
                    Text(text)
                        .font(.stv(11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.94))
                        .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
                        .lineLimit(1)
                } else {
                    Text("0")
                        .font(.stv(11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.94))
                        .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
                }
            }
            .frame(width: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// 转发：对标 MyDouyin 点开「分享给朋友」面板（好友/群聊即发 +
    /// 复制链接/系统分享），不再直接弹系统分享冒充转发。
    private var shareButton: some View {
        Button {
            DS.tick()
            showShareSheet = true
        } label: {
            shareLabel
        }
        .buttonStyle(.plain)
        .accessibilityLabel("转发")
        .accessibilityIdentifier("douyin.share")
    }

    private var shareLabel: some View {
        VStack(spacing: 1) {
            Image(systemName: "arrowshape.turn.up.right.fill")
                .font(.stv(26, weight: .regular))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
                .frame(width: 40, height: 32)
            Text(DouyinCount.text(state.shareCount) ?? "转发")
                .font(.stv(11.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.94))
                .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
                .lineLimit(1)
        }
        .frame(width: 54)
        .contentShape(Rectangle())
    }

    private var shareURL: URL? {
        if card.id.hasPrefix("live:") {
            return URL(string: "https://live.douyin.com/\(card.id.dropFirst(5))")
        }
        if !card.id.isEmpty, card.id.allSatisfy(\.isNumber) {
            return URL(string: isPhotos
                ? "https://www.douyin.com/note/\(card.id)"
                : "https://www.douyin.com/video/\(card.id)")
        }
        return nil
    }

    /// 更多：不感兴趣 / 下载视频 / 下载管理 / 关注开关 / 倍速 / 画质 / 弹幕开关。
    private var moreMenu: some View {
        Menu {
            if state.followed == true {
                Button(role: .destructive) {
                    store.toggleFollow(mode: mode, card: card)
                } label: {
                    Label("取消关注", systemImage: "person.badge.minus")
                }
            }
            if !isLive {
                Button(role: .destructive) {
                    onDislike()
                } label: {
                    Label("不感兴趣", systemImage: "eye.slash")
                }
            }
            // 离线下载（内核 downloads）：直播/图文不给假入口——直播下不了，
            // 图文帖内核只会下到配乐。画质跟当前播放画质走。
            if !isLive, !isPhotos {
                Button {
                    downloadCurrent()
                } label: {
                    Label(downloadBusy ? "正在加入下载…" : "下载视频",
                          systemImage: "arrow.down.to.line")
                }
                .disabled(downloadBusy)
            }
            Button {
                // 等菜单退场再开 sheet，同 tick 开会被系统吞掉。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    showDownloads = true
                }
            } label: {
                Label("下载管理", systemImage: "arrow.down.circle")
            }
            Menu {
                ForEach([Float(0.75), 1, 1.25, 1.5, 2], id: \.self) { value in
                    Button {
                        pool.rate = value
                        onToast("\(rateText(value)) 倍速")
                    } label: {
                        if pool.rate == value {
                            Label(rateText(value), systemImage: "checkmark")
                        } else {
                            Text(rateText(value))
                        }
                    }
                }
            } label: {
                Label("倍速 \(rateText(pool.rate))", systemImage: "gauge.with.dots.needle.33percent")
            }
            if let qualities = session?.qualities, qualities.count > 1 {
                Menu {
                    ForEach(qualities) { quality in
                        Button {
                            pool.switchQuality(card: card, quality: quality.id)
                            onToast("画质 \(quality.label)")
                        } label: {
                            if quality.active == true || entry?.quality == quality.id {
                                Label(quality.label, systemImage: "checkmark")
                            } else {
                                Text(quality.label)
                            }
                        }
                    }
                } label: {
                    Label("画质", systemImage: "rectangle.stack")
                }
            }
            Button {
                danmakuPrefs.toggle()
                onToast(danmakuPrefs.enabled ? "弹幕已开启" : "弹幕已关闭")
            } label: {
                Label(danmakuPrefs.enabled ? "关闭弹幕" : "开启弹幕",
                      systemImage: "text.bubble")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.stv(22, weight: .bold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
                .frame(width: 54, height: 36)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("更多")
    }

    /// 入队离线下载：进度/失败在下载管理里看，这里只报入队结果
    /// （去重命中已完成时内核回已有任务，文案据此区分，不假装新下载）。
    private func downloadCurrent() {
        guard !downloadBusy else { return }
        downloadBusy = true
        let quality = entry?.quality ?? ""
        Task {
            defer { downloadBusy = false }
            do {
                let item = try await CoreDownloadsStore.shared.enqueue(
                    mode: mode, card: card, quality: quality)
                onToast(CoreDownloadsStore.enqueueNotice(for: item))
            } catch {
                if !error.isStaleAccount {
                    onToast("下载没能开始：\(CoreDownloadsStore.message(for: error))")
                }
            }
        }
    }

    private func rateText(_ value: Float) -> String {
        value == value.rounded() ? "\(Int(value))x" : "\(value)x"
    }

    // MARK: 底部信息

    private var infoBlock: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Button {
                    DS.tick()
                    onOpenAuthor()
                } label: {
                    Text("@\(authorText)")
                        .font(.stv(15, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.4), radius: 5, y: 1)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                if let pubTime = card.pubTimeText {
                    Text("· \(pubTime)")
                        .font(.stv(12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                        .shadow(color: .black.opacity(0.4), radius: 4, y: 1)
                        .lineLimit(1)
                }
                if isLive {
                    Text("直播中")
                        .font(.stv(10.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color(red: 1.0, green: 0.23, blue: 0.36), in: Capsule())
                }
                if isPhotos {
                    Text("图文 · \(card.photoCount ?? Int64(photos.count))张")
                        .font(.stv(10.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
                }
            }

            Text(attributedTitle)
                .font(.stv(13.5))
                .foregroundStyle(.white.opacity(0.94))
                .shadow(color: .black.opacity(0.36), radius: 5, y: 1)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            if isLive {
                Button {
                    DS.tick()
                    onOpenLive()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.stv(12, weight: .bold))
                        Text("进入直播间")
                            .font(.stv(13, weight: .bold))
                        if let viewers = liveViewerText {
                            Text(viewers)
                                .font(.stv(11.5, weight: .medium))
                                .opacity(0.85)
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .background(Color(red: 1.0, green: 0.23, blue: 0.36), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("douyin.enterLive")
            } else if let music = musicText {
                HStack(spacing: 6) {
                    Image(systemName: "music.note")
                        .font(.stv(10, weight: .semibold))
                    Text(music)
                        .font(.stv(11.5, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(.white.opacity(0.86))
                .shadow(color: .black.opacity(0.3), radius: 4, y: 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 12)
        .padding(.trailing, 70) // 给右操作栏让位
        .padding(.bottom, bottomContentInset)
        .frame(maxHeight: .infinity, alignment: .bottom)
    }

    private var liveViewerText: String? {
        let subtitle = (session?.subtitle ?? card.subtitle ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return subtitle.isEmpty ? nil : subtitle
    }

    /// 音乐行：只有真 subtitle 才显示；没有就不造「原声」假文案，整行隐藏。
    private var musicText: String? {
        if let total = card.totalEpisodes, total > 1 {
            return "第 \(card.episode ?? 1) 集 / 共 \(total) 集"
        }
        let subtitle = (session?.subtitle ?? card.subtitle ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !subtitle.isEmpty, subtitle != titleText, subtitle != authorText else { return nil }
        return subtitle
    }

    /// 文案里的 #话题 / @用户 做成可点链接（话题→搜索，@→搜该用户）。
    /// 正则结果按标题缓存，不在每次 body 重算（旧版每 tick 重跑）。
    private var attributedTitle: AttributedString {
        Self.titleCache(titleText)
    }

    nonisolated(unsafe) private static var titleCacheStorage: [String: AttributedString] = [:]

    private static func titleCache(_ titleText: String) -> AttributedString {
        if let hit = titleCacheStorage[titleText] { return hit }
        var result = AttributedString(titleText)
        let pattern = #"#[^\s#@]+|@[^\s#@]+"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let nsText = titleText as NSString
            for match in regex.matches(in: titleText, range: NSRange(location: 0, length: nsText.length)) {
                let token = nsText.substring(with: match.range)
                guard let range = Range(match.range, in: titleText),
                      let lower = AttributedString.Index(range.lowerBound, within: result),
                      let upper = AttributedString.Index(range.upperBound, within: result) else { continue }
                let keyword = String(token.dropFirst())
                var encoded = CharacterSet.urlQueryAllowed
                encoded.remove(charactersIn: "&=+")
                let query = keyword.addingPercentEncoding(withAllowedCharacters: encoded) ?? keyword
                result[lower..<upper].link = URL(string: "aidenk-douyin://search?q=\(query)")
                result[lower..<upper].font = .stv(13.5, weight: .semibold)
                result[lower..<upper].foregroundColor = .white
            }
        }
        if titleCacheStorage.count > 300 { titleCacheStorage.removeAll() }
        titleCacheStorage[titleText] = result
        return result
    }

    private func handleTitleLink(_ url: URL) {
        guard url.scheme == "aidenk-douyin",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let query = components.queryItems?.first(where: { $0.name == "q" })?.value,
              !query.isEmpty else { return }
        onSearch(query)
    }

    // MARK: 弹幕

    private var danmakuTaskKey: String {
        "\(card.id)|\(active)|\(session?.danmaku?.supported == true)"
    }

    /// 内核点播弹幕分段时长（adaptDanmakuSeg：6 分钟一段）。
    private static let danmakuSegmentSec: Double = 360

    /// 按 segment 分段加载：只拉当前播放段 + 预取下一段，长视频不全量拉取，
    /// seek 跳段时补齐中间段；空段/越过时长即收尾。任务随 active 启停，
    /// 切回当前条从已拉段续拉，不重拉已加载段。
    private func loadDanmakuIfNeeded() async {
        guard active, !isLive, !isPhotos,
              session?.danmaku?.supported == true,
              (session?.danmaku?.mode ?? "vod") == "vod" else { return }
        if danmakuLoadedFor != card.id {
            danmakuLoadedFor = card.id
            danmakuItems = []
            danmakuNextSegment = 0
            danmakuExhausted = false
        }
        while !Task.isCancelled, active, !danmakuExhausted {
            let duration = max(pool.duration(of: card.id),
                               Double(session?.durationSec ?? 0))
            let currentTime = pool.currentTime(of: card.id)
            // 目标段：当前段；距下一段 <60s 或已知时长覆盖下一段时预取下一段。
            var target = Int(currentTime / Self.danmakuSegmentSec)
            let nextStart = Double(target + 1) * Self.danmakuSegmentSec
            if nextStart - currentTime < 60, duration <= 0 || duration > nextStart {
                target += 1
            }
            if duration > 0 {
                target = min(target, max(0, Int(ceil(duration / Self.danmakuSegmentSec)) - 1))
            }
            var progressed = false
            while danmakuNextSegment <= target, !danmakuExhausted, !Task.isCancelled {
                let segment = danmakuNextSegment
                if duration > 0, Double(segment) * Self.danmakuSegmentSec >= duration {
                    danmakuExhausted = true
                    break
                }
                do {
                    let items = try await CoreModeClient.shared.danmaku(
                        mode: mode, id: card.id, segment: segment)
                    guard !Task.isCancelled else { return }
                    danmakuNextSegment = segment + 1
                    progressed = true
                    if items.isEmpty {
                        // 空段 = 后面没有了（短视频 seg1 即空），不再追拉。
                        danmakuExhausted = true
                    } else {
                        let known = Set(danmakuItems)
                        danmakuItems += items.filter { !known.contains($0) }
                        danmakuItems.sort { $0.timeSec < $1.timeSec }
                    }
                } catch {
                    if danmakuItems.isEmpty, segment == 0 {
                        danmakuLoadedFor = nil // 首段失败可重试，不永久空白
                        return
                    }
                    // 后续段失败：退避后重试同一段，不打爆内核。
                    try? await Task.sleep(nanoseconds: 15_000_000_000)
                    break
                }
            }
            if duration > 0,
               Double(danmakuNextSegment) * Self.danmakuSegmentSec >= duration {
                danmakuExhausted = true
            }
            if danmakuExhausted { return }
            // 已追上播放进度：等播放推进再查下一段（seek 也靠这轮询发现）。
            if !progressed || danmakuNextSegment > target {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }
}
