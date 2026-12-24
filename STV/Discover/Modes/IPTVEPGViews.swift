import SwiftUI

// MARK: - 节目单（EPG）状态文案与设置

enum IPTVEPGStatusText {
    static func label(_ status: IPTVEPGStore.Status, refreshing: Bool) -> String {
        switch status {
        case .notConfigured: return "节目单未接入"
        case .notLoaded: return "节目单未载入"
        case .loading: return "节目单载入中"
        case .ready: return refreshing ? "节目单更新中" : "节目单"
        case .failed: return "节目单载入失败"
        }
    }

    static func detail(_ status: IPTVEPGStore.Status, refreshing: Bool) -> String {
        switch status {
        case .notConfigured:
            return "这个源没有声明节目单地址。填入你自己的 XMLTV 地址后，频道卡和播放页会显示当前/下一节目。"
        case .notLoaded:
            return "已配置节目单地址，打开这个源或点刷新后载入。"
        case .loading:
            return "正在拉取并解析节目单…"
        case .ready(let fetchedAt, let channelCount):
            let stamp = Self.stamp.string(from: fetchedAt)
            return refreshing
                ? "已载入 \(channelCount) 个频道的节目单（\(stamp) 更新），正在后台刷新…"
                : "已载入 \(channelCount) 个频道的节目单，\(stamp) 更新。"
        case .failed(let message):
            return "载入失败：\(message)"
        }
    }

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter
    }()
}

/// 节目单设置：查看 m3u 头声明的地址、手填/清除 XMLTV 地址、手动刷新。
/// App 不内置任何 EPG 地址，这里填的和列表声明的都只存在本机。
struct IPTVEPGSettingsSheet: View {
    let sourceID: String

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = IPTVStore.shared
    @ObservedObject private var epg = IPTVEPGStore.shared
    @State private var manualText = ""
    @State private var loaded = false
    @State private var errorMessage: String?

    private var source: IPTVSource? {
        store.sources.first { $0.id == sourceID }
    }

    var body: some View {
        AppModalContainer("节目单", subtitle: "XMLTV 格式；地址来自你的 m3u 列表声明或手动填写，App 不内置节目单源。") {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.s14) {
                    if let source {
                        statusCard(source)
                        manualField(source)
                        headerURLs(source)
                    } else {
                        DSEmptyState("源不存在", systemImage: "tv",
                                     message: "这个直播源已被删除。")
                    }
                }
                .padding(.horizontal, DS.Space.page)
                .padding(.top, 6)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
        }
        .dsSheetChrome([.fraction(0.64), .large])
        .onAppear {
            guard !loaded else { return }
            loaded = true
            manualText = source?.manualEPGURL ?? ""
            if let source { epg.loadIfNeeded(source) }
        }
        .accessibilityIdentifier("screen.iptvEPG")
    }

    private func statusCard(_ source: IPTVSource) -> some View {
        let status = epg.status(for: source)
        let refreshing = epg.refreshing.contains(source.id)
        return HStack(spacing: 12) {
            Image(systemName: "calendar")
                .font(.stv(15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(STVTheme.accent.opacity(status == .notConfigured ? 0.45 : 1),
                            in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(IPTVEPGStatusText.label(status, refreshing: refreshing))
                    .font(.stv(15, weight: .semibold))
                    .foregroundStyle(STVTheme.text)
                Text(IPTVEPGStatusText.detail(status, refreshing: refreshing))
                    .font(.stv(12))
                    .foregroundStyle(STVTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            if status == .loading || refreshing {
                DSSpinner(tint: STVTheme.accent)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .dsCard(DS.Radius.lg)
    }

    private func manualField(_ source: IPTVSource) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("手动节目单地址（可选）")
                .font(.stv(14, weight: .semibold))
                .foregroundStyle(STVTheme.text)
            TextField("XMLTV 地址（http/https，可 .xml.gz）", text: $manualText)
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
                .accessibilityIdentifier("iptv.epg.manualURL")
            Text("填了就优先用它；清除保存则回落到 m3u 头声明的地址。")
                .font(.stv(12))
                .foregroundStyle(STVTheme.tertiary)
            if let errorMessage {
                Text(errorMessage)
                    .font(.stv(13))
                    .foregroundStyle(STVTheme.accentWarm)
            }
            HStack(spacing: DS.Space.s10) {
                Button {
                    save(source)
                } label: {
                    Text("保存并载入")
                        .font(.stv(15, weight: .semibold))
                        .foregroundStyle(STVTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(STVTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("iptv.epg.save")
                if !IPTVEPGStore.effectiveURLs(for: source).isEmpty {
                    Button {
                        DS.tick()
                        errorMessage = nil
                        Task { await epg.load(source, force: true) }
                    } label: {
                        Text("刷新")
                            .font(.stv(15, weight: .semibold))
                            .foregroundStyle(STVTheme.accent)
                            .padding(.horizontal, 20)
                            .frame(height: 46)
                            .background(STVTheme.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("iptv.epg.refresh")
                }
            }
        }
    }

    @ViewBuilder
    private func headerURLs(_ source: IPTVSource) -> some View {
        if let urls = source.epgURLs, !urls.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("m3u 列表声明的节目单地址")
                    .font(.stv(14, weight: .semibold))
                    .foregroundStyle(STVTheme.text)
                ForEach(urls, id: \.self) { url in
                    Text(url)
                        .font(.stv(12))
                        .foregroundStyle(STVTheme.tertiary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            }
        }
    }

    private func save(_ source: IPTVSource) {
        DS.tick()
        let trimmed = manualText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, IPTVEPGMeta.normalizedEPGURL(trimmed) == nil {
            errorMessage = "地址无效，请确认是 http(s) 的 XMLTV 地址。"
            return
        }
        errorMessage = nil
        store.setManualEPGURL(id: source.id, urlString: trimmed.isEmpty ? nil : trimmed)
        if let updated = self.source {
            Task { await epg.load(updated, force: true) }
        }
    }
}
