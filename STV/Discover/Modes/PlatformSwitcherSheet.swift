import SwiftUI

/// 平台切换 sheet：按内容形态分组（视频 / 直播 / 阅读 / 图文 / 听），
/// 常用置顶，每行带状态灯与登录态。
///
/// 两个状态不直接进入：插件未装 → 引导去插件市场安装（装好直接进入）；
/// 需代理且未配 → 先弹代理设置（保存或「仍然进入」后进入）。
/// 其余状态（含未登录、内核未内置）照常进入，页面内有对应空态。
struct PlatformSwitcherSheet: View {
    let currentID: String
    var onSelect: (DiscoverPlatform) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var status = DiscoverStatusStore.shared
    @State private var marketFocusID: String?
    @State private var showMarket = false
    @State private var proxyFor: DiscoverPlatform?
    @State private var loginFor: DiscoverPlatform?
    @State private var showProxySettings = false
    @State private var pendingSelect: DiscoverPlatform?

    /// 全部行：静态目录 + 已装动态插件 + 市场官方未装插件（占位引导行）。
    private var platforms: [DiscoverPlatform] {
        var seen = Set<String>()
        var out: [DiscoverPlatform] = []
        for platform in DiscoverPlatform.all + DiscoverPlatform.dynamic {
            if seen.insert(platform.id).inserted { out.append(platform) }
        }
        for plugin in status.market where plugin.official == true && !plugin.isInstalled {
            if seen.insert(plugin.id).inserted {
                out.append(DiscoverPlatform.placeholder(from: plugin))
            }
        }
        return out
    }

    private func grouped(_ form: DiscoverForm) -> [DiscoverPlatform] {
        platforms.filter { $0.form == form }
    }

    var body: some View {
        AppModalContainer(
            title: "切换平台",
            cancelTitle: nil,
            confirmTitle: "完成",
            onConfirm: { dismiss() }
        ) {
            VStack(alignment: .leading, spacing: 18) {
                if !status.isLinked {
                    notice("内核未内置：平台内容暂时打不开，先看看都有哪些。")
                }
                recentsRow
                ForEach(DiscoverForm.allCases, id: \.self) { form in
                    let rows = grouped(form)
                    if !rows.isEmpty {
                        section(form: form, rows: rows)
                    }
                }
                footerRows
            }
            .padding(.horizontal, DS.Space.page)
            .padding(.top, 14)
        }
        .presentationDetents([.large])
        .task { await status.refresh() }
        .sheet(isPresented: $showMarket, onDismiss: {
            // 装好直接进入该平台：等市场 sheet 退场后再切换+关闭本 sheet。
            if let pending = pendingSelect {
                pendingSelect = nil
                select(pending)
            }
        }) {
            PluginMarketplaceSheet(
                focusID: marketFocusID,
                onInstalled: { id in
                    pendingSelect = DiscoverPlatform.find(id)
                },
                onOpen: { platform in pendingSelect = platform }
            )
        }
        .sheet(item: $proxyFor) { platform in
            CoreProxySettingsSheet(
                onSaved: { _ in select(platform) },
                forPlatform: platform
            )
        }
        .sheet(item: $loginFor) { platform in
            CoreLoginSheet(platform: platform)
                .onDisappear { Task { await status.refresh() } }
        }
        .accessibilityIdentifier("screen.platformSwitcher")
    }

    // MARK: Sections

    private var recentsRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("常用", symbol: "clock.arrow.circlepath")
            HStack(spacing: 8) {
                ForEach(PlatformRecents.platforms()) { platform in
                    Button {
                        DS.tick()
                        tap(platform)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: platform.symbol).font(.stv(12, weight: .semibold))
                            Text(platform.name).font(.stv(13, weight: .medium))
                        }
                        .foregroundStyle(platform.id == currentID ? STVTheme.accent : STVTheme.text)
                        .padding(.horizontal, 12)
                        .frame(height: DS.Metric.chipHeight)
                        .background(platform.id == currentID ? STVTheme.accentSoft : STVTheme.glass,
                                    in: Capsule())
                        .overlay(Capsule().stroke(
                            platform.id == currentID ? STVTheme.accentLine : STVTheme.glassBorder,
                            lineWidth: 0.7))
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func section(form: DiscoverForm, rows: [DiscoverPlatform]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(form.title, symbol: form.symbol)
            VStack(spacing: 0) {
                ForEach(rows) { platform in
                    if platform.id != rows.first?.id {
                        Rectangle().fill(STVTheme.divider).frame(height: 0.6)
                            .padding(.leading, 52)
                    }
                    row(platform)
                }
            }
            .background(STVTheme.bgCard, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                .stroke(STVTheme.borderSubtle, lineWidth: 0.7))
        }
    }

    private func sectionTitle(_ title: String, symbol: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.stv(12, weight: .semibold))
                .foregroundStyle(STVTheme.accent)
            Text(title).font(.stv(13, weight: .bold)).foregroundStyle(STVTheme.text)
        }
        .accessibilityAddTraits(.isHeader)
    }

    private func row(_ platform: DiscoverPlatform) -> some View {
        let state = status.state(platform.mode)
        let info = status.info(platform.mode)
        let installed = status.isInstalled(platform)
        return HStack(spacing: 12) {
            Button {
                DS.tick()
                tap(platform)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: platform.symbol)
                        .font(.stv(16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(platform.tint.opacity(installed ? 1 : 0.45),
                                    in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(platform.name)
                                .font(.stv(15, weight: .semibold))
                                .foregroundStyle(STVTheme.text)
                                .lineLimit(1)
                            if platform.id == currentID {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.stv(13)).foregroundStyle(STVTheme.accent)
                            }
                            if platform.requiresProxy {
                                Text("需代理")
                                    .font(.stv(10, weight: .medium))
                                    .foregroundStyle(STVTheme.accentWarm)
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(STVTheme.warmSoft, in: Capsule())
                            }
                        }
                        Text(platform.subtitle)
                            .font(.stv(12)).foregroundStyle(STVTheme.tertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            trailing(platform, state: state, info: info, installed: installed)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .accessibilityIdentifier("switcher.platform.\(platform.id)")
    }

    @ViewBuilder
    private func trailing(_ platform: DiscoverPlatform, state: DiscoverStatusStore.State,
                          info: CoreModeInfo?, installed: Bool) -> some View {
        if status.isLinked && !installed {
            Button {
                DS.tick()
                marketFocusID = platform.mode
                showMarket = true
            } label: {
                Text("安装")
                    .font(.stv(12, weight: .semibold))
                    .foregroundStyle(STVTheme.onAccent)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(STVTheme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("安装\(platform.name)插件")
        } else {
            VStack(alignment: .trailing, spacing: 3) {
                HStack(spacing: 4) {
                    Circle().fill(state.color).frame(width: 6, height: 6)
                    Text(state.text)
                        .font(.stv(11)).foregroundStyle(STVTheme.tertiary)
                        .lineLimit(1)
                }
                loginTrailing(platform, info: info)
            }
        }
    }

    @ViewBuilder
    private func loginTrailing(_ platform: DiscoverPlatform, info: CoreModeInfo?) -> some View {
        if info?.signedIn == true {
            Text("已登录").font(.stv(11)).foregroundStyle(STVTheme.ok)
        } else if platform.supportsCookieLogin && status.isLinked {
            Button {
                DS.tick()
                loginFor = platform
            } label: {
                Text("去登录")
                    .font(.stv(11, weight: .semibold))
                    .foregroundStyle(STVTheme.accent)
            }
            .buttonStyle(.plain)
        } else if info?.needsLogin == true {
            Text("需登录").font(.stv(11)).foregroundStyle(STVTheme.tertiary)
        }
    }

    private var footerRows: some View {
        VStack(spacing: 0) {
            footerRow(icon: "shippingbox.fill", title: "插件市场",
                      subtitle: marketSubtitle) {
                marketFocusID = nil
                showMarket = true
            }
            Rectangle().fill(STVTheme.divider).frame(height: 0.6).padding(.leading, 52)
            footerRow(icon: "network", title: "代理设置",
                      subtitle: proxySubtitle) {
                proxyFor = nil
                // 复用 proxyFor 的 sheet 需要平台；无平台时用哨兵走同一入口。
                showProxySettings = true
            }
        }
        .background(STVTheme.bgCard, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
            .stroke(STVTheme.borderSubtle, lineWidth: 0.7))
        .sheet(isPresented: $showProxySettings) {
            CoreProxySettingsSheet()
        }
    }

    private var marketSubtitle: String {
        if !status.isLinked { return "内核未内置" }
        let installed = status.market.filter(\.isInstalled).count
        return status.market.isEmpty ? "小红书 / 知乎等插件在这里装"
            : "已装 \(installed) 个 · 共 \(status.market.count) 个"
    }

    private var proxySubtitle: String {
        guard status.isLinked else { return "内核未内置" }
        guard let proxy = status.proxyUrl else { return "TikTok / YouTube 需要" }
        if proxy.isEmpty { return "未设置 · TikTok / YouTube 需要" }
        if let host = URL(string: proxy)?.host {
            let port = URL(string: proxy)?.port.map { ":\($0)" } ?? ""
            return "已设置 \(host)\(port)"
        }
        return "已设置"
    }

    private func footerRow(icon: String, title: String, subtitle: String,
                           action: @escaping () -> Void) -> some View {
        Button {
            DS.tick()
            action()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.stv(16, weight: .semibold))
                    .foregroundStyle(STVTheme.accent)
                    .frame(width: 40, height: 40)
                    .background(STVTheme.accentSoft,
                                in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.stv(15, weight: .semibold)).foregroundStyle(STVTheme.text)
                    Text(subtitle).font(.stv(12)).foregroundStyle(STVTheme.tertiary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.stv(12, weight: .semibold)).foregroundStyle(STVTheme.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func notice(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "minus.circle").font(.stv(13)).foregroundStyle(STVTheme.tertiary)
            Text(text).font(.stv(12)).foregroundStyle(STVTheme.secondary)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
    }

    // MARK: Tap routing

    private func tap(_ platform: DiscoverPlatform) {
        if status.isLinked && !status.isInstalled(platform) {
            marketFocusID = platform.mode
            showMarket = true
            return
        }
        if platform.requiresProxy && status.isLinked
            && (status.proxyUrl ?? "").isEmpty && status.proxyUrl != nil {
            proxyFor = platform
            return
        }
        select(platform)
    }

    private func select(_ platform: DiscoverPlatform) {
        onSelect(platform)
        dismiss()
    }
}
