import SwiftUI

/// 模式账号页：登录态 + 多账号入口，全部复用内核 auth
/// （`GET/POST/DELETE /api/v1/auth/{mode}/accounts…`、`logout`）。
/// 网页登录复用现有 `CoreLoginSheet`（Cookie 导入内核）；红果免登录，
/// 这里只说明追剧的本机/云同步语义，不提供假登录入口。
struct ModeAccountSheet: View {
    let platform: DiscoverPlatform
    let spec: ModeSpec
    /// 账号变化（登录/切换/移除/退出）后回调，页面刷新登录态与内容。
    var onAuthChanged: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var auth: CoreAuthState?
    @State private var accounts: [CoreSavedAccount] = []
    @State private var accountsUnsupported = false
    @State private var busy = false
    @State private var message: String?
    @State private var showLogin = false

    private var signedIn: Bool { auth?.signedIn ?? false }

    var body: some View {
        AppModalContainer(
            title: "\(platform.name)账号",
            cancelTitle: nil,
            confirmTitle: "完成",
            onConfirm: { dismiss() }
        ) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    statusCard
                    if spec.loginOptional {
                        Text("红果免登录即可刷剧、看榜单；长按剧集「追剧」保存在本机。登录红果账号后追剧与观看进度会云同步（扫码登录待内核账号页接入）。")
                            .font(.stv(12)).foregroundStyle(STVTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        if !accounts.isEmpty { accountList }
                        loginButton
                        if signedIn { logoutButton }
                        Text("登录信息只保存在本机内核里，不上传。再次登录会新增一个账号，可在上方切换。")
                            .font(.stv(11)).foregroundStyle(STVTheme.tertiary)
                    }
                    if let message {
                        Text(message)
                            .font(.stv(12)).foregroundStyle(STVTheme.accentWarm)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(16)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.hidden)
        .task { await refresh() }
        .sheet(isPresented: $showLogin) {
            CoreLoginSheet(platform: platform)
                .onDisappear {
                    Task {
                        await refresh()
                        onAuthChanged()
                    }
                }
        }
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
        .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
            .stroke(STVTheme.hairline, lineWidth: 0.7))
    }

    private var statusText: String {
        if !MyDouyinCoreBuiltin.isLinked { return "内核未内置" }
        if signedIn {
            let name = auth?.account ?? ""
            return name.isEmpty ? "已登录" : "已登录 · \(name)"
        }
        return spec.loginOptional ? "免登录可用" : "未登录"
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
                        remove(account)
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
                .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            }
        }
    }

    private var loginButton: some View {
        Button {
            guard platform.supportsCookieLogin, MyDouyinCoreBuiltin.isLinked else {
                message = MyDouyinCoreBuiltin.isLinked
                    ? "\(platform.name)暂不支持网页登录导入"
                    : "内核未内置，无法登录"
                return
            }
            showLogin = true
        } label: {
            Text(signedIn ? "添加另一个账号" : "登录\(platform.name)")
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
            logout()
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
        auth = try? await CoreModeClient.shared.authState(spec.mode)
        do {
            accounts = try await CoreModeClient.shared.accounts(spec.mode)
            accountsUnsupported = false
        } catch {
            // 模式不支持多账号（或旧内核没有该路由）：只隐藏账号列表，不报错。
            accounts = []
            accountsUnsupported = true
        }
    }

    private func switchTo(_ account: CoreSavedAccount) {
        busy = true
        message = nil
        Task {
            do {
                accounts = try await CoreModeClient.shared.switchAccount(spec.mode, id: account.id)
                auth = try? await CoreModeClient.shared.authState(spec.mode)
                busy = false
                onAuthChanged()
            } catch {
                busy = false
                message = ModeBrowserModel.interactMessage(error, platform: platform)
            }
        }
    }

    private func remove(_ account: CoreSavedAccount) {
        busy = true
        message = nil
        Task {
            do {
                accounts = try await CoreModeClient.shared.removeAccount(spec.mode, id: account.id)
                auth = try? await CoreModeClient.shared.authState(spec.mode)
                busy = false
                onAuthChanged()
            } catch {
                busy = false
                message = ModeBrowserModel.interactMessage(error, platform: platform)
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
                message = ModeBrowserModel.interactMessage(error, platform: platform)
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
                message = ModeBrowserModel.interactMessage(error, platform: platform)
            }
        }
    }
}
