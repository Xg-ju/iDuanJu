import SwiftUI

/// 模式账号页：登录态 + 多账号入口，全部复用内核 auth
/// （`GET/POST/DELETE /api/v1/auth/{mode}/accounts…`、`logout`）。
/// 登录复用 `CoreLoginSheet`（扫码 / 网页 / 粘贴导入，方式按内核能力）。
/// 免登录平台（红果/人人）同样给可选登录入口：不登录本机可用，
/// 登录后收藏/历史与云端双向同步；不再只有一行说明点了无反应。
struct ModeAccountSheet: View {
    @Environment(\.stvCardOpacity) private var cardOpacity
    let platform: DiscoverPlatform
    let spec: ModeSpec
    /// 账号变化（登录/切换/移除/退出）后回调，页面刷新登录态与内容。
    var onAuthChanged: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var auth: CoreAuthState?
    @State private var accounts: [CoreSavedAccount] = []
    @State private var accountsUnsupported = false
    /// unsupported 时给用户看的话（404 与 unsupported 文案不同）。
    @State private var accountsUnsupportedMessage: String?
    /// 账号列表加载失败（非 unsupported）：显形 + 可重试，不装作没账号。
    @State private var accountsError: String?
    @State private var busy = false
    @State private var message: String?
    @State private var showLogin = false
    @State private var pendingDelete: CoreSavedAccount?
    @State private var confirmLogout = false
    /// 高度按内容收（与抖音账号页同一规格）：账号少不留大片空白，
    /// 账号多时封顶 92% 屏高内滚动 + 可拖 .large。
    @State private var contentHeight: CGFloat = ContentSizedSheet.initialHeight
    /// 是否成功向内核确认过登录态：没确认时登录页按「添加账号」隔离打开，
    /// 不能凭空断言首次登录而回落共享会话串旧账号。
    @State private var didLoadAuth = false

    private var signedIn: Bool { auth?.signedIn ?? false }

    var body: some View {
        AppModalContainer(
            title: "\(platform.name)账号",
            cancelTitle: nil,
            confirmTitle: "完成",
            onConfirm: { dismiss() }
        ) {
            // AppModalContainer 自带 ScrollView，这里不再套一层（双层滚动
            // 会让量高量到视口高而不是内容高，detent 就收不下来）。
            VStack(alignment: .leading, spacing: 14) {
                statusCard
                if spec.loginOptional {
                    Text(signedIn
                         ? "已登录：\(spec.collectLabel)与观看历史会与\(platform.name)账号云端双向同步，本机记录已合并。"
                         : "\(platform.name)免登录即可使用，\(spec.collectLabel)与观看进度保存在本机；可选登录后与云端双向同步，本机已有记录会合并上去。")
                        .font(.stv(12)).foregroundStyle(STVTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                accountsSection
                loginButton
                if !platform.supportsCookieLogin, !spec.loginOptional {
                    Text("\(platform.name)没有内置网页登录页：点上方按钮扫码或粘贴导入登录，或在插件内登录后回来刷新。")
                        .font(.stv(11)).foregroundStyle(STVTheme.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if signedIn { logoutButton }
                Text("登录信息只保存在本机内核里，不上传。")
                    .font(.stv(11)).foregroundStyle(STVTheme.tertiary)
                if let message {
                    Text(message)
                        .font(.stv(12)).foregroundStyle(STVTheme.accentWarm)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
            // chrome = AppModalContainer 标题栏 52 + 分隔线 + 底部留白 28 + 外边距 16。
            .contentSizedSheetHeight($contentHeight, chrome: 97)
        }
        .presentationDetents([.height(contentHeight), .large])
        .presentationDragIndicator(.hidden)
        .task { await refresh() }
        .sheet(isPresented: $showLogin) {
            CoreLoginSheet(platform: platform,
                           addingAccount: didLoadAuth ? (signedIn || !accounts.isEmpty) : nil)
                .onDisappear {
                    Task {
                        await refresh()
                        onAuthChanged()
                    }
                }
        }
        .confirmationDialog(
            "删除这个已保存账号？",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = pendingDelete {
                Button(target.isActive ? "删除并退出当前账号" : "删除", role: .destructive) {
                    remove(target)
                }
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text(deleteMessage)
        }
        .confirmationDialog("退出当前账号？", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("退出并移除", role: .destructive) { logout() }
            Button("取消", role: .cancel) {}
        } message: {
            Text(accounts.count > 1
                 ? "当前账号的登录会被移除，并自动切换到另一个已保存账号。"
                 : "当前账号的登录会被移除，之后需要重新登录。")
        }
    }

    private var deleteMessage: String {
        guard let target = pendingDelete else { return "" }
        if target.isActive {
            return accounts.count > 1
                ? "「\(target.displayName)」是当前账号，删除后会退出它并自动切换到另一个已保存账号。"
                : "「\(target.displayName)」是当前账号，删除后将变为未登录。"
        }
        return "「\(target.displayName)」的登录信息会从本机移除，当前账号不受影响。"
    }

    private var statusCard: some View {
        HStack(spacing: 12) {
            Image(systemName: platform.symbol)
                .font(.stv(20, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(platform.tint, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(platform.name).font(.stv(16, weight: .semibold))
                    .foregroundStyle(STVTheme.text)
                HStack(spacing: 4) {
                    Circle().fill(signedIn ? STVTheme.ok : STVTheme.tertiary)
                        .frame(width: 6, height: 6)
                    Text(statusText)
                        .font(.stv(12)).foregroundStyle(STVTheme.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if busy { DSSpinner(tint: STVTheme.accent) }
        }
        .padding(14)
        .dsCard(DS.Radius.lg)
    }

    private var statusText: String {
        if !MyDouyinCoreBuiltin.isLinked { return "内核未内置" }
        if signedIn {
            let name = auth?.account ?? ""
            return name.isEmpty ? "已登录" : "已登录 · \(name)"
        }
        return spec.loginOptional ? "免登录可用" : "未登录"
    }

    /// 账号区：unsupported / 加载失败都要渲染出来，不静默藏列表装没账号。
    @ViewBuilder
    private var accountsSection: some View {
        if accountsUnsupported {
            VStack(alignment: .leading, spacing: 8) {
                Text("已保存账号")
                    .font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.secondary)
                Text(accountsUnsupportedMessage ?? "这个平台是单账号登录，没有已保存账号列表。")
                    .font(.stv(12.5)).foregroundStyle(STVTheme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        if let accountsError {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.stv(13)).foregroundStyle(STVTheme.accentWarm)
                Text(accountsError)
                    .font(.stv(12.5)).foregroundStyle(STVTheme.text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("重试") {
                    DS.tick()
                    Task { await refresh() }
                }
                .font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.accent)
                .buttonStyle(.plain)
                .disabled(busy)
            }
            .padding(12)
            .background(STVTheme.warmSoft, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        }
        if !accounts.isEmpty { accountList }
    }

    private var accountList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("已保存账号")
                .font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.secondary)
            ForEach(accounts) { account in
                HStack(spacing: 10) {
                    CoverView(url: account.avatar ?? "", corner: 18, maxPixelSize: 96)
                        .frame(width: 36, height: 36)
                        .clipShape(Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.name?.isEmpty == false ? account.name! : "账号 \(account.id)")
                            .font(.stv(14, weight: .medium)).foregroundStyle(STVTheme.text)
                            .lineLimit(1)
                        if let handle = account.handle, !handle.isEmpty {
                            Text(handle).font(.stv(11)).foregroundStyle(STVTheme.tertiary)
                        }
                    }
                    Spacer(minLength: 0)
                    if account.active == true {
                        Text("使用中")
                            .font(.stv(11, weight: .semibold)).foregroundStyle(STVTheme.accent)
                            .padding(.horizontal, 8).frame(height: DS.Metric.chipSmallHeight)
                            .background(STVTheme.accentSoft, in: Capsule())
                    } else {
                        Button("切换") { switchTo(account) }
                            .font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.accent)
                            .padding(.horizontal, 12).frame(height: DS.Metric.chipHeight)
                            .background(STVTheme.accentSoft, in: Capsule())
                            .buttonStyle(.plain)
                            .disabled(busy)
                    }
                    Button {
                        DS.tick()
                        pendingDelete = account
                    } label: {
                        Image(systemName: "trash")
                            .font(.stv(13)).foregroundStyle(STVTheme.tertiary)
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                    .accessibilityLabel("移除账号 \(account.name ?? account.id)")
                }
                .padding(10)
                .background(STVTheme.card(opacity: cardOpacity), in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            }
        }
    }

    private var loginButton: some View {
        Button {
            // 没有网页登录页的平台（动态插件等）也给入口：登录页里走粘贴导入，
            // 不在这里把人挡死在「暂不支持」。
            guard MyDouyinCoreBuiltin.isLinked else {
                message = "内核未内置，无法登录"
                return
            }
            DS.tick()
            showLogin = true
        } label: {
            Text(signedIn ? "添加另一个账号"
                 : spec.loginOptional ? "可选登录\(platform.name)（同步收藏/历史）"
                 : "登录\(platform.name)")
                .font(.stv(15, weight: .semibold))
                .foregroundStyle(STVTheme.onAccent)
                .frame(maxWidth: .infinity).frame(height: 46)
                .background(STVTheme.accent, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("mode.account.login")
    }

    private var logoutButton: some View {
        Button {
            DS.tick()
            confirmLogout = true
        } label: {
            Text("退出当前账号")
                .font(.stv(14, weight: .medium))
                .foregroundStyle(STVTheme.accentWarm)
                .frame(maxWidth: .infinity).frame(height: DS.Metric.menuHeight)
                .background(STVTheme.glass, in: Capsule())
                .overlay(Capsule().stroke(STVTheme.hairline, lineWidth: 0.7))
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }

    // MARK: 内核 auth

    private func refresh() async {
        guard MyDouyinCoreBuiltin.isLinked,
              (try? await MyDouyinCoreRuntime.shared.info()) != nil else { return }
        do {
            auth = try await CoreModeClient.shared.authState(spec.mode)
            didLoadAuth = true
        } catch {
            // 旧账号在途刷新被丢弃：不把登录态写成未登录。
            if error.isStaleAccount { return }
            auth = nil
        }
        do {
            accounts = try await CoreModeClient.shared.accounts(spec.mode)
            accountsUnsupported = false
            accountsUnsupportedMessage = nil
            accountsError = nil
        } catch {
            if error.isStaleAccount { return }
            if let apiError = error as? CoreAPIError, apiError.isUnsupported {
                accounts = []
                accountsUnsupported = true
                accountsUnsupportedMessage = "这个平台是单账号登录，没有已保存账号列表；当前登录状态见上方。"
                accountsError = nil
            } else if let apiError = error as? CoreAPIError, apiError.status == 404 {
                // 旧内核没有 accounts 路由：明确说不支持多账号、请更新。
                accounts = []
                accountsUnsupported = true
                accountsUnsupportedMessage = "这个平台没有账号列表接口（单账号登录）；当前登录状态见上方。"
                accountsError = nil
            } else {
                // 其他错误显形并保留旧列表，不装作没账号。
                accountsError = "账号列表加载失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            }
        }
    }

    private func switchTo(_ account: CoreSavedAccount) {
        busy = true
        message = nil
        Task {
            do {
                accounts = try await CoreModeClient.shared.switchAccount(spec.mode, id: account.id)
                accountsError = nil
                if let state = try? await CoreModeClient.shared.authState(spec.mode) {
                    auth = state
                }
                busy = false
                onAuthChanged()
            } catch {
                busy = false
                if error.isStaleAccount {
                    // 已被另一次账号变更取代：不报错，但通知页面按新账号重拉。
                    onAuthChanged()
                } else {
                    message = ModeBrowserModel.interactMessage(error, platform: platform)
                }
            }
        }
    }

    private func remove(_ account: CoreSavedAccount) {
        pendingDelete = nil
        busy = true
        message = nil
        Task {
            do {
                accounts = try await CoreModeClient.shared.removeAccount(spec.mode, id: account.id)
                accountsError = nil
                if let state = try? await CoreModeClient.shared.authState(spec.mode) {
                    auth = state
                }
                busy = false
                onAuthChanged()
            } catch {
                busy = false
                if error.isStaleAccount {
                    // 已被另一次账号变更取代：不报错，但通知页面按新账号重拉。
                    onAuthChanged()
                } else {
                    message = ModeBrowserModel.interactMessage(error, platform: platform)
                }
            }
        }
    }

    private func logout() {
        busy = true
        message = nil
        Task {
            do {
                try await CoreModeClient.shared.logout(spec.mode)
                await refresh()
                busy = false
                onAuthChanged()
            } catch {
                busy = false
                if error.isStaleAccount {
                    // 已被另一次账号变更取代：不报错，但通知页面按新账号重拉。
                    onAuthChanged()
                } else {
                    message = ModeBrowserModel.interactMessage(error, platform: platform)
                }
            }
        }
    }
}

/// 收藏夹选择：内核 folders 接口可用时列夹并可新建；unsupported（当前 B站）
/// 时说明收藏走默认夹，并提供「收藏到默认收藏夹」直达动作，不假装有夹可选。
struct ModeFolderSheet: View {
    let platform: DiscoverPlatform
    let spec: ModeSpec
    let card: CoreMediaCard
    var onCollectDefault: () -> Void
    var onCollectFolder: (CoreCollectFolder, Bool) -> Void
    /// 新建收藏夹时内核已把视频收进去，这里只通知页面刷新收藏状态。
    var onFolderCreated: (CoreCollectFolder) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var folders: [CoreCollectFolder]?
    @State private var unsupported = false
    @State private var newTitle = ""
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        AppModalContainer(
            title: "收藏到…",
            cancelTitle: nil,
            confirmTitle: "完成",
            onConfirm: { dismiss() }
        ) {
            VStack(alignment: .leading, spacing: 12) {
                Text(card.title ?? "")
                    .font(.stv(14, weight: .medium)).foregroundStyle(STVTheme.text)
                    .lineLimit(2)
                if let folders {
                    if folders.isEmpty {
                        Text("还没有收藏夹，新建一个吧。")
                            .font(.stv(13)).foregroundStyle(STVTheme.secondary)
                    }
                    ForEach(folders) { folder in
                        Button {
                            onCollectFolder(folder, !(folder.contains ?? false))
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: folder.contains == true ? "checkmark.circle.fill" : "folder")
                                    .foregroundStyle(folder.contains == true ? STVTheme.accent : STVTheme.secondary)
                                Text(folder.title ?? "收藏夹")
                                    .font(.stv(14)).foregroundStyle(STVTheme.text)
                                if folder.`private` == true {
                                    Text("私密").font(.stv(11)).foregroundStyle(STVTheme.tertiary)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12).frame(minHeight: DS.Metric.menuHeight)
                            .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                    createRow
                } else if unsupported {
                    Text("\(platform.name)收藏会进默认收藏夹，收藏夹内容在「我的」频道里看。")
                        .font(.stv(13)).foregroundStyle(STVTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        onCollectDefault()
                        dismiss()
                    } label: {
                        Text("收藏到默认收藏夹")
                            .font(.stv(15, weight: .semibold)).foregroundStyle(STVTheme.onAccent)
                            .frame(maxWidth: .infinity).frame(height: 46)
                            .background(STVTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else {
                    DSSpinner(tint: STVTheme.accent)
                        .frame(maxWidth: .infinity).padding(.vertical, 20)
                }
                if let message {
                    Text(message).font(.stv(12)).foregroundStyle(STVTheme.accentWarm)
                }
            }
            .padding(16)
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.hidden)
        .task { await load() }
    }

    private var createRow: some View {
        HStack(spacing: 8) {
            TextField("新建收藏夹名称", text: $newTitle)
                .font(.stv(14)).foregroundStyle(STVTheme.text)
                .padding(.horizontal, 12).frame(height: DS.Metric.menuHeight)
                .background(STVTheme.glass, in: Capsule())
                .overlay(Capsule().stroke(STVTheme.hairline, lineWidth: 0.7))
            Button("新建") { create() }
                .font(.stv(14, weight: .semibold)).foregroundStyle(STVTheme.accent)
                .padding(.horizontal, 14).frame(height: DS.Metric.menuHeight)
                .background(STVTheme.accentSoft, in: Capsule())
                .buttonStyle(.plain)
                .disabled(busy || newTitle.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private func load() async {
        do {
            folders = try await CoreModeClient.shared.collectFolders(spec.mode, id: card.id)
        } catch let error as CoreAPIError where error.isUnsupported {
            unsupported = true
        } catch {
            if error.isStaleAccount { return }
            message = ModeBrowserModel.interactMessage(error, platform: platform)
            unsupported = true
        }
    }

    private func create() {
        let title = newTitle.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return }
        busy = true
        Task {
            do {
                let folder = try await CoreModeClient.shared.createCollectFolder(
                    spec.mode, title: title, id: card.id)
                busy = false
                onFolderCreated(folder)
                dismiss()
            } catch {
                busy = false
                if !error.isStaleAccount {
                    message = ModeBrowserModel.interactMessage(error, platform: platform)
                }
            }
        }
    }
}
