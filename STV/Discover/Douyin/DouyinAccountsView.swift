import SwiftUI
import UIKit

// MARK: - 登录态健康（Cookie 过期检测）
//
// 内核 `GET /auth/status` 的 signedIn 只说明本机 Cookie 文件里有 session
// （dyMode.signedIn 只查文件，不问抖音），Cookie 被抖音作废时它照样是 true。
// 所以「已登录」分两档讲清，不假装：
// - 本地有登录：auth/status signedIn=true，但还没向抖音验证过；
// - 已失效：signedIn=true 却被需登录接口回 need_login（服务端拒绝），明确提示重新登录。
// 验证手段是真打一次需登录的读接口（mine 喜欢列表第一页）：成功=有效，
// need_login=失效，need_verify=要过验证，其他错误=无法确认（网络问题不误报失效）。

enum DouyinAuthHealth: Equatable {
    case unknown
    /// 内核未链接/起不来：优雅降级文案，不空白。
    case kernelUnavailable(String)
    /// 未登录；savedAccounts 是本机还保存着的账号数（可一键切回）。
    case signedOut(savedAccounts: Int)
    /// 本地有登录 Cookie。verified=true 是刚向抖音验证过，false 是还没验证。
    case signedIn(account: String, verified: Bool)
    /// 本地有 Cookie 但抖音已拒绝：登录失效，必须重新登录。
    case expired(account: String)
    /// 抖音要求先过验证（need_verify），不是 Cookie 失效。
    case needsVerify(message: String)

    var isSignedInLocally: Bool {
        switch self {
        case .signedIn, .expired, .needsVerify: return true
        case .unknown, .kernelUnavailable, .signedOut: return false
        }
    }
}

@MainActor
final class DouyinAuthStore: ObservableObject {
    @Published private(set) var health: DouyinAuthHealth = .unknown
    @Published private(set) var accounts: [CoreSavedAccount] = []
    /// 内核太旧没有多账号接口（unsupported / 404）：列表区降级说明，不报错刷屏。
    @Published private(set) var accountsUnsupported = false
    /// unsupported 时给用户看的话（404 与 unsupported 文案不同）。
    @Published private(set) var accountsUnsupportedMessage: String?
    /// 账号列表加载失败（非 unsupported）：必须显形 + 可重试，不能装作没账号。
    @Published private(set) var accountsError: String?
    @Published private(set) var checking = false
    /// 最近一次主动检测的结论（给用户看的一句话）。
    @Published private(set) var probeMessage: String?

    private var accountName = ""

    var activeAccount: CoreSavedAccount? { accounts.first(where: \.isActive) }

    /// 拉 auth/status + 账号列表。probe=true 时再真打一次需登录接口确认 Cookie 还活着。
    func refresh(mode: String, probe: Bool = false) async {
        guard MyDouyinCoreBuiltin.isLinked else {
            health = .kernelUnavailable("这个安装包没有内置抖音内核，账号功能暂时不可用。")
            return
        }
        checking = true
        defer { checking = false }
        do {
            _ = try await MyDouyinCoreRuntime.shared.info()
        } catch {
            health = .kernelUnavailable(
                (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            return
        }
        do {
            let state = try await CoreModeClient.shared.authState(mode)
            accountName = state?.account ?? ""
            await loadAccounts(mode: mode)
            guard state?.signedIn ?? false else {
                health = .signedOut(savedAccounts: accounts.count)
                if probe {
                    probeMessage = accounts.isEmpty
                        ? "当前未登录，本机也没有保存的账号。"
                        : "当前未启用登录，本机保存了 \(accounts.count) 个账号，可在下方切换。"
                }
                return
            }
            if probe {
                await probeLogin(mode: mode)
            } else if case .expired = health {
                // 已确认失效的状态不被一次 status 刷新洗白：status 只看本地文件。
            } else if case .needsVerify = health {
                // 同上，等用户处理完验证再由检测/成功请求清掉。
            } else {
                let wasVerified: Bool
                if case .signedIn(_, let verified) = health { wasVerified = verified } else { wasVerified = false }
                health = .signedIn(account: displayAccount, verified: wasVerified)
            }
        } catch {
            if error is CoreRuntimeError {
                health = .kernelUnavailable(
                    (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            } else if probe {
                probeMessage = "检测失败：\(error.localizedDescription)（不代表登录失效）"
            }
        }
    }

    /// 主动检测：真请求一次「我的喜欢」，按内核错误码定性。
    func probeLogin(mode: String) async {
        do {
            _ = try await CoreModeClient.shared.feed(
                mode, channel: "mine", cursor: "", filter: "tab=likes")
            health = .signedIn(account: displayAccount, verified: true)
            probeMessage = "登录有效，刚刚向抖音确认过。"
        } catch {
            note(error: error)
            if case .expired = health {
                probeMessage = "登录已失效：本机 Cookie 还在，但抖音已经不认了，请重新登录。"
            } else if case .needsVerify = health {
                probeMessage = "抖音要求先完成验证，暂时无法确认登录状态。"
            } else {
                probeMessage = "这次没确认成：\(error.localizedDescription)（网络问题不代表登录失效）"
            }
        }
    }

    /// 其他页面（我的/关注/历史/直播）撞到 need_login / need_verify 时喂进来，
    /// 让账号区和横幅同步变成「已失效/需验证」，而不是还显示已登录。
    func note(error: Error) {
        guard let api = error as? CoreAPIError else { return }
        if api.isNeedVerify {
            health = .needsVerify(message: api.message)
        } else if api.isNeedLogin, health.isSignedInLocally || !accountName.isEmpty {
            health = .expired(account: displayAccount)
        }
    }

    /// 任一需登录请求成功后调用：清掉失效/验证状态。
    func noteSuccess() {
        switch health {
        case .expired, .needsVerify:
            health = .signedIn(account: displayAccount, verified: true)
        default:
            break
        }
    }

    func loadAccounts(mode: String) async {
        do {
            accounts = try await CoreModeClient.shared.accounts(mode)
            accountsUnsupported = false
            accountsUnsupportedMessage = nil
            accountsError = nil
        } catch {
            if let apiError = error as? CoreAPIError, apiError.isUnsupported {
                accounts = []
                accountsUnsupported = true
                accountsUnsupportedMessage = "当前内核不支持多账号，更新内核后这里会列出已保存的账号。"
                accountsError = nil
            } else if let apiError = error as? CoreAPIError, apiError.status == 404 {
                // 旧内核没有 accounts 路由：明确说不支持多账号、请更新，不装空列表。
                accounts = []
                accountsUnsupported = true
                accountsUnsupportedMessage = "当前内核不支持多账号（没有账号列表接口），请更新内核后再试。"
                accountsError = nil
            } else {
                // 其他错误显形并保留旧列表：不把已有账号闪没，也不装作没账号。
                accountsError = "账号列表加载失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            }
        }
    }

    func applyAccounts(_ list: [CoreSavedAccount]) {
        accounts = list
        accountsUnsupported = false
        accountsUnsupportedMessage = nil
        accountsError = nil
        if let active = list.first(where: \.isActive) {
            accountName = active.displayName
            // 刚切换/删除后的账号还没向抖音验证过，按未验证讲。
            health = .signedIn(account: active.displayName, verified: false)
        }
    }

    private var displayAccount: String {
        if let active = activeAccount { return active.displayName }
        let trimmed = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "抖音账号" : trimmed
    }
}

// MARK: - 账号管理（多账号列表 / 切换 / 删除 / 添加 / 退出）

/// 入口：抖音「我的」频道头部 + 登录页。添加账号 = 再走一次网页登录，
/// 内核导入新 Cookie 时会自动保留当前账号（ImportAuth 的 keepCurrentLogin）。
struct DouyinAccountsView: View {
    let mode: String
    /// 去网页登录（添加账号 / 重新登录都走它，父级负责弹登录页）。
    var onLogin: () -> Void
    /// 切换/删除/退出成功后通知父级重拉内容（旧账号的列表不能再用）。
    var onChanged: () -> Void

    @StateObject private var store = DouyinAuthStore()
    @State private var busyId: String?
    @State private var busyLogout = false
    @State private var pendingDelete: CoreSavedAccount?
    @State private var confirmLogout = false
    @State private var riskPrompt: DouyinRiskPrompt?
    /// 弹窗高度按内容收：量内容高做 detent，未登录时不再下半截全空。
    @State private var contentHeight: CGFloat = 420

    var body: some View {
        DSSheet("抖音账号", content: {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    healthCard
                    accountsSection
                    actionsSection
                    Text("登录 Cookie 只保存在本机内核；删除/退出当前账号会自动切换到其他已保存账号。")
                        .font(.stv(11.5))
                        .foregroundStyle(STVTheme.tertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .padding(16)
                .padding(.bottom, 12)
                .background(GeometryReader { geo in
                    Color.clear.preference(key: AccountsContentHeightKey.self, value: geo.size.height)
                })
            }
            .scrollIndicators(.hidden)
            .background(STVTheme.bg)
        })
        .dsSheetChrome([.height(contentHeight), .large])
        .onPreferenceChange(AccountsContentHeightKey.self) { height in
            // 内容高 + DSSheet 标题栏；钳在合理区间，变化太小不抖 detent。
            let target = min(max(height + 72, 320), UIScreen.main.bounds.height * 0.92)
            if abs(target - contentHeight) > 12 {
                contentHeight = target
            }
        }
        .task { await store.refresh(mode: mode) }
        .alert(item: $riskPrompt) { prompt in riskAlert(prompt) }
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
            Text(store.accounts.count > 1
                 ? "当前账号的登录会被移除，并自动切换到另一个已保存账号。"
                 : "当前账号的登录会被移除，之后需要重新登录才能看关注/喜欢/收藏。")
        }
    }

    private var deleteMessage: String {
        guard let target = pendingDelete else { return "" }
        if target.isActive {
            return store.accounts.count > 1
                ? "「\(target.displayName)」是当前账号，删除后会退出它并自动切换到另一个已保存账号。"
                : "「\(target.displayName)」是当前账号，删除后将变为未登录。"
        }
        return "「\(target.displayName)」的登录信息会从本机移除，当前账号不受影响。"
    }

    // MARK: 登录态卡

    private var healthCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Circle().fill(healthColor).frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text(healthTitle)
                        .font(.stv(15, weight: .semibold))
                        .foregroundStyle(STVTheme.text)
                    Text(healthDetail)
                        .font(.stv(12))
                        .foregroundStyle(STVTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if store.checking {
                    DSSpinner(tint: STVTheme.accent)
                }
            }
            if let probeMessage = store.probeMessage {
                Text(probeMessage)
                    .font(.stv(12, weight: .medium))
                    .foregroundStyle(STVTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Button {
                    DS.tick()
                    Task { await store.refresh(mode: mode, probe: true) }
                } label: {
                    Text("检测登录状态")
                        .font(.stv(13, weight: .semibold))
                        .foregroundStyle(STVTheme.accent)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .background(STVTheme.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(store.checking)

                if needsRelogin {
                    Button {
                        DS.tick()
                        onLogin()
                    } label: {
                        Text("重新登录")
                            .font(.stv(13, weight: .semibold))
                            .foregroundStyle(STVTheme.onAccent)
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .background(STVTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .background(STVTheme.bgCard, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
            .stroke(STVTheme.borderSubtle, lineWidth: 0.7))
    }

    /// 「重新登录」只在登录失效时出现；未登录时下方只有一个登录按钮，不重复。
    private var needsRelogin: Bool {
        if case .expired = store.health { return true }
        return false
    }

    private var healthColor: Color {
        switch store.health {
        case .signedIn(_, true): return STVTheme.success
        case .signedIn: return STVTheme.accent
        case .expired, .needsVerify: return STVTheme.accentWarm
        case .signedOut, .unknown, .kernelUnavailable: return STVTheme.tertiary
        }
    }

    private var healthTitle: String {
        switch store.health {
        case .unknown: return "正在确认登录状态…"
        case .kernelUnavailable: return "抖音内核不可用"
        case .signedOut(let saved): return saved > 0 ? "未启用登录" : "未登录"
        case .signedIn(let account, let verified):
            return verified ? "已登录 · \(account)" : "本地已登录 · \(account)"
        case .expired(let account): return "登录已失效 · \(account)"
        case .needsVerify: return "抖音要求完成验证"
        }
    }

    private var healthDetail: String {
        switch store.health {
        case .unknown:
            return "向本机内核确认中。"
        case .kernelUnavailable(let message):
            return message
        case .signedOut(let saved):
            return saved > 0
                ? "本机保存了 \(saved) 个账号，在下方点「切换」即可启用。"
                : "登录后才能看关注、喜欢、收藏和关注直播。"
        case .signedIn(_, let verified):
            return verified
                ? "刚刚向抖音确认过，登录有效。"
                : "本机有登录 Cookie，还没向抖音验证。点「检测登录状态」确认是否还有效。"
        case .expired:
            return "本机 Cookie 还在，但抖音已经不认了。关注/喜欢/收藏暂时打不开，请重新登录。"
        case .needsVerify(let message):
            return message
        }
    }

    // MARK: 账号列表

    @ViewBuilder
    private var accountsSection: some View {
        // 无保存账号且无错误时整段隐藏（含标题），弹窗按内容收高；
        // unsupported / 加载失败必须显形，不能装作没账号。
        if store.accountsUnsupported || store.accountsError != nil || !store.accounts.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("已保存账号")
                    .font(.stv(13, weight: .semibold))
                    .foregroundStyle(STVTheme.secondary)
                if store.accountsUnsupported {
                    Text(store.accountsUnsupportedMessage ?? "当前内核不支持多账号，更新内核后这里会列出已保存的账号。")
                        .font(.stv(12.5))
                        .foregroundStyle(STVTheme.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let accountsError = store.accountsError {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.stv(13))
                            .foregroundStyle(STVTheme.accentWarm)
                        Text(accountsError)
                            .font(.stv(12.5))
                            .foregroundStyle(STVTheme.text)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("重试") {
                            DS.tick()
                            Task { await store.refresh(mode: mode) }
                        }
                        .font(.stv(13, weight: .semibold))
                        .foregroundStyle(STVTheme.accent)
                        .buttonStyle(.plain)
                        .disabled(store.checking)
                    }
                    .padding(12)
                    .background(STVTheme.warmSoft, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                }
                ForEach(store.accounts) { account in
                    accountRow(account)
                }
            }
        }
    }

    private func accountRow(_ account: CoreSavedAccount) -> some View {
        HStack(spacing: 12) {
            AsyncImage(url: URL(string: account.avatar ?? "")) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    Image(systemName: "person.crop.circle.fill")
                        .font(.stv(30))
                        .foregroundStyle(STVTheme.tertiary)
                }
            }
            .frame(width: 42, height: 42)
            .clipShape(Circle())

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(account.displayName)
                        .font(.stv(14.5, weight: .semibold))
                        .foregroundStyle(STVTheme.text)
                        .lineLimit(1)
                    if account.isActive {
                        Text("当前")
                            .font(.stv(10.5, weight: .bold))
                            .foregroundStyle(STVTheme.onAccent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(STVTheme.accent, in: Capsule())
                    }
                }
                if let handle = account.handle, !handle.isEmpty {
                    Text("抖音号：\(handle)")
                        .font(.stv(11.5))
                        .foregroundStyle(STVTheme.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if busyId == account.id {
                DSSpinner(tint: STVTheme.accent)
            } else {
                if !account.isActive {
                    Button {
                        DS.tick()
                        switchTo(account)
                    } label: {
                        Text("切换")
                            .font(.stv(13, weight: .semibold))
                            .foregroundStyle(STVTheme.accent)
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .background(STVTheme.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    DS.tick()
                    pendingDelete = account
                } label: {
                    Image(systemName: "trash")
                        .font(.stv(13, weight: .semibold))
                        .foregroundStyle(STVTheme.accentWarm)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("删除账号 \(account.displayName)")
            }
        }
        .padding(12)
        .background(STVTheme.bgCard, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
            .stroke(account.isActive ? STVTheme.accent.opacity(0.5) : STVTheme.borderSubtle,
                    lineWidth: 0.7))
    }

    // MARK: 操作

    private var actionsSection: some View {
        VStack(spacing: 10) {
            // 登录失效时上方卡片已有「重新登录」，这里不再重复一个登录入口。
            if !needsRelogin {
                Button {
                    DS.tick()
                    onLogin()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "person.crop.circle.badge.plus")
                            .font(.stv(15, weight: .semibold))
                        Text(store.accounts.isEmpty && !store.health.isSignedInLocally
                             ? "登录抖音" : "添加账号（网页登录）")
                            .font(.stv(15, weight: .semibold))
                    }
                    .foregroundStyle(STVTheme.onAccent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(STVTheme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            }

            if store.health.isSignedInLocally {
                Button {
                    DS.tick()
                    confirmLogout = true
                } label: {
                    HStack(spacing: 8) {
                        if busyLogout { DSSpinner(tint: STVTheme.accentWarm) }
                        Text("退出当前账号")
                            .font(.stv(14, weight: .semibold))
                    }
                    .foregroundStyle(STVTheme.accentWarm)
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
                    .background(STVTheme.bgCard, in: Capsule())
                    .overlay(Capsule().stroke(STVTheme.borderSubtle, lineWidth: 0.7))
                }
                .buttonStyle(.plain)
                .disabled(busyLogout)
            }
        }
    }

    // MARK: 动作实现（失败回滚到刷新后的真实状态，不假装）

    private func switchTo(_ account: CoreSavedAccount) {
        busyId = account.id
        Task {
            defer { busyId = nil }
            do {
                let list = try await CoreModeClient.shared.switchAccount(mode, id: account.id)
                store.applyAccounts(list)
                onChanged()
                await store.refresh(mode: mode, probe: true)
            } catch {
                riskPrompt = DouyinRiskPrompt.from(error, actionName: "切换账号")
                await store.refresh(mode: mode)
            }
        }
    }

    private func remove(_ account: CoreSavedAccount) {
        pendingDelete = nil
        busyId = account.id
        Task {
            defer { busyId = nil }
            do {
                let list = try await CoreModeClient.shared.removeAccount(mode, id: account.id)
                store.applyAccounts(list)
                onChanged()
                await store.refresh(mode: mode)
            } catch {
                riskPrompt = DouyinRiskPrompt.from(error, actionName: "删除账号")
                await store.refresh(mode: mode)
            }
        }
    }

    private func logout() {
        busyLogout = true
        Task {
            defer { busyLogout = false }
            do {
                try await CoreModeClient.shared.logout(mode)
                onChanged()
                await store.refresh(mode: mode)
            } catch {
                riskPrompt = DouyinRiskPrompt.from(error, actionName: "退出登录")
                await store.refresh(mode: mode)
            }
        }
    }

    private func riskAlert(_ prompt: DouyinRiskPrompt) -> Alert {
        switch prompt.kind {
        case .verify:
            return Alert(
                title: Text(prompt.title), message: Text(prompt.message),
                primaryButton: .default(Text("去网页版抖音")) {
                    if let url = URL(string: "https://www.douyin.com/") {
                        UIApplication.shared.open(url)
                    }
                },
                secondaryButton: .cancel(Text("知道了"))
            )
        case .login:
            return Alert(
                title: Text(prompt.title), message: Text(prompt.message),
                primaryButton: .default(Text("去登录")) { onLogin() },
                secondaryButton: .cancel(Text("知道了"))
            )
        case .failed:
            return Alert(
                title: Text(prompt.title), message: Text(prompt.message),
                dismissButton: .default(Text("知道了"))
            )
        }
    }
}

/// 账号弹窗内容高测量：detent 跟着内容走，未登录时不留大片空白。
private struct AccountsContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
