import SwiftUI
import UniformTypeIdentifiers

/// 电视直播（发现页「直播」组）：用户自备 m3u 列表的频道网格。
///
/// 合规：不内置、不推荐任何直播源——没导入时只有导入引导，频道全部
/// 来自用户粘贴 / 链接 / 文件。播放复用现有播放器（`PlayerScreen` +
/// 直播频道骨架，见 `IPTVPlayback`），不在这里另造播放页。
struct IPTVHomeView: View {
    @Environment(\.layoutMetrics) private var layout
    @ObservedObject private var store = IPTVStore.shared
    @State private var selectedSourceID: String?
    @State private var filter: Filter = .all
    @State private var keyword = ""
    @State private var rows: [Int] = []
    @State private var showImport = false
    @State private var showSources = false
    @State private var playing: Playing?

    private enum Filter: Hashable {
        case all
        case favorites
        case group(String)
    }

    private struct Playing: Identifiable {
        let source: IPTVSource
        let startIndex: Int
        var id: String { source.id + "#" + String(startIndex) }
    }

    private var source: IPTVSource? {
        if let selectedSourceID,
           let hit = store.sources.first(where: { $0.id == selectedSourceID }) {
            return hit
        }
        return store.sources.first
    }

    var body: some View {
        Group {
            if store.sources.isEmpty {
                emptyState
            } else if let source {
                content(source)
            }
        }
        .background(STVTheme.bg.ignoresSafeArea())
        .onAppear {
            if selectedSourceID == nil {
                selectedSourceID = store.selectedSourceID ?? store.sources.first?.id
            }
            store.refreshFavorites()
            refilter()
        }
        .compatOnChange(of: selectedSourceID) { id in
            store.selectedSourceID = id
            filter = .all
            refilter()
        }
        .compatOnChange(of: filter) { refilter() }
        .compatOnChange(of: keyword) { refilter() }
        .compatOnChange(of: store.sources) { _ in refilter() }
        .compatOnChange(of: store.favorites) { _ in
            if filter == .favorites { refilter() }
        }
        .sheet(isPresented: $showImport) {
            IPTVImportSheet { imported in
                selectedSourceID = imported.id
                filter = .all
                keyword = ""
            }
        }
        .sheet(isPresented: $showSources) {
            IPTVSourcesSheet(
                selectedSourceID: $selectedSourceID,
                onAdd: {
                    showSources = false
                    // 等管理 sheet 退场再开导入，避免两个 sheet 打架。
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        showImport = true
                    }
                }
            )
        }
        .fullScreenCover(item: $playing, onDismiss: {
            // 播放器频道面板里改过的收藏同步回网格。
            store.refreshFavorites()
            refilter()
        }) { item in
            PlayerScreen(series: IPTVPlayback.series(for: item.source),
                         startIndex: item.startIndex,
                         detail: IPTVPlayback.detail(for: item.source),
                         resolve: IPTVPlayback.resolver(for: item.source))
        }
        .accessibilityIdentifier("screen.iptv")
    }

    // MARK: 空态（无内置源，只有导入引导）

    private var emptyState: some View {
        ScrollView {
            VStack(spacing: 16) {
                DSEmptyState("暂无直播源", systemImage: "tv",
                             message: "这里不内置任何直播源。导入你自己的 m3u 频道列表（粘贴、链接或文件）后，频道会出现在这里。")
                Button {
                    DS.tick()
                    showImport = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus")
                        Text("导入 m3u 列表")
                    }
                    .font(.stv(15, weight: .semibold))
                    .foregroundStyle(STVTheme.onAccent)
                    .padding(.horizontal, 22)
                    .frame(height: DS.Metric.pillButtonHeight)
                    .background(STVTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("iptv.import.empty")
                Text("列表只保存在本机，播放时设备直连列表里的地址。")
                    .font(.stv(12))
                    .foregroundStyle(STVTheme.tertiary)
            }
            .padding(.top, 60)
            .padding(.bottom, 120)
        }
        .scrollIndicators(.hidden)
    }

    // MARK: 内容

    private func content(_ source: IPTVSource) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                toolbar(source)
                LiveAudioSearchField(placeholder: "搜频道",
                                     keyword: $keyword,
                                     onSubmit: {},
                                     onClear: {})
                    .padding(.horizontal, 16)
                filterBar(source)
                grid(source)
            }
            .padding(.bottom, 120)
        }
        .scrollIndicators(.hidden)
    }

    private func toolbar(_ source: IPTVSource) -> some View {
        HStack(spacing: 8) {
            if store.sources.count > 1 {
                Menu {
                    ForEach(store.sources) { item in
                        Button {
                            selectedSourceID = item.id
                        } label: {
                            if item.id == source.id {
                                Label(item.name, systemImage: "checkmark")
                            } else {
                                Text(item.name)
                            }
                        }
                    }
                } label: {
                    AdaptiveChip(leadingSymbol: "tv", symbolSize: 14,
                                 horizontalPadding: 14, height: DS.Metric.menuHeight) {
                        Text(source.name)
                            .font(.stv(14, weight: .semibold))
                            .foregroundStyle(STVTheme.text)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.stv(10, weight: .bold))
                            .foregroundStyle(STVTheme.tertiary)
                    }
                }
                .accessibilityIdentifier("iptv.sourcePicker")
            } else {
                Text(source.name)
                    .font(.stv(15, weight: .semibold))
                    .foregroundStyle(STVTheme.text)
                    .lineLimit(1)
            }
            Text("\(source.channels.count) 个频道")
                .font(.stv(12))
                .foregroundStyle(STVTheme.tertiary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 4)
            Button {
                DS.tick()
                showImport = true
            } label: {
                Image(systemName: "plus")
                    .font(.stv(15, weight: .semibold))
                    .foregroundStyle(STVTheme.accent)
                    .frame(width: 40, height: 40)
                    .background(STVTheme.accentSoft, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("导入直播源")
            .accessibilityIdentifier("iptv.import")
            Button {
                DS.tick()
                showSources = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.stv(15, weight: .semibold))
                    .foregroundStyle(STVTheme.accent)
                    .frame(width: 40, height: 40)
                    .background(STVTheme.accentSoft, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("源管理")
            .accessibilityIdentifier("iptv.sources")
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    private func filterBar(_ source: IPTVSource) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip("全部", active: filter == .all) { filter = .all }
                filterChip("收藏", symbol: "star.fill", active: filter == .favorites) {
                    filter = .favorites
                }
                ForEach(source.groups, id: \.self) { group in
                    filterChip(group, active: filter == .group(group)) {
                        filter = .group(group)
                    }
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
    }

    private func filterChip(_ title: String, symbol: String? = nil,
                            active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            DS.tick()
            action()
        } label: {
            AdaptiveChip(active: active, leadingSymbol: symbol, symbolSize: 12) {
                Text(title)
                    .font(.stv(14, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? STVTheme.accent : STVTheme.text)
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func grid(_ source: IPTVSource) -> some View {
        // 切源 / 刷新后 refilter 还没跑的那一帧，旧索引可能越界，先过滤。
        let safeRows = rows.filter { source.channels.indices.contains($0) }
        if safeRows.isEmpty {
            DSEmptyState(filter == .favorites ? "暂无收藏频道" : "没有匹配的频道",
                         systemImage: filter == .favorites ? "star" : "magnifyingglass",
                         message: filter == .favorites
                            ? "在频道卡片上点星标，或播放时在播放器里收藏。"
                            : "换个关键词或分组试试。")
                .padding(.top, 40)
        } else {
            LazyVGrid(columns: layout.wideGridItems(spacing: 12), spacing: 16) {
                ForEach(safeRows, id: \.self) { index in
                    let channel = source.channels[index]
                    IPTVChannelCard(
                        channel: channel,
                        isFavorite: store.isFavorite(channel: channel),
                        onPlay: {
                            DS.tick()
                            playing = Playing(source: source, startIndex: index)
                        },
                        onToggleFavorite: {
                            DS.tick()
                            store.toggleFavorite(channel: channel)
                        }
                    )
                }
            }
            .padding(.horizontal, layout.pagePadding)
        }
    }

    private func refilter() {
        guard let source else {
            rows = []
            return
        }
        let query = keyword.trimmingCharacters(in: .whitespaces)
        rows = source.channels.indices.filter { index in
            let channel = source.channels[index]
            if !query.isEmpty,
               !channel.name.localizedCaseInsensitiveContains(query),
               !channel.group.localizedCaseInsensitiveContains(query) {
                return false
            }
            switch filter {
            case .all: return true
            case .favorites: return store.isFavorite(channel: channel)
            case .group(let group): return channel.group == group
            }
        }
    }
}

/// 频道卡：台标 + 名称 + 分组/线路数，星标收藏。
private struct IPTVChannelCard: View {
    let channel: IPTVChannel
    let isFavorite: Bool
    var onPlay: () -> Void
    var onToggleFavorite: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: onPlay) {
                VStack(alignment: .leading, spacing: 7) {
                    LiveAudioCover(url: channel.logo, symbol: "tv")
                        .aspectRatio(DS.Poster.wideAspect, contentMode: .fit)
                    Text(channel.name)
                        .font(.stv(14, weight: .semibold))
                        .foregroundStyle(STVTheme.text)
                        .lineLimit(1)
                    Text(channel.urls.count > 1
                         ? "\(channel.group) · \(channel.urls.count) 条线路"
                         : channel.group)
                        .font(.stv(12))
                        .foregroundStyle(STVTheme.secondary)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(channel.name)
            .accessibilityHint("播放频道")
            Button(action: onToggleFavorite) {
                Image(systemName: isFavorite ? "star.fill" : "star")
                    .font(.stv(13, weight: .semibold))
                    .foregroundStyle(isFavorite ? STVTheme.accentWarm : .white)
                    .frame(width: 30, height: 30)
                    .background(Color.black.opacity(0.45), in: Circle())
            }
            .buttonStyle(.plain)
            .padding(6)
            .accessibilityLabel(isFavorite ? "取消收藏\(channel.name)" : "收藏\(channel.name)")
        }
    }
}

// MARK: - 导入

/// 导入 m3u：粘贴 / 链接 / 文件三选一。名称可选（留空自动取名）。
struct IPTVImportSheet: View {
    var onImported: (IPTVSource) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = IPTVStore.shared
    @State private var mode: Mode = .paste
    @State private var name = ""
    @State private var pasteText = ""
    @State private var urlText = ""
    @State private var busy = false
    @State private var errorMessage: String?

    private enum Mode: Hashable {
        case paste, url, file
    }

    var body: some View {
        DSSheet("导入直播源", subtitle: "只导入你自己的 m3u 频道列表，App 不提供任何直播源。") {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    SegmentedTabs(items: [.paste, .url, .file], selection: $mode,
                                  label: {
                                      switch $0 {
                                      case .paste: return "粘贴"
                                      case .url: return "链接"
                                      case .file: return "文件"
                                      }
                                  },
                                  idPrefix: "iptv.import.mode")
                    TextField("名称（可选）", text: $name)
                        .font(.stv(14))
                        .foregroundStyle(STVTheme.text)
                        .padding(.horizontal, 12)
                        .frame(height: 44)
                        .background(STVTheme.glass,
                                    in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                            .stroke(STVTheme.glassBorder, lineWidth: 0.7))
                    switch mode {
                    case .paste:
                        DSTextEditor(placeholder: "粘贴 m3u 内容（#EXTM3U 开头）…",
                                     text: $pasteText, mono: true)
                            .frame(minHeight: 180)
                    case .url:
                        TextField("m3u 列表链接（http/https）", text: $urlText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .font(.stv(14))
                            .foregroundStyle(STVTheme.text)
                            .padding(.horizontal, 12)
                            .frame(height: 44)
                            .background(STVTheme.glass,
                                        in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                                .stroke(STVTheme.glassBorder, lineWidth: 0.7))
                        Text("链接会存下来，之后可在源管理里一键刷新频道表。")
                            .font(.stv(12))
                            .foregroundStyle(STVTheme.tertiary)
                    case .file:
                        Text("从文件 App 选择 .m3u / .m3u8 / .txt 频道列表文件。")
                            .font(.stv(13))
                            .foregroundStyle(STVTheme.secondary)
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.stv(13))
                            .foregroundStyle(STVTheme.accentWarm)
                    }
                    Button {
                        Task { await submit() }
                    } label: {
                        HStack(spacing: 8) {
                            if busy { DSSpinner(tint: STVTheme.onAccent) }
                            Text(busy ? "正在导入…" : (mode == .file ? "选择文件导入" : "导入"))
                                .font(.stv(16, weight: .semibold))
                        }
                        .foregroundStyle(STVTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(STVTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(busy || !canSubmit)
                    .opacity(canSubmit || busy ? 1 : 0.5)
                    .accessibilityIdentifier("iptv.import.submit")
                }
                .padding(.horizontal, DS.Space.page)
                .padding(.top, 6)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
        }
        .dsSheetChrome([.medium, .large])
        .accessibilityIdentifier("screen.iptvImport")
    }

    private var canSubmit: Bool {
        switch mode {
        case .paste: return !pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .url: return !urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .file: return true
        }
    }

    private func submit() async {
        guard !busy else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            let source: IPTVSource
            switch mode {
            case .paste:
                let channels = try IPTVParser.parse(pasteText)
                source = store.addSource(name: displayName(fallback: "粘贴的列表"),
                                         kind: .paste, urlString: nil, channels: channels)
            case .url:
                let urlString = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
                let channels = try await IPTVStore.fetchChannels(urlString: urlString)
                source = store.addSource(
                    name: displayName(fallback: M3UImport.name(fromURL: urlString) ?? "订阅列表"),
                    kind: .url, urlString: urlString, channels: channels)
            case .file:
                let urls = await SystemFilePicker.pick(
                    types: [.plainText, .text, .data, .item])
                guard let url = urls.first else { return }
                let file = try SystemFilePicker.readAndClean(url, maxBytes: 10 * 1024 * 1024)
                let text = try IPTVParser.decode(file.data)
                let channels = try IPTVParser.parse(text)
                let base = (file.name as NSString).deletingPathExtension
                source = store.addSource(name: displayName(fallback: base.isEmpty ? "文件列表" : base),
                                         kind: .file, urlString: nil, channels: channels)
            }
            onImported(source)
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
        }
    }

    private func displayName(fallback: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? fallback : trimmed
    }
}

// MARK: - 源管理

/// 源管理：切换当前源、刷新订阅、重命名、删除、新增。
struct IPTVSourcesSheet: View {
    @Binding var selectedSourceID: String?
    var onAdd: () -> Void

    @ObservedObject private var store = IPTVStore.shared
    @State private var refreshingID: String?
    @State private var errorMessage: String?
    @State private var pendingDelete: IPTVSource?
    @State private var renaming: IPTVSource?
    @State private var renameText = ""

    var body: some View {
        DSSheet("源管理", subtitle: "直播源只存在本机；收藏按频道名保存，删源后重新导入仍在。") {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.stv(13))
                            .foregroundStyle(STVTheme.accentWarm)
                    }
                    ForEach(store.sources) { source in
                        row(source)
                    }
                    Button {
                        DS.tick()
                        onAdd()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "plus")
                            Text("导入新源")
                        }
                        .font(.stv(15, weight: .semibold))
                        .foregroundStyle(STVTheme.accent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(STVTheme.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("iptv.sources.add")
                }
                .padding(.horizontal, DS.Space.page)
                .padding(.top, 6)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
        }
        .dsSheetChrome([.medium, .large])
        .alert("删除这个源？", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )) {
            Button("取消", role: .cancel) { pendingDelete = nil }
            Button("删除", role: .destructive) {
                if let pendingDelete {
                    if selectedSourceID == pendingDelete.id {
                        selectedSourceID = store.sources.first { $0.id != pendingDelete.id }?.id
                    }
                    store.removeSource(id: pendingDelete.id)
                }
                pendingDelete = nil
            }
        } message: {
            Text("「\(pendingDelete?.name ?? "")」的 \(pendingDelete?.channels.count ?? 0) 个频道会被移除。")
        }
        .alert("重命名", isPresented: Binding(
            get: { renaming != nil },
            set: { if !$0 { renaming = nil } }
        )) {
            TextField("名称", text: $renameText)
            Button("取消", role: .cancel) { renaming = nil }
            Button("保存") {
                if let renaming {
                    store.renameSource(id: renaming.id, name: renameText)
                }
                renaming = nil
            }
        }
        .accessibilityIdentifier("screen.iptvSources")
    }

    private func row(_ source: IPTVSource) -> some View {
        HStack(spacing: 12) {
            Button {
                DS.tick()
                selectedSourceID = source.id
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "tv")
                        .font(.stv(16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(STVTheme.accent.opacity(source.id == selectedSourceID ? 1 : 0.45),
                                    in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(source.name)
                                .font(.stv(15, weight: .semibold))
                                .foregroundStyle(STVTheme.text)
                                .lineLimit(1)
                            if source.id == selectedSourceID {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.stv(13))
                                    .foregroundStyle(STVTheme.accent)
                            }
                        }
                        Text("\(source.kind.label) · \(source.channels.count) 个频道 · \(source.groups.count) 个分组")
                            .font(.stv(12))
                            .foregroundStyle(STVTheme.tertiary)
                            .lineLimit(1)
                        if let urlString = source.urlString {
                            Text(urlString)
                                .font(.stv(11))
                                .foregroundStyle(STVTheme.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Menu {
                if source.kind == .url {
                    Button {
                        Task { await refresh(source) }
                    } label: {
                        Label("刷新频道表", systemImage: "arrow.clockwise")
                    }
                }
                Button {
                    renameText = source.name
                    renaming = source
                } label: {
                    Label("重命名", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    pendingDelete = source
                } label: {
                    Label("删除", systemImage: "trash")
                }
            } label: {
                if refreshingID == source.id {
                    DSSpinner(tint: STVTheme.accent)
                        .frame(width: 36, height: 36)
                } else {
                    Image(systemName: "ellipsis.circle")
                        .font(.stv(18))
                        .foregroundStyle(STVTheme.secondary)
                        .frame(width: 36, height: 36)
                }
            }
            .accessibilityLabel("\(source.name)的操作")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .dsCard(DS.Radius.lg)
    }

    private func refresh(_ source: IPTVSource) async {
        guard refreshingID == nil else { return }
        refreshingID = source.id
        errorMessage = nil
        do {
            try await store.refreshSource(id: source.id)
        } catch {
            errorMessage = "刷新「\(source.name)」失败："
                + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
        refreshingID = nil
    }
}
