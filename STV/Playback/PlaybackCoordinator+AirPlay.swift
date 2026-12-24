import AVFoundation
import Foundation

// MARK: - AirPlay 投屏（E 流，与播放页 P1 的 F 流划界：只加本文件 + 工具栏按钮）
//
// 事实边界（不造假「能投」）：
//   - 只有 AVPlayer 能把视频交给 AirPlay 接收端；MPV 是本机 Metal 渲染，
//     选了 AirPlay 设备也只有声音过去。投屏前强制切 AVPlayer 并从原进度重开。
//   - 本地代理源（127.0.0.1 loopback，HLS 预缓冲/解密/TDLib 都走它）：
//     接收端在局域网里连不到手机的 loopback 地址，投过去必然黑屏。
//   - 自定义 header 源（Referer/UA/Cookie 鉴权）：接收端自己拉流时不会带
//     这些 header，片源会 403。
//   - 本地改写播放列表（resource loader 自定义 scheme / 带外密钥解密）：
//     接收端不认识本机 scheme 与密钥。
// 以上情况按钮不打开 RoutePicker 假装能投，而是明确说明原因；能投的源
// （直连 http(s) 无 header、本地文件）走真正的 AVRoutePickerView。
// `allowsExternalPlayback` 在 AVPlayerEngine 建 player 时显式打开。

/// 当前源为什么不能投屏（nil = 能投）。
enum AirPlayBlocker: Equatable {
    /// 还没开始播放 / 地址未就绪。
    case notReady
    /// MPV 引擎：可一键切系统播放器后投屏。
    case mpvEngine
    /// 本地代理（loopback）源。
    case localProxy
    /// 自定义 header 鉴权源。
    case customHeaders
    /// 本地改写/解密播放列表（自定义 scheme、带外密钥）。
    case localScheme

    var title: String {
        switch self {
        case .notReady: return "还不能投屏"
        case .mpvEngine: return "MPV 引擎不能投屏"
        case .localProxy: return "这个源不能投屏"
        case .customHeaders: return "这个源不能投屏"
        case .localScheme: return "这个源不能投屏"
        }
    }

    var message: String {
        switch self {
        case .notReady:
            return "等视频开始播放、画面出来后再点投屏。"
        case .mpvEngine:
            return "当前是 MPV 引擎（本机渲染），AirPlay 只能带走声音。切到系统播放器（AVPlayer）后才能把画面投到电视；切换会从当前进度继续。"
        case .localProxy:
            return "这个源经手机本地代理播放（预缓冲/解密），播放地址是手机自己的 127.0.0.1，电视连不到这个地址，投过去会黑屏。换一条直连线路或已下载的本地文件可以投屏；也可以用系统屏幕镜像。"
        case .customHeaders:
            return "这个源靠自定义请求头（Referer / UA / Cookie）鉴权，电视自己拉流时不会带这些头，片源会拒绝。换一条无需鉴权的线路可以投屏；也可以用系统屏幕镜像。"
        case .localScheme:
            return "这个源的播放列表/密钥由 App 在本机改写解密，电视不认识这种地址。换一条直连线路或已下载的本地文件可以投屏；也可以用系统屏幕镜像。"
        }
    }
}

extension AirPlayBlocker {
    /// 非协调器播放面（抖音流 / 详情内嵌预览）的纯判定：只有直连 http(s)
    /// 且无自定义 header 的源能投；loopback 代理源明示不可投，不假装能投。
    /// `ready=false`（还没开始播/会话未到）优先报未就绪，调用方若已知
    /// 必然走代理（如详情 HLS 预览）应直接传 `.localProxy` 覆盖。
    static func forStream(urlString: String?, headers: [String: String] = [:],
                          ready: Bool = true) -> AirPlayBlocker? {
        guard ready, let raw = urlString?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return .notReady }
        let text = raw.hasPrefix("//") ? "https:" + raw : raw
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased() else {
            return .notReady
        }
        if scheme == "file" { return nil }
        guard scheme == "http" || scheme == "https" else { return .localScheme }
        if let host = url.host?.lowercased(),
           host == "127.0.0.1" || host == "localhost" || host.hasSuffix(".localhost")
            || host == "::1" || host == "0.0.0.0" {
            return .localProxy
        }
        if !headers.isEmpty { return .customHeaders }
        return nil
    }
}

extension PlaybackCoordinator {

    /// 纯判定（可测）：内容层面的不可投原因优先于引擎——切了引擎也投不了
    /// 时不该先让人切引擎。
    static func airPlayBlocker(engineKind: PlayerEngineKind,
                               source: Source?,
                               stream: HGStream?,
                               ready: Bool) -> AirPlayBlocker? {
        guard ready, let source else { return .notReady }
        switch source {
        case .file:
            break // 本地文件 AVPlayer 可直接交给接收端
        case .direct(let url):
            if isLoopback(source) { return .localProxy }
            if let scheme = url.scheme?.lowercased(), scheme != "http", scheme != "https" {
                return .localScheme
            }
            if !(stream?.headers ?? [:]).isEmpty { return .customHeaders }
            if !(stream?.key ?? "").isEmpty { return .localScheme }
        case .remote(_, let headers):
            if isLoopback(source) { return .localProxy }
            if !headers.isEmpty || !(stream?.headers ?? [:]).isEmpty {
                return .customHeaders
            }
            if !(stream?.key ?? "").isEmpty { return .localScheme }
        case .stream(let loader, _):
            // resource loader 改写 scheme / 本机供钥，接收端无法复现。
            if !loader.headers.isEmpty { return .customHeaders }
            return .localScheme
        }
        if engineKind == .mpv { return .mpvEngine }
        return nil
    }

    /// 当前集的投屏判定（工具栏按钮据此决定露 RoutePicker 还是说明按钮）。
    var currentAirPlayBlocker: AirPlayBlocker? {
        let stream = current.flatMap { chosen[$0] }
        return Self.airPlayBlocker(
            engineKind: engineKind,
            source: openedSource,
            stream: stream,
            ready: readyIndex != nil && readyIndex == current)
    }

    /// 观察 `isExternalPlaybackActive` 同步 UI；投屏一激活就锁定 AVPlayer
    /// （后续集数/线路切换不许再选 MPV 把画面拽回手机），结束则解锁。
    func observeExternalPlayback() {
        av.player.allowsExternalPlayback = true
        guard externalPlaybackObservation == nil else { return }
        externalPlaybackObservation = av.player.observe(
            \.isExternalPlaybackActive, options: [.initial, .new]
        ) { [weak self] player, _ in
            let active = player.isExternalPlaybackActive
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.externalPlaybackActive != active {
                    self.externalPlaybackActive = active
                }
                if active {
                    self.airPlayForcedAVPlayer = true
                } else if self.airPlayForcedAVPlayer, !self.airPlaySwitchPending {
                    self.airPlayForcedAVPlayer = false
                }
            }
        }
    }

    /// MPV → 强制 AVPlayer：记进度、清引擎尝试记录、重开当前集。
    /// 返回后按钮变 RoutePicker，用户再点一次选设备（系统不允许程序化
    /// 打开 RoutePicker，不做假装已投屏）。
    func switchToAVPlayerForAirPlay() {
        guard let i = current, episodes.indices.contains(i) else { return }
        airPlayForcedAVPlayer = true
        airPlaySwitchPending = true
        observeExternalPlayback()
        let pos = max(0, seekHold?.target ?? engine.currentTime)
        if !isLive, pos > 0.05 { carryPosition = (i, pos) }
        attempts[i]?.engines = []
        activate(i)
        // 给重开留出窗口；窗口后若仍未投屏，解锁逻辑在 KVO 里接管。
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(30))
            self?.airPlaySwitchPending = false
            if self?.externalPlaybackActive == false {
                self?.airPlayForcedAVPlayer = false
            }
        }
    }
}
