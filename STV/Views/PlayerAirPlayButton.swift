import AVFoundation
import AVKit
import SwiftUI
import UIKit

/// 视频 RoutePicker：与音乐的 `MusicRoutePickerButton` 同模式，区别是
/// `prioritizesVideoDevices = true`（优先列电视/Apple TV 这类视频设备）。
struct VideoRoutePickerButton: UIViewRepresentable {
    var tint: UIColor = .white
    var activeTint: UIColor = UIColor(STVTheme.accent)
    var prioritizesVideo: Bool = true

    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = tint
        v.activeTintColor = activeTint
        v.prioritizesVideoDevices = prioritizesVideo
        v.setContentHuggingPriority(.required, for: .horizontal)
        v.setContentHuggingPriority(.required, for: .vertical)
        v.accessibilityLabel = "投屏"
        v.accessibilityIdentifier = "player.airplay"
        return v
    }

    func updateUIView(_ v: AVRoutePickerView, context: Context) {
        v.tintColor = tint
        v.activeTintColor = activeTint
    }

    @available(iOS 16.0, *)
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: AVRoutePickerView,
                      context: Context) -> CGSize? {
        CGSize(width: 44, height: 40)
    }
}

/// 播放页工具栏的投屏入口（E 流唯一接入点，竖/横屏各放一个）：
/// 能投时是真正的 RoutePicker；不能投时是同图标按钮，点开说明原因
/// （MPV 可一键切系统播放器），不打开选择器假装能投。
struct PlayerAirPlayButton: View {
    @ObservedObject var co: PlaybackCoordinator
    var onOSD: (String) -> Void = { _ in }

    @State private var blocker: AirPlayBlocker?
    @State private var wasExternalActive = false

    var body: some View {
        Group {
            if co.currentAirPlayBlocker == nil || co.externalPlaybackActive {
                VideoRoutePickerButton(
                    tint: co.externalPlaybackActive ? UIColor(STVTheme.accent) : .white)
                    .frame(width: 44, height: 40)
                    .accessibilityLabel(co.externalPlaybackActive ? "正在投屏" : "投屏")
                    .accessibilityIdentifier("player.airplay")
            } else {
                Button {
                    blocker = co.currentAirPlayBlocker
                } label: {
                    Image(systemName: "airplayvideo")
                        .font(.stv(17, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 44, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScale())
                .accessibilityLabel("投屏")
                .accessibilityIdentifier("player.airplay")
            }
        }
        .task { co.observeExternalPlayback() }
        .onChange(of: co.externalPlaybackActive) { active in
            if active, !wasExternalActive {
                onOSD("已投屏到电视")
            } else if !active, wasExternalActive {
                onOSD("投屏已结束")
            }
            wasExternalActive = active
        }
        .dsDialog(blocker?.title ?? "投屏",
                  isPresented: Binding(get: { blocker != nil },
                                       set: { if !$0 { blocker = nil } }),
                  message: blocker?.message) {
            if blocker == .mpvEngine {
                return [
                    .primary("切到系统播放器", disabled: { false }) {
                        co.switchToAVPlayerForAirPlay()
                        onOSD("已切到系统播放器，画面恢复后再点投屏选电视")
                    },
                    .cancel()
                ]
            }
            return [.primary("知道了", disabled: { false }) {}]
        }
    }
}


/// 非协调器播放面（抖音流 / 详情内嵌预览）的投屏入口：能投时是真正的
/// RoutePicker；代理源/header 源/未就绪时是同图标按钮，点开明示原因，
/// 不打开选择器假装能投。`circle` 样式与抖音「弹」开关、详情控件同形。
struct StreamAirPlayButton: View {
    var blocker: AirPlayBlocker?
    var circle: Bool = false
    var circleSize: CGFloat = 38
    var video: Bool = true
    var identifier: String = "stream.airplay"

    @State private var shownBlocker: AirPlayBlocker?

    var body: some View {
        Group {
            if blocker == nil {
                VideoRoutePickerButton(prioritizesVideo: video)
                    .frame(width: circle ? circleSize : 44, height: circle ? circleSize : 40)
                    .background { if circle { circleBackground } }
                    .accessibilityLabel("投屏")
                    .accessibilityIdentifier(identifier)
            } else {
                Button {
                    shownBlocker = blocker
                } label: {
                    Image(systemName: video ? "airplayvideo" : "airplayaudio")
                        .font(.stv(circle ? 15 : 17, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: circle ? circleSize : 44, height: circle ? circleSize : 40)
                        .background { if circle { circleBackground } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("投屏")
                .accessibilityIdentifier(identifier)
            }
        }
        .dsDialog(shownBlocker?.title ?? "投屏",
                  isPresented: Binding(get: { shownBlocker != nil },
                                       set: { if !$0 { shownBlocker = nil } }),
                  message: shownBlocker?.message) {
            [.primary("知道了", disabled: { false }) {}]
        }
    }

    private var circleBackground: some View {
        ZStack {
            Circle().fill(.black.opacity(0.38))
            Circle().stroke(.white.opacity(0.35), lineWidth: 0.8)
        }
    }
}
