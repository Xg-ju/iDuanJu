import SwiftUI

// MARK: - 聚合直播 / 喜马拉雅共用小组件（阶段 C-2）
//
// 命名统一 LiveAudio 前缀，避免与并行任务的新文件重名。只用现有 DS/STVTheme
// token，不引入新设计语言。

/// 内核不可用时的整页降级：未内置 / 启动失败 / 内核里没有这个 mode。
/// 不白屏、不假装有内容，给重试（重试会重新走 MyDouyinCoreRuntime.info()）。
struct LiveAudioKernelGate: View {
    let modeName: String
    var message: String
    var retry: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "antenna.radiowaves.left.and.right.slash")
                .font(.stv(34, weight: .light))
                .foregroundStyle(STVTheme.tertiary)
            Text("\(modeName)暂时打不开")
                .font(.stv(17, weight: .semibold))
                .foregroundStyle(STVTheme.text)
            Text(message)
                .font(.stv(13))
                .foregroundStyle(STVTheme.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button {
                DS.tick()
                retry()
            } label: {
                Text("重试")
                    .font(.stv(15, weight: .semibold))
                    .foregroundStyle(STVTheme.onAccent)
                    .padding(.horizontal, 28)
                    .frame(height: 42)
                    .background(STVTheme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 60)
    }
}

/// 封面图：内核给的 cover 已是本机图片代理地址（带 token），AsyncImage 直连即可。
struct LiveAudioCover: View {
    let url: String?
    var symbol: String = "photo"
    var cornerRadius: CGFloat = DS.Radius.md

    var body: some View {
        GeometryReader { geo in
            ZStack {
                STVTheme.glass
                if let url, let parsed = URL(string: url), !url.isEmpty {
                    AsyncImage(url: parsed) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFill()
                        default:
                            placeholder
                        }
                    }
                } else {
                    placeholder
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var placeholder: some View {
        Image(systemName: symbol)
            .font(.stv(22, weight: .light))
            .foregroundStyle(STVTheme.tertiary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 横滑频道 chip 条（直播频道 / 喜马拉雅频道共用）。
struct LiveAudioChannelBar: View {
    let channels: [CoreChannelTab]
    let selectedId: String?
    var onSelect: (CoreChannelTab) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(channels, id: \.id) { channel in
                    let active = channel.id == selectedId
                    Button {
                        DS.tick()
                        onSelect(channel)
                    } label: {
                        AdaptiveChip(active: active) {
                            Text(channel.title)
                                .font(.stv(14, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? STVTheme.accent : STVTheme.text)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
    }
}

/// 内核 feed 返回的筛选组（喜马拉雅分类/排序/榜单、首页 tab）渲染成 chip 条。
/// 一组一行；选中值由调用方持有，拼成 `key=value&…` 的 filter 串回传内核。
struct LiveAudioFilterBar: View {
    let groups: [CoreFilterGroup]
    let selection: [String: String]
    var onSelect: (String, String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(groups, id: \.key) { group in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Text(group.label)
                            .font(.stv(12, weight: .semibold))
                            .foregroundStyle(STVTheme.tertiary)
                        ForEach(group.options ?? [], id: \.value) { option in
                            let active = (selection[group.key] ?? "") == option.value
                            Button {
                                DS.tick()
                                onSelect(group.key, option.value)
                            } label: {
                                AdaptiveChip(active: active) {
                                    Text(option.label)
                                        .font(.stv(13, weight: active ? .semibold : .regular))
                                        .foregroundStyle(active ? STVTheme.accent : STVTheme.text)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .scrollIndicators(.hidden)
            }
        }
    }
}

/// 页内搜索框（直播搜房间 / 喜马拉雅搜专辑）。发现页顶栏对这两个平台不画搜索，
/// 各自页面里带，避免顶栏搜索语义和页面内容对不上。
struct LiveAudioSearchField: View {
    let placeholder: String
    @Binding var keyword: String
    var onSubmit: () -> Void
    var onClear: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.stv(14, weight: .semibold))
                .foregroundStyle(STVTheme.tertiary)
            TextField(placeholder, text: $keyword)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.stv(15))
                .foregroundStyle(STVTheme.text)
                .submitLabel(.search)
                .onSubmit(onSubmit)
            if !keyword.isEmpty {
                Button {
                    keyword = ""
                    onClear()
                    DS.tick()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(STVTheme.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(STVTheme.glass, in: Capsule())
        .overlay(Capsule().stroke(STVTheme.glassBorder, lineWidth: 0.7))
    }
}

/// 秒数 → `12:34` / `1:02:03`。
func liveAudioClock(_ seconds: Int) -> String {
    let s = max(0, seconds)
    if s >= 3600 {
        return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }
    return String(format: "%d:%02d", s / 60, s % 60)
}

/// 错误文案：内核错误原样展示（need_login / unsupported 等都有人话 message）。
func liveAudioErrorText(_ error: Error) -> String {
    (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
}

/// 内核可用性预检结果：两个页面进门先查，查不过就整页降级而不是转圈到超时。
enum LiveAudioKernelState: Equatable {
    case checking
    case ready
    case unavailable(String)
}

/// 查内核是否内置、能否启动、且包含指定 mode。mode 不存在时 modeInfo 返回 nil。
func liveAudioCheckKernel(mode: String, modeName: String) async -> LiveAudioKernelState {
    guard MyDouyinCoreBuiltin.isLinked else {
        return .unavailable("抖音内核未内置，\(modeName)需要内核提供内容。先跑一遍「Build core + IPA」把 MyDouyinCore.xcframework 编出来再打包。")
    }
    do {
        _ = try await MyDouyinCoreRuntime.shared.info()
    } catch {
        return .unavailable(liveAudioErrorText(error))
    }
    do {
        guard try await CoreModeClient.shared.modeInfo(mode) != nil else {
            return .unavailable("当前内核里没有 \(mode) 模式（\(modeName)），升级内核后再试。")
        }
    } catch {
        return .unavailable("连不上本机内核：\(liveAudioErrorText(error))")
    }
    return .ready
}
