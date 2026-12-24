import SwiftUI

/// 喜马拉雅专辑详情：简介 + 订阅 + 章节（声音）列表 + 继续收听。
///
/// detail 来自内核 ximalaya mode：routes 是选集（>200 集按 200 一组拆，
/// index 全局连续，这里拍平），resumeEpisodeIndex 是续听集，
/// canCollect/collected 是订阅态（interact collect 切换）。
/// 点集即播并连播后续集；播放状态在 XimalayaPlayerEngine 单例里，
/// 关掉详情页迷你条还在，音乐页听书频道与发现页共用同一引擎。
struct XimalayaAlbumView: View {
    let card: CoreMediaCard

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = XimalayaPlayerEngine.shared
    @State private var detail: LiveAudioDetail?
    @State private var loading = true
    @State private var loadError: String?
    @State private var subscribed = false
    @State private var subscribeBusy = false
    @State private var actionError: String?
    @State private var reversed = false

    private var episodes: [LiveAudioEpisode] { detail?.allEpisodes ?? [] }
    private var displayEpisodes: [LiveAudioEpisode] {
        reversed ? Array(episodes.reversed()) : episodes
    }
    private var isThisAlbumPlaying: Bool { player.album?.id == card.id }

    var body: some View {
        NavigationStack {
            Group {
                if loading && detail == nil {
                    DSSpinner(tint: STVTheme.accent)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let loadError, detail == nil {
                    DSEmptyState("专辑加载失败", systemImage: "headphones",
                                 message: loadError, actionTitle: "重试") {
                        Task { await load() }
                    }
                    .padding(.top, 40)
                } else {
                    content
                }
            }
            .background(STVTheme.sheet.ignoresSafeArea())
            .overlay(alignment: .bottom) {
                XimalayaMiniBar().padding(.bottom, 12)
            }
            .navigationTitle("专辑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .presentationDetents([.fraction(0.8), .large])
        .task { await load() }
        .accessibilityIdentifier("screen.ximalayaAlbum")
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if let description = detail?.description, !description.isEmpty {
                    Text(description)
                        .font(.stv(13))
                        .foregroundStyle(STVTheme.secondary)
                        .lineLimit(6)
                        .padding(.horizontal, DS.Space.page)
                }
                if let actionError {
                    Text(actionError)
                        .font(.stv(12))
                        .foregroundStyle(STVTheme.accentWarm)
                        .padding(.horizontal, DS.Space.page)
                }
                episodeHeader
                episodeList
            }
            .padding(.top, 14)
            .padding(.bottom, player.hasSession ? 110 : 40)
        }
        .scrollIndicators(.hidden)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: DS.Space.s14) {
            LiveAudioCover(url: detail?.card.cover ?? card.cover, symbol: "headphones")
                .dsPosterFrame(DS.Poster.standard)
            VStack(alignment: .leading, spacing: 6) {
                Text(detail?.card.title ?? card.title ?? "专辑")
                    .font(.stv(17, weight: .bold))
                    .foregroundStyle(STVTheme.text)
                    .lineLimit(3)
                if let author = detail?.card.author ?? card.author, !author.isEmpty {
                    Text(author)
                        .font(.stv(13))
                        .foregroundStyle(STVTheme.secondary)
                        .lineLimit(1)
                }
                if let tags = detail?.tags, !tags.isEmpty {
                    Text(tags.joined(separator: " · "))
                        .font(.stv(12))
                        .foregroundStyle(STVTheme.tertiary)
                        .lineLimit(2)
                }
                Spacer(minLength: 2)
                HStack(spacing: 8) {
                    Button {
                        playFromResume()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: isThisAlbumPlaying && player.isPlaying
                                  ? "pause.fill" : "play.fill")
                                .font(.stv(13, weight: .semibold))
                            Text(continueLabel)
                                .font(.stv(14, weight: .semibold))
                        }
                        .foregroundStyle(STVTheme.onAccent)
                        .padding(.horizontal, DS.Space.page)
                        .frame(height: 40)
                        .background(STVTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(episodes.isEmpty)

                    Button {
                        Task { await toggleSubscribe() }
                    } label: {
                        HStack(spacing: 5) {
                            if subscribeBusy { DSSpinner(tint: STVTheme.accent) }
                            Image(systemName: subscribed ? "checkmark" : "plus")
                                .font(.stv(12, weight: .bold))
                            Text(subscribed ? "已订阅" : "订阅")
                                .font(.stv(14, weight: .semibold))
                        }
                        .foregroundStyle(STVTheme.accent)
                        .padding(.horizontal, DS.Space.page)
                        .frame(height: 40)
                        .background(STVTheme.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(subscribeBusy)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Space.page)
    }

    private var continueLabel: String {
        if isThisAlbumPlaying {
            return player.isPlaying ? "暂停" : "继续播放"
        }
        if let resume = detail?.resumeEpisodeIndex, resume > 0 {
            return "继续听第 \(resume + 1) 集"
        }
        if let episode = card.episode, episode > 1 {
            return "继续听第 \(episode) 集"
        }
        return "开始收听"
    }

    private var episodeHeader: some View {
        HStack(spacing: 8) {
            Text("声音列表")
                .font(.stv(15, weight: .semibold))
                .foregroundStyle(STVTheme.text)
            Text("\(episodes.count) 集")
                .font(.stv(12))
                .foregroundStyle(STVTheme.tertiary)
            Spacer()
            Button {
                reversed.toggle()
                DS.tick()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.stv(11, weight: .semibold))
                    Text(reversed ? "倒序" : "正序")
                        .font(.stv(13, weight: .semibold))
                }
                .foregroundStyle(STVTheme.accent)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, DS.Space.page)
    }

    @ViewBuilder
    private var episodeList: some View {
        if episodes.isEmpty {
            DSEmptyState("这个专辑还没有声音", systemImage: "list.bullet",
                         message: "可能需要登录或专辑已下架。")
                .padding(.top, 20)
        } else {
            LazyVStack(spacing: 0) {
                ForEach(displayEpisodes) { episode in
                    Button {
                        DS.tick()
                        play(episode)
                    } label: {
                        episodeRow(episode)
                    }
                    .buttonStyle(.plain)
                    Divider()
                        .overlay(STVTheme.glassBorder)
                        .padding(.leading, 16)
                }
            }
        }
    }

    private func episodeRow(_ episode: LiveAudioEpisode) -> some View {
        let isCurrent = isThisAlbumPlaying && player.currentIndex == episode.index
        return HStack(spacing: 12) {
            ZStack {
                if isCurrent {
                    Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "pause.fill")
                        .font(.stv(13, weight: .semibold))
                        .foregroundStyle(STVTheme.accent)
                } else {
                    Text("\(episode.index + 1)")
                        .font(.stv(12).monospacedDigit())
                        .foregroundStyle(STVTheme.tertiary)
                }
            }
            .frame(width: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(episode.title ?? "第 \(episode.index + 1) 集")
                    .font(.stv(14, weight: isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? STVTheme.accent : STVTheme.text)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 6) {
                    if let duration = episode.durationSec, duration > 0 {
                        Text(liveAudioClock(duration))
                    }
                    if episode.isPaid {
                        Text("VIP")
                            .font(.stv(10, weight: .bold))
                            .foregroundStyle(STVTheme.accentWarm)
                    }
                }
                .font(.stv(11).monospacedDigit())
                .foregroundStyle(STVTheme.tertiary)
            }
            Spacer(minLength: 4)
            Image(systemName: "play.circle")
                .font(.stv(17, weight: .light))
                .foregroundStyle(STVTheme.tertiary)
        }
        .padding(.horizontal, DS.Space.page)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .background(isCurrent ? STVTheme.accentSoft.opacity(0.5) : Color.clear)
    }

    // MARK: 动作

    private func play(_ episode: LiveAudioEpisode) {
        if isThisAlbumPlaying && player.currentIndex == episode.index {
            player.togglePlayPause()
            return
        }
        player.play(album: detail?.card ?? card, episodes: episodes, startIndex: episode.index)
    }

    private func playFromResume() {
        if isThisAlbumPlaying {
            player.togglePlayPause()
            return
        }
        let start = detail?.resumeEpisodeIndex
            ?? card.episode.map { max(0, $0 - 1) }
            ?? 0
        player.play(album: detail?.card ?? card, episodes: episodes, startIndex: start)
    }

    private func toggleSubscribe() async {
        guard !subscribeBusy else { return }
        subscribeBusy = true
        actionError = nil
        do {
            let actions = try await CoreModeClient.shared.interact(
                mode: "ximalaya", id: card.id, authorId: "",
                action: "collect", on: !subscribed)
            subscribed = actions.collected ?? !subscribed
        } catch {
            if !error.isStaleAccount { actionError = liveAudioErrorText(error) }
        }
        subscribeBusy = false
    }

    private func load() async {
        loading = true
        loadError = nil
        do {
            let fetched = try await CoreModeClient.shared.liveAudioDetail("ximalaya", id: card.id)
            detail = fetched
            subscribed = fetched.collected ?? false
        } catch {
            if !error.isStaleAccount { loadError = liveAudioErrorText(error) }
        }
        loading = false
    }
}
