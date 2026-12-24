import SwiftUI
import UIKit
import CoreMotion

/// 随便看看（任务 B）：首页骰子入口 + 摇一摇 + 随机短剧全屏竖滑流。
/// 竖滑骨架自研（Serendipity 前缀），与任务 A 抖音流并行、互不依赖；
/// 当前页复用现有播放能力（PlaybackCoordinator + PlayerLayerView + Catalog.detail），
/// 不嵌 VerticalPlayerView 整页——它的竖滑是集间切换，与换剧竖滑冲突且自带整套 chrome。

// MARK: - 摇一摇

/// CoreMotion 摇一摇检测：只在 active（首页可见 / 全屏流内）且用户未关闭时监听。
/// 与系统「摇一摇撤销」的冲突处理：键盘弹起（正在编辑文本）时不触发，
/// 撤销手势照常归系统；其余场景本 App 无文本撤销需求。双峰确认 + 冷却防误触。
struct SerendipityShakeModifier: ViewModifier {
    let active: Bool
    let action: () -> Void
    @AppStorage("stv.serendipity.shake") private var shakeEnabled = true
    @State private var detector = SerendipityShakeDetector()
    @State private var keyboardVisible = false

    func body(content: Content) -> some View {
        content
            .onAppear { sync() }
            .onDisappear { detector.stop() }
            .compatOnChange(of: active) { _ in sync() }
            .compatOnChange(of: shakeEnabled) { _ in sync() }
            .compatOnChange(of: keyboardVisible) { _ in sync() }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardVisible = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardVisible = false
            }
    }

    private func sync() {
        if active && shakeEnabled && !keyboardVisible {
            detector.start(action)
        } else {
            detector.stop()
        }
    }
}

extension View {
    func serendipityShake(active: Bool, action: @escaping () -> Void) -> some View {
        modifier(SerendipityShakeModifier(active: active, action: action))
    }
}

/// 只在主队列回调里读写状态（start/stop 由 SwiftUI 主线程调用），故不标 @MainActor。
final class SerendipityShakeDetector {
    private let manager = CMMotionManager()
    private var action: (() -> Void)?
    private var peaks: [Date] = []
    private var lastFire = Date.distantPast
    private var aboveThreshold = false

    func start(_ action: @escaping () -> Void) {
        self.action = action
        guard manager.isAccelerometerAvailable, !manager.isAccelerometerActive else { return }
        manager.accelerometerUpdateInterval = 1.0 / 30.0
        manager.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
            guard let self, let a = data?.acceleration else { return }
            self.handle(a)
        }
    }

    func stop() {
        action = nil
        peaks = []
        aboveThreshold = false
        if manager.isAccelerometerActive { manager.stopAccelerometerUpdates() }
    }

    private func handle(_ a: CMAcceleration) {
        let magnitude = sqrt(a.x * a.x + a.y * a.y + a.z * a.z)
        let now = Date()
        // 静止时 |a|≈1g；摇晃峰值明显偏离。回落到阈值下才允许记下一个峰。
        if magnitude > 2.1, !aboveThreshold {
            aboveThreshold = true
            peaks = peaks.filter { now.timeIntervalSince($0) < 0.7 }
            peaks.append(now)
            if peaks.count >= 2, now.timeIntervalSince(lastFire) > 1.4 {
                lastFire = now
                peaks = []
                action?()
            }
        } else if magnitude < 1.4 {
            aboveThreshold = false
        }
    }
}

// MARK: - 首页骰子按钮

/// 搜索旁圆形骰子钮（h40，与搜索圆钮同高）：点按 = 按收藏题材加权，长按 = 纯随机。
/// 长按有更强的触感 + 放大反馈区分；长按触发后吞掉随后的点按，避免双触发。
struct SerendipityDiceButton: View {
    let onTap: () -> Void
    let onLongPress: () -> Void
    @State private var pressing = false
    @State private var longPressFiredAt: Date?

    var body: some View {
        Button {
            if let fired = longPressFiredAt, Date().timeIntervalSince(fired) < 0.8 { return }
            DS.tick()
            onTap()
        } label: {
            Image(systemName: "die.face.5.fill")
                .font(.stv(17, weight: .semibold))
                .foregroundStyle(STVTheme.accent)
                .frame(width: 40, height: 40)
                .contentShape(Circle())
                .ymControlSurface(Circle(), floating: true)
                .scaleEffect(pressing ? 1.14 : 1)
                .animation(.spring(response: 0.25, dampingFraction: 0.6), value: pressing)
        }
        .buttonStyle(GlassPress())
        .onLongPressGesture(minimumDuration: 0.45) {
            longPressFiredAt = Date()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onLongPress()
        } onPressingChanged: { pressing = $0 }
        .accessibilityLabel("随便看看")
        .accessibilityHint("点按按收藏题材随机推荐，长按纯随机")
        .accessibilityIdentifier("home.serendipity")
    }
}

// MARK: - 全屏流容器

struct SerendipityFeedView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var mode: SerendipityMode
    @AppStorage("stv.serendipity.shake") private var shakeEnabled = true

    init(mode: SerendipityMode) { _mode = State(initialValue: mode) }

    var body: some View {
        NavigationStack {
            // 顶栏留在安全区内（ZStack 顶边即安全区顶），内容层内部自行全屏。
            ZStack(alignment: .top) {
                SerendipityFeedContent(mode: mode)
                    .id(mode)
                topBar
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        .background(Color.black.ignoresSafeArea())
    }

    private var topBar: some View {
        HStack(spacing: DS.Space.s10) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.stv(14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
            }
            .buttonStyle(GlassPress())
            .accessibilityLabel("关闭随便看看")

            VStack(alignment: .leading, spacing: 1) {
                Text("随便看看").font(.stv(15, weight: .bold)).foregroundStyle(.white)
                Text(mode == .weighted ? "按你的收藏题材加权 · 上下滑换剧" : "纯随机 · 上下滑换剧")
                    .font(.stv(12, weight: .medium)).foregroundStyle(.white.opacity(0.72))
            }
            Spacer(minLength: 0)

            Menu {
                Button {
                    mode = mode == .weighted ? .pure : .weighted
                } label: {
                    Label(mode == .weighted ? "切换为纯随机" : "切换为按题材加权",
                          systemImage: mode == .weighted ? "die.face.5" : "heart")
                }
                Toggle(isOn: $shakeEnabled) {
                    Label("摇一摇换剧", systemImage: "iphone.radiowaves.left.and.right")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.stv(15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
            }
            .accessibilityLabel("随便看看设置")
        }
        .padding(.horizontal, DS.Space.page)
        .padding(.top, 8)
        .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
    }
}

// MARK: - 竖滑流

private struct SerendipityFeedContent: View {
    @StateObject private var model: SerendipityFeedModel
    @State private var dragOffset: CGFloat = 0
    @State private var detailSeries: HGSeries?
    @State private var toast: String?
    @Environment(\.scenePhase) private var scenePhase

    @MainActor init(mode: SerendipityMode) {
        _model = StateObject(wrappedValue: SerendipityFeedModel(mode: mode))
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()
                if model.isEmpty {
                    emptyOrLoading
                } else {
                    pager(height: geo.size.height)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
        // navigationDestination(item:) 需 iOS 17，部署目标 16 用 isPresented 兼容写法（同 DramaDetailView）。
        .navigationDestination(isPresented: Binding(
            get: { detailSeries != nil },
            set: { if !$0 { detailSeries = nil } }
        )) {
            if let s = detailSeries {
                DramaDetailView(series: s).routes()
            }
        }
        .dsToast($toast, icon: "die.face.5.fill", bottom: 96)
        .serendipityShake(active: detailSeries == nil && scenePhase == .active) {
            guard !model.isEmpty else { return }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            model.advance()
        }
        .task { await model.loadInitial() }
        .compatOnChange(of: model.exhausted) { exhausted in
            if exhausted { toast = "这一轮刷完了，点骰子再来一轮" }
        }
    }

    @ViewBuilder
    private var emptyOrLoading: some View {
        VStack(spacing: DS.Space.s14) {
            if model.loading {
                ProgressView().tint(.white)
                Text("正在给你摇一部…")
                    .font(.stv(15, weight: .semibold)).foregroundStyle(.white)
                Text("从已开启的短剧片源里抽")
                    .font(.stv(12)).foregroundStyle(.white.opacity(0.65))
            } else {
                Image(systemName: "die.face.5")
                    .font(.stv(40, weight: .light)).foregroundStyle(.white.opacity(0.55))
                Text("暂时摇不到短剧")
                    .font(.stv(15, weight: .bold)).foregroundStyle(.white)
                Text(model.loadError ?? "片源没有返回内容")
                    .font(.stv(12)).foregroundStyle(.white.opacity(0.65))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 36)
                Button {
                    Task { await model.retry() }
                } label: {
                    Text("重试")
                        .font(.stv(14, weight: .semibold))
                        .foregroundStyle(STVTheme.onAccent)
                        .padding(.horizontal, 26).frame(height: 40)
                        .background(STVTheme.accent, in: Capsule())
                }
                .buttonStyle(GlassPress())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func pager(height: CGFloat) -> some View {
        ZStack {
            ForEach(Array(model.queue.enumerated()), id: \.element.id) { i, series in
                if abs(i - model.index) <= 1 {
                    SerendipityPage(
                        series: series,
                        isCurrent: i == model.index,
                        isActive: i == model.index && detailSeries == nil && scenePhase == .active,
                        onAdvance: { model.advance() },
                        onDetail: { detailSeries = series },
                        onFinale: { model.advance() }
                    )
                    .frame(height: height)
                    .offset(y: CGFloat(i - model.index) * height + dragOffset)
                }
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 18)
                .onChanged { v in
                    // 队首下拉、队尾上滑给阻尼，提示到边了。
                    var dy = v.translation.height
                    if (model.index == 0 && dy > 0) || (model.index >= model.queue.count - 1 && dy < 0) {
                        dy *= 0.35
                    }
                    dragOffset = dy
                }
                .onEnded { v in
                    let predicted = v.predictedEndTranslation.height
                    let threshold = min(110, height * 0.16)
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
                        dragOffset = 0
                    }
                    if v.translation.height < -threshold || predicted < -height * 0.45 {
                        model.advance()
                    } else if v.translation.height > threshold || predicted > height * 0.45 {
                        model.retreat()
                    }
                }
        )
    }
}

// MARK: - 单页（封面 + 当前页真播 + 右行动轨）

private struct SerendipityPage: View {
    let series: HGSeries
    let isCurrent: Bool
    let isActive: Bool
    let onAdvance: () -> Void
    let onDetail: () -> Void
    let onFinale: () -> Void
    @ObservedObject private var library = LibraryStore.shared
    @State private var heartBurst = false

    var body: some View {
        ZStack {
            Color.black
            if !series.cover.isEmpty {
                CoverView(url: series.cover, corner: 0, showPlaceholder: false)
                    .ignoresSafeArea()
            }
            if isCurrent {
                SerendipityPlayerPage(series: series, isActive: isActive, onFinale: onFinale,
                                      onDoubleTap: doubleTapFavorite)
            }
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.42), location: 0),
                    .init(color: .clear, location: 0.28),
                    .init(color: .clear, location: 0.62),
                    .init(color: .black.opacity(0.72), location: 1)
                ],
                startPoint: .top, endPoint: .bottom
            )
            .allowsHitTesting(false)

            if heartBurst {
                Image(systemName: "heart.fill")
                    .font(.stv(84, weight: .bold))
                    .foregroundStyle(STVTheme.favorite)
                    .shadow(color: .black.opacity(0.4), radius: 16)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
                    .allowsHitTesting(false)
            }

            VStack {
                Spacer()
                HStack(alignment: .bottom, spacing: 12) {
                    info
                    Spacer(minLength: 0)
                    rail
                }
                .padding(.horizontal, DS.Space.page)
                .padding(.bottom, 46)
            }
        }
        .clipped()
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(series.title)
                .font(.stv(20, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .shadow(color: .black.opacity(0.5), radius: 6, y: 1)
            if !series.tags.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(series.tags.prefix(3)), id: \.self) { tag in
                        Text(tag)
                            .font(.stv(12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9).frame(height: 24)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
                    }
                }
            }
            let meta = [series.source.label, Fmt.meta(series)]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            if !meta.isEmpty {
                Text(meta)
                    .font(.stv(12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.78))
                    .lineLimit(1)
            }
            if let sub = series.subtitle, !sub.isEmpty {
                Text(sub)
                    .font(.stv(12))
                    .foregroundStyle(.white.opacity(0.66))
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: 300, alignment: .leading)
    }

    private var rail: some View {
        VStack(spacing: 20) {
            railButton(
                icon: library.isFavorite(series) ? "heart.fill" : "heart",
                label: library.isFavorite(series) ? "已收藏" : "收藏",
                tint: library.isFavorite(series) ? STVTheme.favorite : .white
            ) {
                DS.tick()
                library.toggleFavorite(series)
            }
            railButton(icon: "die.face.5.fill", label: "换一个", tint: .white) {
                DS.tick()
                onAdvance()
            }
            railButton(icon: "info.circle", label: "详情", tint: .white) {
                DS.tick()
                onDetail()
            }
        }
    }

    private func railButton(icon: String, label: String, tint: Color,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.stv(24, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 48, height: 48)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
                Text(label)
                    .font(.stv(11, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.55), radius: 4, y: 1)
            }
        }
        .buttonStyle(GlassPress())
        .accessibilityLabel(label)
    }

    /// 双击 = 收藏（只加不取消，与现有 heart 收藏语义一致；取消走右栏按钮）。
    private func doubleTapFavorite() {
        guard isCurrent else { return }
        if !library.isFavorite(series) {
            library.toggleFavorite(series)
        }
        DS.tick()
        withAnimation(.spring(response: 0.32, dampingFraction: 0.55)) { heartBurst = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
            withAnimation(.easeOut(duration: 0.25)) { heartBurst = false }
        }
    }
}

// MARK: - 当前页播放（复用 PlaybackCoordinator，与整页播放器同一套解析/容灾/进度记录）

private struct SerendipityPlayerPage: View {
    let series: HGSeries
    let isActive: Bool
    let onFinale: () -> Void
    let onDoubleTap: () -> Void
    @StateObject private var co: PlaybackCoordinator
    @State private var loadError: String?
    @State private var userPaused = false
    @State private var showPauseIcon = false
    @State private var osdText: String?
    @State private var suppressTapUntil: Date?
    @State private var pendingTap: DispatchWorkItem?

    @MainActor init(series: HGSeries, isActive: Bool, onFinale: @escaping () -> Void,
         onDoubleTap: @escaping () -> Void) {
        self.series = series
        self.isActive = isActive
        self.onFinale = onFinale
        self.onDoubleTap = onDoubleTap
        _co = StateObject(wrappedValue: PlaybackCoordinator(series: series))
    }

    var body: some View {
        ZStack {
            PlayerLayerView(coordinator: co, fill: false, engine: co.engineKind)
                .opacity(co.hasFirstFrame ? 1 : 0)
                .ignoresSafeArea()

            if loadError == nil, !co.hasFirstFrame {
                ProgressView().tint(.white)
            }

            if showPauseIcon {
                Image(systemName: userPaused ? "pause.fill" : "play.fill")
                    .font(.stv(54, weight: .bold))
                    .foregroundStyle(.white.opacity(0.92))
                    .shadow(color: .black.opacity(0.45), radius: 14)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }

            if let message = loadError ?? co.current.flatMap({ co.errors[$0] }) {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.stv(28, weight: .light)).foregroundStyle(.white.opacity(0.7))
                    Text("这一部播不了")
                        .font(.stv(15, weight: .bold)).foregroundStyle(.white)
                    Text(message)
                        .font(.stv(12)).foregroundStyle(.white.opacity(0.65))
                        .multilineTextAlignment(.center).lineLimit(3)
                        .padding(.horizontal, 40)
                    Button {
                        // 按钮点按也会冒泡到整页单点手势，先清手动暂停避免重试后被暂停。
                        userPaused = false
                        loadError = nil
                        if let cur = co.current, co.errors[cur] != nil {
                            co.retry(cur)
                        } else {
                            Task { await load() }
                        }
                    } label: {
                        Text("重试")
                            .font(.stv(14, weight: .semibold))
                            .foregroundStyle(STVTheme.onAccent)
                            .padding(.horizontal, 24).frame(height: 38)
                            .background(STVTheme.accent, in: Capsule())
                    }
                    .buttonStyle(GlassPress())
                }
                .padding(.horizontal, 24).padding(.vertical, 20)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
                )
                .padding(.horizontal, 36)
            }

            VStack {
                HStack(spacing: 8) {
                    if co.episodes.count > 1, let cur = co.current {
                        Text("第 \(cur + 1) / \(co.episodes.count) 集")
                            .font(.stv(12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 9).frame(height: 24)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    Spacer(minLength: 0)
                    // 投屏入口与整页播放器同一判定：代理/header/MPV 源明示
                    // 不可投（MPV 可一键切系统播放器），能投才露 RoutePicker。
                    PlayerAirPlayButton(co: co) { text in
                        osdText = text
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                            if osdText == text { osdText = nil }
                        }
                    }
                    .background(.ultraThinMaterial, in: Capsule())
                    // 点投屏不触发整页单点暂停（按钮点按会冒泡到整页手势）：
                    // 同时手势取消已排队的暂停并短暂抑制随后到达的单点。
                    .simultaneousGesture(TapGesture().onEnded {
                        pendingTap?.cancel()
                        pendingTap = nil
                        suppressTapUntil = Date().addingTimeInterval(0.5)
                    })
                }
                .padding(.horizontal, DS.Space.page)
                .padding(.top, 112)
                Spacer()
                if let osdText {
                    Text(osdText)
                        .font(.stv(12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, DS.Space.page).frame(height: 32)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(.bottom, 12)
                        .allowsHitTesting(false)
                }
                SerendipityProgressBar(clock: co.clock)
                    .padding(.horizontal, DS.Space.page)
                    .padding(.bottom, 24)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            pendingTap?.cancel()
            pendingTap = nil
            onDoubleTap()
        }
        .onTapGesture {
            if let suppressTapUntil, Date() < suppressTapUntil { return }
            // 单点延迟 0.28s 等双击判定，避免双击收藏时误触暂停。
            pendingTap?.cancel()
            let work = DispatchWorkItem { togglePause() }
            pendingTap = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
        }
        .task {
            OrientationGate.lockPortrait()
            MusicPlayerEngine.shared.enterImmersive("serendipity")
            co.start()
            if co.current == nil { await load() }
            applyActive()
        }
        .onDisappear {
            pendingTap?.cancel()
            MusicPlayerEngine.shared.leaveImmersive("serendipity")
            co.teardown()
        }
        .compatOnChange(of: isActive) { _ in applyActive() }
        .compatOnChange(of: co.finaleEnded) { ended in
            // 全剧播完自动换一部（集间自动连播由协调器负责）。
            if ended {
                co.clearFinale()
                onFinale()
            }
        }
    }

    private func load() async {
        do {
            let detail = try await Catalog.detail(series)
            guard !detail.episodes.isEmpty else {
                throw ProviderError.unsupported("还没有可播放分集")
            }
            loadError = nil
            co.detail = detail
            co.adoptPreferredLine()
            let resume = EpisodeResume.index(in: co.episodes, progress: LibraryStore.shared.progress(for: series)) ?? 0
            co.select(min(max(0, resume), max(0, co.episodes.count - 1)))
            applyActive()
        } catch {
            if !Task.isCancelled { loadError = userMessage(error) }
        }
    }

    private func togglePause() {
        userPaused.toggle()
        DS.tick()
        applyActive()
        withAnimation(.easeOut(duration: 0.15)) { showPauseIcon = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
            withAnimation(.easeOut(duration: 0.25)) { showPauseIcon = false }
        }
    }

    /// 有效播放 = 页面活跃（当前页/未进详情/前台）且用户没手动暂停。
    private func applyActive() {
        co.setPaused(userPaused || !isActive)
    }
}

/// 细进度条单独观察 clock，避免 4Hz tick 重绘整页（与整页播放器同一约定）。
private struct SerendipityProgressBar: View {
    @ObservedObject var clock: PlaybackClock

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.22))
                Capsule().fill(STVTheme.accent)
                    .frame(width: geo.size.width * clock.sample.fraction)
            }
        }
        .frame(height: 3)
    }
}
