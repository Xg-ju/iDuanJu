import SwiftUI

/// 小说 tab 的书库双入口：番茄书库 / 微信读书。
///
/// 与发现页阅读组是同一页面（`PlatformHomeView`），只是入口心智不同：
/// 发现页是平台浏览，这里是阅读。微信读书插件未装时先引导安装，
/// 不进空壳页。
struct NovelPlatformEntryRow: View {
    @ObservedObject private var status = DiscoverStatusStore.shared
    @State private var opening: DiscoverPlatform?
    @State private var installing: DiscoverPlatform?
    @State private var pendingOpen: DiscoverPlatform?

    private var entries: [DiscoverPlatform] {
        ["fanqie", "weread"].compactMap { DiscoverPlatform.find($0) }
    }

    var body: some View {
        HStack(spacing: 12) {
            ForEach(entries) { platform in
                Button {
                    DS.tick()
                    if status.isLinked && !status.isInstalled(platform) {
                        installing = platform
                    } else {
                        opening = platform
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: platform.symbol)
                            .font(.stv(17, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(platform.tint,
                                        in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(platform.id == "fanqie" ? "番茄书库" : platform.name)
                                .font(.stv(14, weight: .semibold))
                                .foregroundStyle(STVTheme.text)
                                .lineLimit(1)
                            Text(subtitle(platform))
                                .font(.stv(11)).foregroundStyle(STVTheme.tertiary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.stv(11, weight: .semibold))
                            .foregroundStyle(STVTheme.tertiary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .background(STVTheme.bgCard, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                        .stroke(STVTheme.borderSubtle, lineWidth: 0.7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("novel.platform.\(platform.id)")
            }
        }
        .task { await status.refresh() }
        .sheet(item: $opening) { platform in
            NovelPlatformPageSheet(platform: platform)
        }
        .sheet(item: $installing, onDismiss: {
            // 等市场 sheet 完全退场再打开平台页，避免链式呈现被吞。
            if let pending = pendingOpen {
                pendingOpen = nil
                opening = pending
            }
        }) { platform in
            PluginMarketplaceSheet(
                focusID: platform.mode,
                onInstalled: { _ in pendingOpen = platform },
                onOpen: { _ in pendingOpen = platform }
            )
        }
    }

    private func subtitle(_ platform: DiscoverPlatform) -> String {
        if !status.isLinked { return "内核未内置" }
        if !status.isInstalled(platform) { return "需安装插件" }
        return platform.subtitle
    }
}

/// 从小说 tab 打开的平台页：标题栏 + 与发现页同一套平台内容。
/// 详情 / 阅读器走现有路由（`Route.series`），与发现页完全一致。
private struct NovelPlatformPageSheet: View {
    let platform: DiscoverPlatform
    @Environment(\.dismiss) private var dismiss
    @StateObject private var search = PlatformSearchModel()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: platform.symbol)
                        .font(.stv(15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(platform.tint,
                                    in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(platform.name)
                            .font(.stv(16, weight: .bold)).foregroundStyle(STVTheme.text)
                        Text(platform.subtitle)
                            .font(.stv(11)).foregroundStyle(STVTheme.tertiary)
                    }
                    Spacer(minLength: 0)
                    Button {
                        DS.tick()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.stv(13, weight: .bold))
                            .foregroundStyle(STVTheme.secondary)
                            .frame(width: 32, height: 32)
                            .background(STVTheme.glass, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭")
                }
                .padding(.horizontal, DS.Space.page)
                .padding(.vertical, 10)
                PlatformHomeView(platform: platform, search: search, showsOwnSearch: true)
            }
            .background(STVTheme.bg.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .routes()
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
    }
}
