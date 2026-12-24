import SwiftUI

/// 插件市场：内核 `plugins/market` 的列表 / 安装 / 更新 / 删除。
///
/// 装好的插件立刻成为一个 mode，回到发现页就是形态分组里的一个入口；
/// 小红书 / 知乎这类未装平台的引导安装也落到这里（`focusID` 高亮那一行）。
struct PluginMarketplaceSheet: View {
    /// 从未装平台引导进来时要高亮的插件 id。
    var focusID: String? = nil
    /// 安装成功后回调插件 id（切换 sheet 据此直接进入该平台）。
    var onInstalled: ((String) -> Void)? = nil
    /// 点已装插件的「打开」时回调。
    var onOpen: ((DiscoverPlatform) -> Void)? = nil
    /// 更新/删除后回调（不关页；入口页据此刷新内容，不触发跳转）。
    var onChanged: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var status = DiscoverStatusStore.shared
    @State private var keyword = ""
    @State private var busyID: String?
    @State private var error: String?
    @State private var notice: String?
    @State private var removing: CoreMarketPlugin?
    @State private var loadedOnce = false

    private var linked: Bool { MyDouyinCoreBuiltin.isLinked }

    private var filtered: [CoreMarketPlugin] {
        let term = keyword.trimmingCharacters(in: .whitespaces).lowercased()
        let base = status.market
        let matched = term.isEmpty ? base : base.filter {
            $0.displayName.lowercased().contains(term)
                || ($0.description ?? "").lowercased().contains(term)
                || $0.id.lowercased().contains(term)
        }
        // 引导进来的那一行置顶，其次已装，最后按名字。
        return matched.sorted { a, b in
            if (a.id == focusID) != (b.id == focusID) { return a.id == focusID }
            if a.isInstalled != b.isInstalled { return a.isInstalled }
            return a.displayName < b.displayName
        }
    }

    var body: some View {
        AppModalContainer(
            title: "插件市场",
            cancelTitle: nil,
            confirmTitle: "完成",
            onConfirm: { dismiss() }
        ) {
            VStack(alignment: .leading, spacing: 14) {
                Text("插件装好后会成为发现页里的一个平台入口，按视频 / 直播 / 阅读 / 图文 / 听分组。")
                    .font(.stv(12)).foregroundStyle(STVTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !linked {
                    emptyState(icon: "minus.circle",
                               title: "内核未内置",
                               message: "插件市场由内核提供；当前构建没有内置内核，暂时装不了插件。")
                } else if !loadedOnce && status.market.isEmpty {
                    HStack(spacing: 8) {
                        DSSpinner(tint: STVTheme.accent)
                        Text("正在拉取插件市场…").font(.stv(13)).foregroundStyle(STVTheme.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                } else if status.market.isEmpty {
                    emptyState(icon: "shippingbox",
                               title: "市场暂时没有插件",
                               message: error ?? "拉不到市场列表，检查网络或代理后重试。")
                    retryButton
                } else {
                    searchField
                    if let error {
                        Text(error).font(.stv(12)).foregroundStyle(STVTheme.accentWarm)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let notice {
                        Text(notice).font(.stv(12)).foregroundStyle(STVTheme.success)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if filtered.isEmpty {
                        emptyState(icon: "magnifyingglass",
                                   title: "没有找到插件",
                                   message: "换一个关键词试试。")
                    } else {
                        ForEach(filtered) { plugin in
                            row(plugin)
                        }
                    }
                }
            }
            .padding(.horizontal, DS.Space.page)
            .padding(.top, 14)
        }
        .presentationDetents([.large])
        .task {
            await status.refresh()
            loadedOnce = true
        }
        .dsConfirm("删除「\(removing?.displayName ?? "")」？",
                   isPresented: Binding(get: { removing != nil },
                                        set: { if !$0 { removing = nil } }),
                   message: "删除后发现页里这个平台入口会消失，登录状态与本地数据由内核保留，重新安装可恢复。",
                   confirm: "删除") {
            if let plugin = removing { remove(plugin) }
            removing = nil
        }
        .accessibilityIdentifier("screen.pluginMarket")
    }

    // MARK: Rows

    private func row(_ plugin: CoreMarketPlugin) -> some View {
        let (form, kind) = DiscoverPlatform.formAndKind(
            group: plugin.group, capabilities: plugin.capabilities, layout: nil, isVertical: nil)
        let tint = Color(accentHex: plugin.accentColor) ?? STVTheme.accent
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: kind.symbol)
                .font(.stv(18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(tint, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(plugin.displayName)
                        .font(.stv(15, weight: .semibold)).foregroundStyle(STVTheme.text)
                        .lineLimit(1)
                    if plugin.official == true {
                        Text("官方")
                            .font(.stv(10, weight: .semibold))
                            .foregroundStyle(STVTheme.accent)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(STVTheme.accentSoft, in: Capsule())
                    }
                    Text(form.title)
                        .font(.stv(10, weight: .medium))
                        .foregroundStyle(STVTheme.tertiary)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(STVTheme.glass, in: Capsule())
                }
                if let description = plugin.description, !description.isEmpty {
                    Text(description)
                        .font(.stv(12)).foregroundStyle(STVTheme.secondary)
                        .lineLimit(2)
                }
                Text(versionLine(plugin))
                    .font(.stv(11)).foregroundStyle(STVTheme.tertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            actionButton(plugin)
        }
        .padding(12)
        .background(STVTheme.bgCard, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
            .stroke(plugin.id == focusID ? STVTheme.accentLine : STVTheme.borderSubtle,
                    lineWidth: plugin.id == focusID ? 1.2 : 0.7))
        .contextMenu {
            if plugin.isInstalled {
                Button(role: .destructive) {
                    removing = plugin
                } label: {
                    Label("删除插件", systemImage: "trash")
                }
            }
        }
        .accessibilityIdentifier("market.plugin.\(plugin.id)")
    }

    private func versionLine(_ plugin: CoreMarketPlugin) -> String {
        var parts: [String] = []
        if let version = plugin.version, !version.isEmpty { parts.append("v\(version)") }
        if let installed = plugin.installedVersion, !installed.isEmpty,
           plugin.hasUpdate {
            parts.append("已装 v\(installed)")
        }
        if let author = plugin.author, !author.isEmpty { parts.append(author) }
        return parts.joined(separator: " · ")
    }

    /// 已装插件的动作全部显式露出（清单二节 28：删除不能只藏在长按里，
    /// 有更新也不能挡住打开）：打开 + 更新（有更新时）+ 删除图标按钮。
    /// 长按菜单保留作快捷方式，但不是唯一入口。
    @ViewBuilder
    private func actionButton(_ plugin: CoreMarketPlugin) -> some View {
        if busyID == plugin.id {
            DSSpinner(tint: STVTheme.accent)
                .frame(width: 64, height: 32)
        } else if plugin.isInstalled {
            VStack(alignment: .trailing, spacing: 6) {
                HStack(spacing: 6) {
                    pillButton("打开", filled: false) { open(plugin) }
                        .accessibilityIdentifier("market.open.\(plugin.id)")
                    deleteButton(plugin)
                }
                if plugin.hasUpdate {
                    pillButton("更新", filled: true) { install(plugin) }
                        .accessibilityIdentifier("market.update.\(plugin.id)")
                }
            }
        } else {
            pillButton("安装", filled: true) { install(plugin) }
                .accessibilityIdentifier("market.install.\(plugin.id)")
        }
    }

    private func deleteButton(_ plugin: CoreMarketPlugin) -> some View {
        Button {
            DS.tick()
            removing = plugin
        } label: {
            Image(systemName: "trash")
                .font(.stv(13, weight: .medium))
                .foregroundStyle(STVTheme.accentWarm)
                .frame(width: 32, height: 32)
                .background(STVTheme.accentWarm.opacity(0.12), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(busyID != nil)
        .accessibilityLabel("删除插件 \(plugin.displayName)")
        .accessibilityIdentifier("market.delete.\(plugin.id)")
    }

    private func pillButton(_ title: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            DS.tick()
            action()
        } label: {
            Text(title)
                .font(.stv(13, weight: .semibold))
                .foregroundStyle(filled ? STVTheme.onAccent : STVTheme.accent)
                .frame(width: 64, height: 32)
                .background(filled ? STVTheme.accent : STVTheme.accentSoft, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(busyID != nil)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.stv(14, weight: .semibold)).foregroundStyle(STVTheme.tertiary)
            TextField("搜插件", text: $keyword)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.stv(14)).foregroundStyle(STVTheme.text)
            if !keyword.isEmpty {
                Button {
                    keyword = ""
                    DS.tick()
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(STVTheme.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(STVTheme.glass, in: Capsule())
        .overlay(Capsule().stroke(STVTheme.glassBorder, lineWidth: 0.7))
    }

    private var retryButton: some View {
        Button {
            DS.tick()
            Task { await status.refresh() }
        } label: {
            Text("重试")
                .font(.stv(14, weight: .semibold))
                .foregroundStyle(STVTheme.accent)
                .frame(maxWidth: .infinity).frame(height: 42)
                .background(STVTheme.accentSoft, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func emptyState(icon: String, title: String, message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.stv(28)).foregroundStyle(STVTheme.tertiary)
            Text(title).font(.stv(15, weight: .semibold)).foregroundStyle(STVTheme.text)
            Text(message).font(.stv(12)).foregroundStyle(STVTheme.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    // MARK: Actions

    private func open(_ plugin: CoreMarketPlugin) {
        guard let onOpen else { return }
        let platform = DiscoverPlatform.find(plugin.id)
            ?? DiscoverPlatform.placeholder(from: plugin)
        onOpen(platform)
        dismiss()
    }

    private func install(_ plugin: CoreMarketPlugin) {
        guard busyID == nil else { return }
        let wasUpdate = plugin.hasUpdate
        busyID = plugin.id
        error = nil
        notice = nil
        Task {
            do {
                try await CoreModeClient.shared.installMarketPlugin(plugin.id)
                await status.refresh()
                await MainActor.run {
                    busyID = nil
                    if wasUpdate {
                        // 更新不关市场页：用户可能还要继续更新/打开别的插件。
                        notice = "「\(plugin.displayName)」已更新。"
                        onChanged?()
                    } else if let onInstalled {
                        onInstalled(plugin.id)
                        dismiss()
                    }
                }
            } catch {
                await MainActor.run {
                    busyID = nil
                    self.error = "安装「\(plugin.displayName)」失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
                }
            }
        }
    }

    private func remove(_ plugin: CoreMarketPlugin) {
        guard busyID == nil else { return }
        busyID = plugin.id
        error = nil
        notice = nil
        Task {
            do {
                try await CoreModeClient.shared.removePlugin(plugin.id)
                await status.refresh()
                await MainActor.run {
                    busyID = nil
                    notice = "已删除「\(plugin.displayName)」。"
                    onChanged?()
                }
            } catch {
                await MainActor.run {
                    busyID = nil
                    self.error = "删除「\(plugin.displayName)」失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
                }
            }
        }
    }
}
