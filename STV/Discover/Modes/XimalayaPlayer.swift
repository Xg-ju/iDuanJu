import SwiftUI
import AVFoundation
import MediaPlayer
import Combine

/// 喜马拉雅音频播放器（阶段 C-2）：专辑选集连播 + 后台播放 + 锁屏控制。
///
/// 为什么不复用 MusicPlayerEngine：它的队列/歌单/歌词/音源模型全是歌曲语义，
/// 塞专辑章节会污染音乐页状态。这里是独立 AVPlayer 引擎，但接入同一套
/// AppAudioArbiter（owner=.ximalayaAudio）：开播时音乐淡出暂停，停播后按
/// 用户的恢复策略决定音乐是否续播；音乐/视频/小说听书抢占时本引擎被暂停。
/// Info.plist 已有 audio 后台模式，锁屏/控制中心走 MPNowPlaying + 远程命令
/// （按 arbiter owner 过滤，与音乐引擎同款守卫，不互相抢）。
@MainActor
final class XimalayaPlayerEngine: ObservableObject {
    static let shared = XimalayaPlayerEngine()

    @Published private(set) var album: CoreMediaCard?
    @Published private(set) var episodes: [LiveAudioEpisode] = []
    @Published private(set) var currentIndex = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var positionSec: Double = 0
    @Published private(set) var durationSec: Double = 0
    @Published private(set) var errorMessage: String?
    @Published var rate: Float = {
        let saved = UserDefaults.standard.object(forKey: "stv.ximalaya.rate") as? Double ?? 1.0
        return Float(min(max(saved, 0.5), 3.0))
    }() {
        didSet {
            UserDefaults.standard.set(Double(rate), forKey: "stv.ximalaya.rate")
            if isPlaying { player?.rate = rate }
        }
    }
    /// 睡眠定时剩余秒数；nil = 关。-1 = 本集播完停。
    @Published private(set) var sleepRemainingSec: Int?

    private var player: AVPlayer?
    private var session: LiveAudioPlaySession?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusCancellable: AnyCancellable?
    private var lastReportAt: Date = .distantPast
    private var remoteConfigured = false
    private var sleepTimer: Timer?
    private var artwork: (url: String, image: UIImage)?
    /// 每次切集递增，迟到的 play 响应不能覆盖新集。
    private var generation = 0

    var hasSession: Bool { album != nil }
    var currentEpisode: LiveAudioEpisode? {
        episodes.indices.contains(currentIndex) ? episodes[currentIndex] : nil
    }
    var hasNext: Bool { currentIndex + 1 < episodes.count }
    var hasPrevious: Bool { currentIndex > 0 }

    private init() {
        AppAudioArbiter.shared.ximalayaAudioHooks = .init(
            pauseForOtherTakeover: { [weak self] in
                self?.pauseForTakeover()
            }
        )
    }

    // MARK: - 播放控制

    /// 从专辑详情点某一集（或「继续收听」）进入。episodes 为全集列表（连播用）。
    func play(album: CoreMediaCard, episodes: [LiveAudioEpisode], startIndex: Int) {
        let clamped = episodes.isEmpty ? 0 : max(0, min(startIndex, episodes.count - 1))
        if self.album?.id == album.id, currentIndex == clamped, player != nil, errorMessage == nil {
            resume()
            return
        }
        reportProgress(finished: false)
        self.album = album
        self.episodes = episodes
        currentIndex = clamped
        Task { await loadCurrent(resumeFromKernel: true) }
    }

    func togglePlayPause() {
        if isPlaying { pause() } else { resume() }
    }

    func resume() {
        // After a load/playback failure the old item is dead: pressing play
        // must re-resolve the stream (keeping position), not replay a
        // failed AVPlayerItem.
        if errorMessage != nil, album != nil {
            let pos = positionSec
            Task { await loadCurrent(resumeFromKernel: false, resumeAt: pos > 1 ? pos : nil) }
            return
        }
        guard let player else {
            if album != nil {
                let pos = positionSec
                Task { await loadCurrent(resumeFromKernel: false, resumeAt: pos > 1 ? pos : nil) }
            }
            return
        }
        AppAudioArbiter.shared.claim(.ximalayaAudio)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
        player.rate = rate
        isPlaying = true
        updateNowPlaying()
    }

    func pause() {
        player?.pause()
        isPlaying = false
        reportProgress(finished: false)
        updateNowPlaying()
    }

    /// 被音乐/视频/小说听书抢占：只暂停不释放 owner（arbiter 已改 owner）。
    private func pauseForTakeover() {
        guard isPlaying else { return }
        player?.pause()
        isPlaying = false
        reportProgress(finished: false)
    }

    func next() {
        guard hasNext else { return }
        reportProgress(finished: false)
        currentIndex += 1
        Task { await loadCurrent(resumeFromKernel: false) }
    }

    func previous() {
        // 播了超过 5 秒先回本集开头（听书习惯），否则上一集。
        if positionSec > 5 {
            seek(to: 0)
            return
        }
        guard hasPrevious else { return }
        reportProgress(finished: false)
        currentIndex -= 1
        Task { await loadCurrent(resumeFromKernel: false) }
    }

    func seek(to seconds: Double) {
        guard let player else { return }
        let target = max(0, min(seconds, durationSec > 0 ? durationSec : seconds))
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
        positionSec = target
        updateNowPlaying()
    }

    func skip(by delta: Double) {
        seek(to: positionSec + delta)
    }

    /// 彻底停止并释放（迷你条关闭按钮）：上报进度、释放 arbiter（音乐按策略恢复）。
    func stop() {
        reportProgress(finished: false)
        generation += 1
        teardownPlayer()
        if let sessionId = session?.sessionId {
            Task { await CoreModeClient.shared.closePlay(sessionId: sessionId) }
        }
        session = nil
        album = nil
        episodes = []
        currentIndex = 0
        positionSec = 0
        durationSec = 0
        isPlaying = false
        errorMessage = nil
        setSleepTimer(minutes: nil)
        if AppAudioArbiter.shared.canClearNowPlaying(for: .ximalayaAudio) {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        }
        AppAudioArbiter.shared.release(.ximalayaAudio)
    }

    func setSleepTimer(minutes: Int?) {
        sleepTimer?.invalidate()
        sleepTimer = nil
        guard let minutes else {
            sleepRemainingSec = nil
            return
        }
        if minutes < 0 {
            sleepRemainingSec = -1
            return
        }
        sleepRemainingSec = minutes * 60
        sleepTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let remaining = self.sleepRemainingSec, remaining > 0 else { return }
                self.sleepRemainingSec = remaining - 1
                if remaining - 1 <= 0 {
                    self.pause()
                    self.setSleepTimer(minutes: nil)
                }
            }
        }
    }

    // MARK: - 加载

    private func loadCurrent(resumeFromKernel: Bool, resumeAt overrideResumeAt: Double? = nil) async {
        guard let album else { return }
        generation += 1
        let gen = generation
        isLoading = true
        errorMessage = nil
        // Stop the previous episode up front: if resolving the new one
        // fails, the old audio must not keep playing under the new title.
        teardownPlayer()
        isPlaying = false
        positionSec = overrideResumeAt ?? 0
        let episode = currentEpisode
        durationSec = Double(episode?.durationSec ?? 0)
        do {
            let fetched = try await CoreModeClient.shared.liveAudioPlay(
                "ximalaya", id: album.id,
                episodeIndex: currentIndex,
                episodeId: episode?.id ?? "")
            guard gen == generation else { return }
            if let oldSessionId = session?.sessionId, oldSessionId != fetched.sessionId {
                await CoreModeClient.shared.closePlay(sessionId: oldSessionId)
            }
            session = fetched
            // 内核回的选集比详情更全时以它为准（详情截断/单声音专辑等情况）。
            if let fetchedEpisodes = fetched.episodes, !fetchedEpisodes.isEmpty,
               fetchedEpisodes.count >= episodes.count {
                episodes = fetchedEpisodes.sorted { $0.index < $1.index }
            }
            if let idx = fetched.currentEpisodeIndex, episodes.indices.contains(idx) {
                currentIndex = idx
            }
            guard let streamUrl = fetched.streamUrl, let url = URL(string: streamUrl) else {
                throw ProviderError.upstream("没有拿到音频地址")
            }
            durationSec = Double(fetched.durationSec ?? episode?.durationSec ?? 0)
            let resumeAt = overrideResumeAt ?? (resumeFromKernel ? Double(fetched.resumePositionSec ?? 0) : 0)
            startPlayer(url: url, headers: fetched.headers ?? [:], resumeAt: resumeAt)
            lastReportAt = Date()
        } catch {
            guard gen == generation, !error.isStaleAccount else { return }
            teardownPlayer()
            errorMessage = liveAudioErrorText(error)
            isPlaying = false
            updateNowPlaying()
        }
        if gen == generation { isLoading = false }
    }

    private func startPlayer(url: URL, headers: [String: String], resumeAt: Double) {
        teardownPlayer()
        AppAudioArbiter.shared.claim(.ximalayaAudio)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        configureRemoteCommandsIfNeeded()

        let asset: AVURLAsset
        if headers.isEmpty {
            asset = AVURLAsset(url: url)
        } else {
            asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        }
        let item = AVPlayerItem(asset: asset)
        let newPlayer = AVPlayer(playerItem: item)
        player = newPlayer
        positionSec = resumeAt
        if resumeAt > 1 {
            newPlayer.seek(to: CMTime(seconds: resumeAt, preferredTimescale: 600))
        }
        newPlayer.play()
        newPlayer.rate = rate
        isPlaying = true

        timeObserver = newPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                guard let self, self.player === newPlayer else { return }
                self.positionSec = time.seconds.isFinite ? time.seconds : 0
                if let itemDuration = newPlayer.currentItem?.duration.seconds,
                   itemDuration.isFinite, itemDuration > 0 {
                    self.durationSec = itemDuration
                }
                // 每 15 秒上报一次：内核记收听历史/续听/免费听时计量都靠它。
                if self.isPlaying, Date().timeIntervalSince(self.lastReportAt) >= 15 {
                    self.lastReportAt = Date()
                    self.reportProgress(finished: false)
                    self.updateNowPlaying()
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.episodeFinished() }
        }
        statusCancellable = item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self, status == .failed,
                      self.player?.currentItem === item else { return }
                self.isPlaying = false
                self.errorMessage = "音频加载失败，点播放重试"
                self.updateNowPlaying()
            }
        fetchArtworkIfNeeded()
        updateNowPlaying()
    }

    private func episodeFinished() {
        reportProgress(finished: true)
        if sleepRemainingSec == -1 {
            setSleepTimer(minutes: nil)
            resetToStart()
            return
        }
        if hasNext {
            currentIndex += 1
            Task { await loadCurrent(resumeFromKernel: false) }
        } else {
            resetToStart()
        }
    }

    /// Terminal finish: rewind to 0 so the progress bar / lock screen don't
    /// sit at the end and pressing play restarts the episode.
    private func resetToStart() {
        player?.pause()
        player?.seek(to: .zero)
        isPlaying = false
        positionSec = 0
        updateNowPlaying()
    }

    private func teardownPlayer() {
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        statusCancellable?.cancel()
        statusCancellable = nil
        player?.pause()
        player = nil
    }

    private func reportProgress(finished: Bool) {
        guard let album, positionSec > 0 || finished else { return }
        let episode = currentEpisode
        Task {
            await CoreModeClient.shared.reportLiveAudioProgress(
                mode: "ximalaya", id: album.id,
                sessionId: session?.sessionId ?? "",
                episodeIndex: currentIndex,
                episodeId: episode?.id ?? "",
                ref: episode?.ref ?? Int64(episode?.id ?? "") ?? 0,
                positionSec: Int(positionSec),
                durationSec: Int(durationSec),
                finished: finished,
                card: album)
        }
    }

    // MARK: - 锁屏 / 远程命令

    private func configureRemoteCommandsIfNeeded() {
        guard !remoteConfigured else { return }
        remoteConfigured = true
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true
        center.skipForwardCommand.isEnabled = true
        center.skipForwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.isEnabled = true
        center.skipBackwardCommand.preferredIntervals = [15]

        center.playCommand.addTarget { [weak self] _ in
            guard AppAudioArbiter.currentOwnerSnapshot == .ximalayaAudio else { return .commandFailed }
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            guard AppAudioArbiter.currentOwnerSnapshot == .ximalayaAudio else { return .commandFailed }
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard AppAudioArbiter.currentOwnerSnapshot == .ximalayaAudio else { return .commandFailed }
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            guard AppAudioArbiter.currentOwnerSnapshot == .ximalayaAudio else { return .commandFailed }
            Task { @MainActor in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            guard AppAudioArbiter.currentOwnerSnapshot == .ximalayaAudio else { return .commandFailed }
            Task { @MainActor in self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard AppAudioArbiter.currentOwnerSnapshot == .ximalayaAudio,
                  let pos = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime
            else { return .commandFailed }
            Task { @MainActor in self?.seek(to: pos) }
            return .success
        }
        center.skipForwardCommand.addTarget { [weak self] _ in
            guard AppAudioArbiter.currentOwnerSnapshot == .ximalayaAudio else { return .commandFailed }
            Task { @MainActor in self?.skip(by: 15) }
            return .success
        }
        center.skipBackwardCommand.addTarget { [weak self] _ in
            guard AppAudioArbiter.currentOwnerSnapshot == .ximalayaAudio else { return .commandFailed }
            Task { @MainActor in self?.skip(by: -15) }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let album,
              AppAudioArbiter.shared.activeOwner == .ximalayaAudio else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: currentEpisode?.title ?? album.title ?? "喜马拉雅",
            MPMediaItemPropertyArtist: album.author ?? "",
            MPMediaItemPropertyAlbumTitle: album.title ?? "",
            MPMediaItemPropertyPlaybackDuration: max(1, durationSec),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: positionSec,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0.0
        ]
        if let artwork, artwork.url == (session?.cover ?? album.cover ?? "") {
            let image = artwork.image
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    private func fetchArtworkIfNeeded() {
        guard let cover = session?.cover ?? album?.cover, !cover.isEmpty,
              artwork?.url != cover else { return }
        let key = cover.hasPrefix("//") ? "https:" + cover : cover
        Task {
            guard let image = try? await CoverStore.shared.image(
                url: key, maxPixelSize: CoverPixels.hero) else { return }
            artwork = (cover, image)
            updateNowPlaying()
        }
    }
}

// MARK: - 迷你条（发现页喜马拉雅 / 音乐页听书频道共用同一条）

struct XimalayaMiniBar: View {
    @ObservedObject private var engine = XimalayaPlayerEngine.shared
    @State private var showFullPlayer = false

    var body: some View {
        if engine.hasSession, let album = engine.album {
            HStack(spacing: DS.Space.s10) {
                LiveAudioCover(url: album.cover, symbol: "headphones", cornerRadius: DS.Radius.sm)
                    .frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text(engine.currentEpisode?.title ?? album.title ?? "喜马拉雅")
                        .font(.stv(13, weight: .semibold))
                        .foregroundStyle(STVTheme.text)
                        .lineLimit(1)
                    Text(miniSubtitle(album: album))
                        .font(.stv(11))
                        .foregroundStyle(STVTheme.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if engine.isLoading {
                    DSSpinner(tint: STVTheme.accent)
                } else {
                    Button {
                        engine.togglePlayPause()
                    } label: {
                        Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                            .font(.stv(17, weight: .semibold))
                            .foregroundStyle(STVTheme.accent)
                            .frame(width: 38, height: 38)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(engine.isPlaying ? "暂停" : "播放")
                }
                Button {
                    engine.next()
                } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.stv(14, weight: .semibold))
                        .foregroundStyle(engine.hasNext ? STVTheme.text : STVTheme.tertiary)
                        .frame(width: 34, height: 38)
                }
                .buttonStyle(.plain)
                .disabled(!engine.hasNext)
                .accessibilityLabel("下一集")
                Button {
                    engine.stop()
                } label: {
                    Image(systemName: "xmark")
                        .font(.stv(12, weight: .bold))
                        .foregroundStyle(STVTheme.secondary)
                        .frame(width: 30, height: 38)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("停止播放")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                .stroke(STVTheme.glassBorder, lineWidth: 0.7))
            .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
            .onTapGesture { showFullPlayer = true }
            .sheet(isPresented: $showFullPlayer) {
                XimalayaNowPlayingView()
            }
        }
    }

    private func miniSubtitle(album: CoreMediaCard) -> String {
        if let error = engine.errorMessage { return error }
        let title = album.title ?? ""
        let clock = "\(liveAudioClock(Int(engine.positionSec))) / \(liveAudioClock(Int(engine.durationSec)))"
        return title.isEmpty ? clock : "\(title) · \(clock)"
    }
}

// MARK: - 全屏播放页

struct XimalayaNowPlayingView: View {
    @ObservedObject private var engine = XimalayaPlayerEngine.shared
    @Environment(\.dismiss) private var dismiss
    @State private var scrubbing: Double?

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                if let album = engine.album {
                    LiveAudioCover(url: album.cover, symbol: "headphones", cornerRadius: DS.Radius.lg)
                        .aspectRatio(DS.Poster.squareAspect, contentMode: .fit)
                        .frame(maxWidth: 300)
                        .shadow(color: .black.opacity(0.18), radius: 20, y: 10)
                    VStack(spacing: 5) {
                        Text(engine.currentEpisode?.title ?? album.title ?? "喜马拉雅")
                            .font(.stv(17, weight: .semibold))
                            .foregroundStyle(STVTheme.text)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                        Text([album.title, album.author].compactMap { $0 }
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.stv(13))
                            .foregroundStyle(STVTheme.secondary)
                            .lineLimit(1)
                        if engine.episodes.count > 1 {
                            Text("第 \(engine.currentIndex + 1) / \(engine.episodes.count) 集")
                                .font(.stv(12))
                                .foregroundStyle(STVTheme.tertiary)
                        }
                    }
                    .padding(.horizontal, 24)

                    if let error = engine.errorMessage {
                        Text(error)
                            .font(.stv(13))
                            .foregroundStyle(STVTheme.accentWarm)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }

                    progressBar
                    transportControls
                    secondaryControls
                } else {
                    DSEmptyState("没有正在播放的专辑", systemImage: "headphones")
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 18)
            .background(STVTheme.sheet.ignoresSafeArea())
            .navigationTitle("正在播放")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .presentationDetents([.fraction(0.8), .large])
    }

    private var progressBar: some View {
        VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { scrubbing ?? engine.positionSec },
                    set: { scrubbing = $0 }
                ),
                in: 0...max(1, engine.durationSec),
                onEditingChanged: { editing in
                    if !editing, let scrubbing {
                        engine.seek(to: scrubbing)
                        self.scrubbing = nil
                    }
                }
            )
            .tint(STVTheme.accent)
            HStack {
                Text(liveAudioClock(Int(scrubbing ?? engine.positionSec)))
                Spacer()
                Text(liveAudioClock(Int(engine.durationSec)))
            }
            .font(.stv(12).monospacedDigit())
            .foregroundStyle(STVTheme.secondary)
        }
        .padding(.horizontal, 28)
    }

    private var transportControls: some View {
        HStack(spacing: 26) {
            Button { engine.skip(by: -15) } label: {
                Image(systemName: "gobackward.15")
                    .font(.stv(24, weight: .medium))
            }
            .accessibilityLabel("后退 15 秒")
            Button { engine.previous() } label: {
                Image(systemName: "backward.end.fill")
                    .font(.stv(20, weight: .semibold))
                    .foregroundStyle(engine.hasPrevious || engine.positionSec > 5
                                     ? STVTheme.text : STVTheme.tertiary)
            }
            .disabled(!engine.hasPrevious && engine.positionSec <= 5)
            .accessibilityLabel("上一集")
            Button { engine.togglePlayPause() } label: {
                ZStack {
                    Circle().fill(STVTheme.accent).frame(width: 68, height: 68)
                    if engine.isLoading {
                        DSSpinner(tint: STVTheme.onAccent)
                    } else {
                        Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                            .font(.stv(24, weight: .semibold))
                            .foregroundStyle(STVTheme.onAccent)
                    }
                }
            }
            .accessibilityLabel(engine.isPlaying ? "暂停" : "播放")
            Button { engine.next() } label: {
                Image(systemName: "forward.end.fill")
                    .font(.stv(20, weight: .semibold))
                    .foregroundStyle(engine.hasNext ? STVTheme.text : STVTheme.tertiary)
            }
            .disabled(!engine.hasNext)
            .accessibilityLabel("下一集")
            Button { engine.skip(by: 15) } label: {
                Image(systemName: "goforward.15")
                    .font(.stv(24, weight: .medium))
            }
            .accessibilityLabel("前进 15 秒")
        }
        .foregroundStyle(STVTheme.text)
        .buttonStyle(.plain)
    }

    private var secondaryControls: some View {
        HStack(spacing: 12) {
            Menu {
                ForEach([Float(0.75), 1.0, 1.25, 1.5, 2.0], id: \.self) { value in
                    Button {
                        engine.rate = value
                    } label: {
                        if engine.rate == value {
                            Label(rateLabel(value), systemImage: "checkmark")
                        } else {
                            Text(rateLabel(value))
                        }
                    }
                }
            } label: {
                Label(rateLabel(engine.rate), systemImage: "gauge.with.dots.needle.33percent")
                    .font(.stv(13, weight: .semibold))
                    .foregroundStyle(STVTheme.text)
                    .padding(.horizontal, DS.Space.page)
                    .frame(height: 36)
                    .background(STVTheme.glass, in: Capsule())
            }
            Menu {
                Button("关闭") { engine.setSleepTimer(minutes: nil) }
                Button("本集播完停") { engine.setSleepTimer(minutes: -1) }
                ForEach([15, 30, 60], id: \.self) { minutes in
                    Button("\(minutes) 分钟后停") { engine.setSleepTimer(minutes: minutes) }
                }
            } label: {
                Label(sleepLabel, systemImage: "moon.zzz")
                    .font(.stv(13, weight: .semibold))
                    .foregroundStyle(engine.sleepRemainingSec == nil ? STVTheme.text : STVTheme.accent)
                    .padding(.horizontal, DS.Space.page)
                    .frame(height: 36)
                    .background(STVTheme.glass, in: Capsule())
            }
        }
    }

    private func rateLabel(_ value: Float) -> String {
        value == 1 ? "1.0x" : String(format: "%gx", value)
    }

    private var sleepLabel: String {
        guard let remaining = engine.sleepRemainingSec else { return "睡眠定时" }
        if remaining < 0 { return "本集后停" }
        return "\(liveAudioClock(remaining)) 后停"
    }
}
