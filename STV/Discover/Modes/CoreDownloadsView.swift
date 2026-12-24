import AVFoundation
import AVKit
import SwiftUI

// MARK: - 内核离线下载（抖音/红果/B站/喜马拉雅等模式共用）
//
// 任务由 MyDouyin 内核在后台下载到 App 容器（downloads.go），本页只做
// 列表/进度/取消/重试/删除/离线播放；单文件完成件还能存相册或系统分享
// （存文件），HLS 分片包只能在本 App 播放并明确标注，不假装能导出。

/// 下载管理页里的内核分区内容（外壳由调用方给）。
struct CoreDownloadsSection: View {
    /// 操作结果提示交给页面层 toast（分区在滚动区内，自己挂 toast 会跟着滚）。
    var onMessage: (String) -> Void = { _ in }
    @ObservedObject private var store = CoreDownloadsStore.shared
    @State private var playing: PlayingBox?
    @State private var deleting: CoreDownloadItem?
    @State private var busyJobIds: Set<String> = []

    private struct PlayingBox: Identifiable {
        var url: URL
        var title: String
        var id: String { url.absoluteString }
    }

    var body: some View {
        Group {
            if let loadError = store.loadError, store.items.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("离线下载暂时打不开：\(loadError)")
                        .dsFont(12.5, relativeTo: .caption)
                        .foregroundStyle(STVTheme.secondary)
                    Button {
                        Task { await store.refresh() }
                    } label: {
                        MiniButtonLabel(title: "重试")
                    }
                    .buttonStyle(PressScale())
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                .dsCard(DS.Radius.lg)
            } else if store.items.isEmpty {
                Text(store.loading
                     ? "正在读取下载列表…"
                     : "还没有离线下载。在抖音视频的「更多」里点「下载视频」，或长按其他平台的卡片选择下载，进度会出现在这里。")
                    .dsFont(12, relativeTo: .caption)
                    .foregroundStyle(STVTheme.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(store.items.enumerated()), id: \.element.identity) { index, item in
                        row(item)
                        if index < store.items.count - 1 {
                            Hairline().padding(.leading, 72)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                .dsCard(DS.Radius.lg)
            }
        }
        .task { store.loadIfNeeded() }
        .sheet(item: $playing) { box in
            CoreDownloadPlayerView(url: box.url, title: box.title)
        }
        .dsConfirm("删除这个下载？",
                   isPresented: Binding(get: { deleting != nil },
                                        set: { if !$0 { deleting = nil } }),
                   message: deleting.map { "\($0.displayTitle)（文件会一并删除）" },
                   confirm: "删除") {
            if let item = deleting {
                run(item, done: "已删除") { try await store.delete(item) }
            }
            deleting = nil
        }
    }

    private func row(_ item: CoreDownloadItem) -> some View {
        HStack(spacing: 12) {
            CoverView(url: item.cover ?? "", corner: DS.Radius.sm,
                      maxPixelSize: CoverPixels.thumb)
                .dsPosterFrame(DS.Poster.thumb)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(item.displayTitle)
                        .dsFont(15, .semibold, relativeTo: .subheadline)
                        .foregroundStyle(STVTheme.text)
                        .lineLimit(1)
                    Text(item.sourceLabel)
                        .font(.stv(10.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(STVTheme.accent.opacity(0.9), in: Capsule())
                        .lineLimit(1)
                }
                Text(item.statusText)
                    .dsFont(12, relativeTo: .caption)
                    .foregroundStyle(item.phase == .failed && item.status != "canceled"
                                     ? DSTone.danger : STVTheme.secondary)
                    .lineLimit(2)
                if item.phase == .active {
                    DSProgressBar(value: item.clampedProgress)
                }
            }
            Spacer(minLength: 0)
            actions(item)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .accessibilityIdentifier("downloads.core.\(item.identity)")
    }

    @ViewBuilder
    private func actions(_ item: CoreDownloadItem) -> some View {
        let busy = item.jobId.map { busyJobIds.contains($0) } ?? false
        HStack(spacing: 2) {
            switch item.phase {
            case .active:
                iconButton("xmark.circle", label: "取消下载", busy: busy) {
                    run(item, done: "已取消下载") { try await store.cancel(item) }
                }
            case .failed:
                iconButton("arrow.clockwise.circle", label: "重新下载", busy: busy) {
                    run(item, done: "已重新开始下载") { try await store.retry(item) }
                }
                iconButton("trash", label: "删除下载", tint: DSTone.danger, busy: busy) {
                    deleting = item
                }
            case .completed:
                iconButton("play.circle.fill", label: "离线播放", busy: busy) {
                    play(item)
                }
                Menu {
                    if item.localFileURL != nil, !item.isAudio {
                        Button {
                            saveToPhotos(item)
                        } label: {
                            Label("保存到相册", systemImage: "photo.badge.arrow.down")
                        }
                    }
                    if item.localFileURL != nil {
                        Button {
                            if let url = item.localFileURL {
                                Task { await SystemFilePicker.shareFile(url) }
                            }
                        } label: {
                            Label("分享 / 存到文件", systemImage: "square.and.arrow.up")
                        }
                    }
                    Button(role: .destructive) {
                        deleting = item
                    } label: {
                        Label("删除下载", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.stv(20))
                        .foregroundStyle(STVTheme.secondary)
                        .frame(width: 40, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("更多操作")
            }
        }
    }

    private func iconButton(_ symbol: String, label: String,
                            tint: Color = STVTheme.accent, busy: Bool,
                            action: @escaping () -> Void) -> some View {
        Button {
            DS.tick()
            action()
        } label: {
            if busy {
                ProgressView().frame(width: 40, height: 44)
            } else {
                Image(systemName: symbol)
                    .font(.stv(20))
                    .foregroundStyle(tint)
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(PressScale())
        .disabled(busy)
        .accessibilityLabel(label)
    }

    /// 离线播放：优先容器内单文件；HLS 分片包走内核本机服务地址（带 token）。
    private func play(_ item: CoreDownloadItem) {
        if let url = item.localFileURL {
            playing = PlayingBox(url: url, title: item.displayTitle)
            return
        }
        Task {
            if let raw = item.fileUrl, !raw.isEmpty,
               let resolved = await CoreModeClient.shared.absoluteCoreURL(raw),
               let url = URL(string: resolved) {
                playing = PlayingBox(url: url, title: item.displayTitle)
            } else {
                onMessage("这个下载的文件找不到了，删掉重新下载试试")
            }
        }
    }

    private func saveToPhotos(_ item: CoreDownloadItem) {
        guard let url = item.localFileURL else {
            onMessage("这个下载是分片包，没有单文件可存相册")
            return
        }
        Task {
            do {
                try await TGDownloads.saveToPhotos(url, video: true)
                onMessage("已保存到相册")
            } catch {
                onMessage("保存到相册失败：\(error.localizedDescription)")
            }
        }
    }

    private func run(_ item: CoreDownloadItem, done: String,
                     _ action: @escaping () async throws -> Void) {
        let jobId = item.jobId ?? item.identity
        guard !busyJobIds.contains(jobId) else { return }
        busyJobIds.insert(jobId)
        Task {
            defer { busyJobIds.remove(jobId) }
            do {
                try await action()
                onMessage(done)
            } catch {
                if !error.isStaleAccount {
                    onMessage("操作失败：\(CoreDownloadsStore.message(for: error))")
                }
            }
        }
    }
}

/// 抖音流「更多 → 下载管理」打开的整页 sheet（与下载管理页同一分区）。
struct CoreDownloadsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var message: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                CoreDownloadsSection { message = $0 }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 16)
            }
            .dsToast($message)
            .background(STVTheme.bg.ignoresSafeArea())
            .navigationTitle("离线下载")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .accessibilityIdentifier("screen.coreDownloads")
    }
}

/// 离线播放器：系统控件（进度/全屏/倍速齐全），播本地文件或内核分片包。
private struct CoreDownloadPlayerView: View {
    let url: URL
    let title: String
    @State private var player: AVPlayer?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let player {
                    VideoPlayer(player: player)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .task {
            let player = AVPlayer(url: url)
            self.player = player
            player.play()
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }
}
