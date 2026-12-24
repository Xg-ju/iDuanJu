import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit
import WebKit

/// 平台登录页：入口按内核能力（auth/status 的 canQr/canImport）显隐——
/// 「扫码登录」（红果/人人/B站/YouTube/喜马拉雅等内核 QR 流程，免登录
/// 平台的可选登录走这条）、「网页登录」（内嵌 WKWebView 登录后取 Cookie）、
/// 「粘贴导入」（Cookie 文本；人人是 token 文本）。登录信息都只进本地内核。
///
/// 添加账号（已登录/已有保存账号时再导入）用隔离的 `.nonPersistent()` 会话
/// 打开网页，打开即未登录，不会串到当前账号；内核导入时保留当前账号。
/// 普通首次登录保持原行为（默认会话）。
/// 内核不支持任何登录方式的平台（TVBox/电视直播等）显示诚实说明，
/// 不给点了没反应的死按钮。
struct CoreLoginSheet: View {
    let platform: DiscoverPlatform
    /// 是否按「添加账号」处理；nil = 打开时按内核登录态自动判断。
    var addingAccount: Bool? = nil

    private enum Entry: String, CaseIterable {
        case qr = "扫码登录"
        case web = "网页登录"
        case paste = "粘贴导入"
        case token = "粘贴 Token"
    }

    /// 内核登录能力：checking 时先不画入口，避免闪一下死按钮。
    private enum Capability {
        case checking
        case ready(canQr: Bool, canImport: Bool)
        case unsupported(String)
    }

    @Environment(\.dismiss) private var dismiss
    @State private var entry: Entry
    @State private var browser: CookieBrowser?
    @State private var isAdding = false
    /// 没能向内核确认登录态就按添加账号隔离打开（防回落共享会话串旧账号），
    /// 需要把这件事明确告诉用户，而不是假装已确认是首次登录。
    @State private var isolationUnconfirmed = false
    /// 本机已保存账号数；nil = 还没查到（查不到就不显示「切换账号」入口）。
    @State private var savedAccountCount: Int?
    @State private var busy = false
    @State private var error: String?
    @State private var account: String?
    @State private var showAccounts = false
    @State private var pasteText = ""
    @State private var clipboardHasText = false
    @State private var detent: PresentationDetent = .fraction(0.9)
    @State private var capability: Capability = .checking
    @State private var qrSession: CoreQRStart?
    @State private var qrStatus = "waiting"
    @State private var qrMessage: String?
    @State private var qrTask: Task<Void, Never>?

    init(platform: DiscoverPlatform, addingAccount: Bool? = nil) {
        self.platform = platform
        self.addingAccount = addingAccount
        _entry = State(initialValue: platform.supportsCookieLogin ? .web : .paste)
    }

    /// 当前平台实际可用的登录入口（能力确认后才有值）。
    private var entries: [Entry] {
        guard case .ready(let canQr, let canImport) = capability else { return [] }
        var list: [Entry] = []
        if canQr { list.append(.qr) }
        if platform.supportsCookieLogin { list.append(.web) }
        if canImport { list.append(platform.mode == "renren" ? .token : .paste) }
        return list
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if entries.count > 1 {
                    Picker("登录方式", selection: $entry) {
                        ForEach(entries, id: \.self) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 8)
                    .accessibilityIdentifier("login.entry")
                }
                if isAdding, entry == .web {
                    addingBanner
                }
                switch capability {
                case .checking:
                    VStack(spacing: 10) {
                        DSSpinner(tint: STVTheme.accent)
                        Text("正在确认登录方式…")
                            .font(.stv(13)).foregroundStyle(STVTheme.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .unsupported(let reason):
                    unsupportedPane(reason)
                case .ready:
                    switch entry {
                    case .qr:
                        qrPane
                    case .web:
                        webPane
                    case .paste, .token:
                        pastePane
                    }
                }
                bottomBar
            }
            // 登录网页 sheet 尺寸口径与插件登录弹窗一致：约 90% 高、内容限宽 720 居中。
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(STVTheme.sheet.ignoresSafeArea())
            .navigationTitle(isAdding ? "添加\(platform.name)账号" : "登录\(platform.name)")
            .navigationBarTitleDisplayMode(.inline)
            .presentationDragIndicator(.hidden)
            .presentationDetents([.fraction(0.9), .large], selection: $detent)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task { await prepare() }
            .onAppear { refreshClipboardHint() }
            .onChange(of: entry) { new in
                refreshClipboardHint()
                if new == .qr { startQR() } else { qrTask?.cancel() }
            }
            .onDisappear { qrTask?.cancel() }
            .onChange(of: account) { new in
                if new != nil { dismiss() }
            }
            .sheet(isPresented: $showAccounts) {
                DouyinAccountsView(
                    mode: platform.mode,
                    onLogin: { showAccounts = false },
                    onChanged: {
                        // 已切换/退出账号：关掉登录页，父级 onDisappear 会重拉内容。
                        showAccounts = false
                        dismiss()
                    }
                )
            }
        }
    }

    // MARK: 扫码登录（内核 QR 流程，免登录平台的可选登录）

    @ViewBuilder
    private var qrPane: some View {
        ScrollView {
            VStack(spacing: 14) {
                Text("免登录也能用全部内容；登录后收藏、追剧与观看历史会与账号云端双向同步，本机已有记录会合并上去。")
                    .font(.stv(13)).foregroundStyle(STVTheme.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                ZStack {
                    RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                        .fill(Color.white)
                        .frame(width: 232, height: 232)
                    if let image = qrImage {
                        Image(uiImage: image)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 208, height: 208)
                            .opacity(qrStatus == "expired" || qrStatus == "failed" ? 0.25 : 1)
                    } else {
                        DSSpinner(tint: STVTheme.accent)
                    }
                    if qrStatus == "expired" || qrStatus == "failed" {
                        Button {
                            DS.tick()
                            startQR()
                        } label: {
                            Text("刷新二维码")
                                .font(.stv(14, weight: .semibold))
                                .foregroundStyle(STVTheme.onAccent)
                                .padding(.horizontal, 18).frame(height: DS.Metric.menuHeight)
                                .background(STVTheme.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("login.qr.refresh")
                    }
                }
                if let code = qrSession?.userCode, !code.isEmpty {
                    Text("或打开 \(qrSession?.verificationUrl ?? "") 输入代码 \(code)")
                        .font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.text)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                }
                Text(qrMessage ?? qrSession?.hint ?? "打开\(platform.name) App 扫码登录")
                    .font(.stv(13)).foregroundStyle(STVTheme.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("login.qr.status")
            }
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
    }

    /// qrUrl 两种形态：data: 图片直接解码；文本 URL 本地生成二维码。
    private var qrImage: UIImage? {
        guard let raw = qrSession?.qrUrl, !raw.isEmpty else { return nil }
        if raw.hasPrefix("data:") {
            guard let comma = raw.firstIndex(of: ","),
                  let data = Data(base64Encoded: String(raw[raw.index(after: comma)...]))
            else { return nil }
            return UIImage(data: data)
        }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(raw.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    private func startQR() {
        qrTask?.cancel()
        qrSession = nil
        qrStatus = "waiting"
        qrMessage = nil
        error = nil
        qrTask = Task {
            do {
                let start = try await CoreModeClient.shared.qrStart(platform.mode)
                guard !Task.isCancelled else { return }
                await MainActor.run { qrSession = start }
                guard let sessionId = start.sessionId, !sessionId.isEmpty else {
                    await MainActor.run {
                        qrStatus = "failed"
                        qrMessage = "内核没返回扫码会话，请刷新二维码再试。"
                    }
                    return
                }
                let interval = max(1, start.pollIntervalSec ?? 2)
                while !Task.isCancelled {
                    try await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
                    let poll = try await CoreModeClient.shared.qrPoll(platform.mode, sessionId: sessionId)
                    guard !Task.isCancelled else { return }
                    let status = poll.status ?? "waiting"
                    await MainActor.run {
                        qrStatus = status
                        if let message = poll.message, !message.isEmpty { qrMessage = message }
                    }
                    switch status {
                    case "confirmed":
                        await MainActor.run {
                            account = (poll.account?.isEmpty == false) ? poll.account : "已登录"
                        }
                        return
                    case "expired", "failed":
                        return
                    default:
                        continue
                    }
                }
            } catch {
                if Task.isCancelled || error.isStaleAccount { return }
                await MainActor.run {
                    qrStatus = "failed"
                    if let apiError = error as? CoreAPIError, apiError.isUnsupported {
                        qrMessage = "当前内核不支持扫码登录\(platform.name)：\(apiError.message)"
                    } else {
                        qrMessage = "扫码登录失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
                    }
                }
            }
        }
    }

    /// 内核不支持登录的平台：讲清原因与替代路径，不给死按钮。
    private func unsupportedPane(_ reason: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "person.crop.circle.badge.questionmark")
                .font(.stv(34, weight: .light)).foregroundStyle(STVTheme.tertiary)
            Text(reason)
                .font(.stv(13)).foregroundStyle(STVTheme.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("login.unsupported")
    }

    // MARK: 网页登录

    @ViewBuilder
    private var webPane: some View {
        if let browser {
            LoginWebPane(browser: browser)
        } else {
            VStack(spacing: 10) {
                DSSpinner(tint: STVTheme.accent)
                Text("正在确认登录状态…")
                    .font(.stv(13))
                    .foregroundStyle(STVTheme.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: 粘贴导入

    private var pastePane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(entry == .token
                     ? "粘贴\(platform.name)账号的 token 导入登录（内核按 token 校验并保存）。也可以改用上方扫码登录，更省事。"
                     : platform.supportsCookieLogin
                     ? "在浏览器登录 \(platform.name) 后，把 Cookie 文本粘贴到这里导入。支持 `name=value; name=value` 文本，也支持 JSON。"
                     : "\(platform.name)没有内置网页登录页。在浏览器登录后，把 Cookie 文本粘贴到这里导入；支持 `name=value; name=value` 文本，也支持 JSON。")
                    .font(.stv(13))
                    .foregroundStyle(STVTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                ZStack(alignment: .topLeading) {
                    TextEditor(text: $pasteText)
                        .font(.stv(13, design: .monospaced))
                        .frame(height: 170)
                        .padding(8)
                        .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                            .strokeBorder(STVTheme.hairline, lineWidth: 0.6))
                        .scrollContentBackground(.hidden)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("login.paste.field")
                    if pasteText.isEmpty {
                        Text(entry == .token ? "token 文本" : "sessionid=…; sid_tt=…")
                            .font(.stv(13, design: .monospaced))
                            .foregroundStyle(STVTheme.tertiary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 16)
                            .allowsHitTesting(false)
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        DS.tick()
                        if let text = UIPasteboard.general.string, !text.isEmpty {
                            pasteText = text
                            error = nil
                        } else {
                            error = "剪贴板里没有可粘贴的文本，先复制 Cookie 再试。"
                        }
                        refreshClipboardHint()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "doc.on.clipboard")
                                .font(.stv(12, weight: .semibold))
                            Text(clipboardHasText ? "从剪贴板填入（已检测到文本）" : "从剪贴板填入")
                                .font(.stv(13, weight: .semibold))
                        }
                        .foregroundStyle(STVTheme.accent)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(STVTheme.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("login.paste.clipboard")

                    if !pasteText.isEmpty {
                        Button {
                            DS.tick()
                            pasteText = ""
                        } label: {
                            Text("清空")
                                .font(.stv(13, weight: .semibold))
                                .foregroundStyle(STVTheme.secondary)
                                .padding(.horizontal, 14)
                                .frame(height: 36)
                                .background(STVTheme.glass, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(16)
        }
        .scrollIndicators(.hidden)
    }

    // MARK: 底部按钮栏（不透明、贴底，不浮在网页上遮表单）

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if let error {
                Text(error)
                    .font(.stv(13))
                    .foregroundStyle(STVTheme.accentWarm)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if entry != .qr, case .ready = capability {
            Button {
                DS.tick()
                signIn()
            } label: {
                HStack(spacing: 8) {
                    if busy { DSSpinner(tint: STVTheme.onAccent) }
                    Text(primaryTitle)
                        .font(.stv(16, weight: .semibold))
                }
                .foregroundStyle(STVTheme.onAccent)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(STVTheme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(busy || (entry == .web && browser == nil))
            .accessibilityIdentifier("login.import")
            }

            // 无保存账号时不显示「切换账号」，免得点了是空列表。
            if platform.mode == "douyin", (savedAccountCount ?? 0) > 0 {
                Button {
                    DS.tick()
                    showAccounts = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "person.2")
                            .font(.stv(12, weight: .semibold))
                        Text("已保存账号 · 切换 / 管理")
                            .font(.stv(13, weight: .semibold))
                    }
                    .foregroundStyle(STVTheme.accent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .background(STVTheme.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("login.accounts")
            }

            Text(entry == .qr
                 ? "扫码确认后登录信息只存在本机内核里，不上传。"
                 : "只取 \(platform.cookieHost ?? platform.name) 的登录信息，存在本机内核里，不上传。")
                .font(.stv(11))
                .foregroundStyle(STVTheme.tertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(
            VStack(spacing: 0) {
                Rectangle().fill(STVTheme.hairline).frame(height: 0.6)
                STVTheme.sheet
            }
            .ignoresSafeArea(edges: .bottom)
        )
    }

    private var primaryTitle: String {
        if busy { return "正在导入登录…" }
        switch entry {
        case .web: return "我已登录，导入 \(platform.name)"
        case .paste: return "导入粘贴的 Cookie"
        case .token: return "导入 Token 登录"
        case .qr: return ""
        }
    }

    static func loginURL(for platform: DiscoverPlatform) -> URL {
        // 各平台自己的网页登录页；没有配置的平台回落到抖音（只有抖音提供网页登录）。
        URL(string: platform.loginURL ?? "https://www.douyin.com/") ?? URL(string: "https://www.douyin.com/")!
    }

    // MARK: 准备（判断是否添加账号，决定网页会话是否隔离）

    /// 添加账号横幅三档：隔离正常 / 登录态未确认已隔离打开 / 隔离没生效回落共享会话。
    /// 回落时必须讲清「可能仍是旧账号登录态」和处理办法，不能让用户直接导入旧账号。
    @ViewBuilder
    private var addingBanner: some View {
        if browser?.isolationFailed == true {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.stv(13))
                    .foregroundStyle(STVTheme.accentWarm)
                Text("隔离会话没生效，当前页面可能仍是旧账号的登录态。不要直接点导入（会把旧账号重复导入）；请先在网页里退出当前账号，再登录要添加的账号，或关闭后重试，也可以改用「粘贴导入」。")
                    .font(.stv(12, weight: .medium))
                    .foregroundStyle(STVTheme.text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(STVTheme.warmSoft)
            .accessibilityIdentifier("login.isolationFailed")
        } else if isolationUnconfirmed {
            Text("没能确认当前登录状态，为避免串到旧账号，网页已用隔离会话打开：请登录要添加的账号；若页面显示的仍是旧账号，请先在网页里退出再登录，不要直接导入。")
                .font(.stv(12, weight: .medium))
                .foregroundStyle(STVTheme.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(STVTheme.accentSoft)
                .accessibilityIdentifier("login.isolationUnconfirmed")
        } else {
            Text("正在添加账号：网页以未登录状态打开，当前账号会保留，导入后可随时切换。")
                .font(.stv(12, weight: .medium))
                .foregroundStyle(STVTheme.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(STVTheme.accentSoft)
        }
    }

    private func prepare() async {
        var count: Int?
        var signedIn: Bool?
        var authState: CoreAuthState?
        var confirmed = false
        if MyDouyinCoreBuiltin.isLinked {
            do {
                authState = try await CoreModeClient.shared.authState(platform.mode)
                signedIn = authState?.signedIn
            } catch {
                signedIn = nil
            }
            do {
                count = try await CoreModeClient.shared.accounts(platform.mode).count
            } catch let apiError as CoreAPIError where apiError.isUnsupported || apiError.status == 404 {
                count = 0 // 旧内核无多账号：没有保存账号可串，按已确认处理。
            } catch {
                count = nil
            }
            confirmed = signedIn != nil && count != nil
        }
        // 已登录/已有保存账号时再导入 = 添加账号，必须隔离；
        // 登录态没确认成（内核未链接/查询失败）也按添加账号隔离打开，
        // 绝不静默回落共享会话把旧账号登录态带进来，并明确提示用户。
        // 只有确认未登录且无保存账号、且调用方没要求添加时，才用默认会话。
        let adding = addingAccount == true
            || (signedIn ?? false)
            || (count ?? 0) > 0
            || !confirmed
        isolationUnconfirmed = adding && !confirmed
        isAdding = adding
        savedAccountCount = count
        // 登录能力以内核 auth/status 为准：canQr/canImport 决定入口显隐。
        // 本地平台（电视直播）与内核无登录能力的平台给诚实说明，不画死按钮。
        if platform.isLocal {
            capability = .unsupported("\(platform.name)是本地平台：频道来自你导入的 m3u，没有平台账号，收藏与历史都保存在本机。")
        } else if !MyDouyinCoreBuiltin.isLinked {
            capability = .unsupported("当前安装包没有内置内核，无法登录\(platform.name)。编入内核后这里可以直接登录。")
        } else {
            let canQr = authState?.canQr ?? false
            // auth 查询失败时按静态配置兜底：有网页登录页的平台至少能导入 Cookie。
            let canImport = authState?.canImport ?? platform.supportsCookieLogin
            if canQr || canImport || platform.supportsCookieLogin {
                capability = .ready(canQr: canQr, canImport: canImport)
                // 默认入口：有网页登录保持原习惯；免登录平台（红果/人人）默认扫码。
                if platform.supportsCookieLogin {
                    entry = .web
                } else if canQr {
                    entry = .qr // onChange(entry) 负责 startQR，避免双发
                } else {
                    entry = platform.mode == "renren" ? .token : .paste
                }
            } else if platform.mode == "tvbox" {
                capability = .unsupported("\(platform.name)没有平台账号：内容来自你添加的订阅片源，在片源管理里添加/切换即可，收藏与历史保存在本机。")
            } else {
                capability = .unsupported("当前内核不支持登录\(platform.name)（没有扫码或导入登录能力）。免登录内容照常可用，收藏与历史保存在本机；更新内核后可再试。")
            }
        }
        if platform.supportsCookieLogin, browser == nil {
            browser = CookieBrowser(
                url: Self.loginURL(for: platform), isolated: adding,
                hostSuffix: platform.cookieHost ?? "douyin.com")
        }
    }

    private func refreshClipboardHint() {
        clipboardHasText = UIPasteboard.general.hasStrings
    }

    // MARK: 导入

    private func signIn() {
        error = nil
        switch entry {
        case .web:
            guard let browser else { return }
            busy = true
            Task {
                let header = await browser.cookieHeader(hostSuffix: platform.cookieHost ?? "douyin.com")
                guard !header.isEmpty else {
                    await MainActor.run {
                        busy = false
                        error = "还没拿到登录 Cookie，先在页面里登录 \(platform.name)，再点导入。"
                    }
                    return
                }
                await importHeader(header, fromPaste: false)
            }
        case .token:
            let token = pasteText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else {
                error = "还没有粘贴 token，先复制 token 再点导入，或改用扫码登录。"
                return
            }
            busy = true
            Task { await importToken(token) }
        case .qr:
            break
        case .paste:
            switch CookiePasteParser.parse(pasteText) {
            case .failure(let failure):
                error = failure.message
            case .success(let header):
                busy = true
                Task { await importHeader(header, fromPaste: true) }
            }
        }
    }

    /// 两条入口共用：走现有 import 接口，成功后主动拉账号列表确认已保存。
    @MainActor
    private func importHeader(_ header: String, fromPaste: Bool) async {
        do {
            let state = try await CoreModeClient.shared.importCookies(platform.mode, cookieHeader: header)
            guard state.signedIn ?? false else {
                busy = false
                error = fromPaste
                    ? "内核没认出这份 Cookie：请确认粘贴的是登录 \(platform.name) 后完整的 Cookie（不要只粘一小段）。"
                    : "内核没认出这份 Cookie，请确认登录的是 \(platform.name) 的主站。"
                return
            }
            // 导入成功后主动拉 accounts 确认保存，不只信 import 的回包。
            do {
                let list = try await CoreModeClient.shared.accounts(platform.mode)
                savedAccountCount = list.count
                guard !list.isEmpty else {
                    busy = false
                    error = "内核返回已登录，但账号列表里没查到已保存账号，保存可能没成功。请重试导入，或关闭后到账号管理确认。"
                    return
                }
            } catch let apiError as CoreAPIError where apiError.isUnsupported || apiError.status == 404 {
                // 旧内核没有多账号接口：import 已确认登录，按成功处理。
            } catch let verifyError {
                busy = false
                error = "已导入登录，但确认账号保存时失败：\((verifyError as? LocalizedError)?.errorDescription ?? verifyError.localizedDescription)。可关闭后到账号管理确认。"
                return
            }
            busy = false
            account = state.account ?? "已登录"
        } catch {
            busy = false
            if error.isStaleAccount {
                // 导入期间账号已被另一次变更取代：不写错误态，关闭后按新账号确认。
                self.error = "账号状态已变化，请关闭登录页后到账号管理确认当前账号。"
            } else if let apiError = error as? CoreAPIError, apiError.isUnsupported || apiError.status == 404 {
                self.error = "当前内核不支持为\(platform.name)导入登录（\(apiError.message)），请更新内核后再试。"
            } else {
                self.error = "导入失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            }
        }
    }
    /// Token 导入（人人）：与 Cookie 导入同一确认语义。
    @MainActor
    private func importToken(_ token: String) async {
        do {
            let state = try await CoreModeClient.shared.importToken(platform.mode, token: token)
            busy = false
            guard state.signedIn ?? false else {
                error = "内核没认出这份 token，请确认粘贴的是登录\(platform.name)后的完整 token，或改用扫码登录。"
                return
            }
            account = state.account ?? "已登录"
        } catch {
            busy = false
            if error.isStaleAccount {
                self.error = "账号状态已变化，请关闭登录页后到账号管理确认当前账号。"
            } else if let apiError = error as? CoreAPIError, apiError.isUnsupported || apiError.status == 404 {
                self.error = "当前内核不支持为\(platform.name)导入登录（\(apiError.message)），请更新内核后再试。"
            } else {
                self.error = "导入失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            }
        }
    }
}

// MARK: - 粘贴 Cookie 解析

/// 把用户粘贴的文本归一成 Cookie 头。支持 `k=v; k=v`、每行一条、
/// 带 `Cookie:` 前缀、JSON 数组 `[{"name":…,"value":…}]` 与 JSON 对象。
/// 同名只留最后一条（粘贴文本里 sessionid 重复时以最后一份为准）。
enum CookiePasteParser {
    struct Failure: Error {
        let message: String
    }

    static func parse(_ raw: String) -> Result<String, Failure> {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return .failure(Failure(message: "还没有粘贴内容：先复制 Cookie 文本，再点「从剪贴板填入」或长按输入框粘贴。"))
        }
        if text.lowercased().hasPrefix("cookie:") {
            text = String(text.dropFirst("cookie:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var order: [String] = []
        var values: [String: String] = [:]
        func put(_ name: String, _ value: String) {
            let key = name.trimmingCharacters(in: .whitespaces)
            let val = value.trimmingCharacters(in: .whitespaces)
            guard isValidName(key), !val.isEmpty else { return }
            if values[key] == nil { order.append(key) }
            values[key] = val
        }

        if text.hasPrefix("[") || text.hasPrefix("{"),
           let data = text.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) {
            if let array = json as? [[String: Any]] {
                for item in array {
                    if let name = item["name"] as? String {
                        put(name, "\(item["value"] ?? "")")
                    }
                }
            } else if let object = json as? [String: Any] {
                for (name, value) in object where value is String || value is NSNumber {
                    put(name, "\(value)")
                }
            }
            guard !order.isEmpty else {
                return .failure(Failure(message: "这段 JSON 里没找到有效的 Cookie（需要 name/value 或键值对），请检查粘贴内容。"))
            }
        } else {
            var invalid = 0
            let tokens = text
                .components(separatedBy: CharacterSet(charactersIn: ";\n\r"))
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            for token in tokens {
                guard let eq = token.firstIndex(of: "=") else {
                    invalid += 1
                    continue
                }
                let name = String(token[..<eq])
                var value = String(token[token.index(after: eq)...])
                    .trimmingCharacters(in: .whitespaces)
                if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                    value = String(value.dropFirst().dropLast())
                }
                let before = values.count
                put(name, value)
                if values.count == before, values[name.trimmingCharacters(in: .whitespaces)] == nil {
                    invalid += 1
                }
            }
            guard !order.isEmpty else {
                return .failure(Failure(message: "没解析出 Cookie：需要 `name=value; name=value` 这样的文本（例如 sessionid=…），请确认复制的是登录后的 Cookie。"))
            }
            if invalid > order.count {
                return .failure(Failure(message: "粘贴内容里大部分不是 Cookie 格式（\(invalid) 段无法解析），请只粘贴 Cookie 文本本身。"))
            }
        }

        return .success(order.map { "\($0)=\(values[$0] ?? "")" }.joined(separator: "; "))
    }

    private static func isValidName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 128 else { return false }
        return name.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0)
        }
    }
}

// MARK: - 网页宿主

/// 网页区：加载中转圈、加载失败显形并可重试，不让用户对着白页猜。
private struct LoginWebPane: View {
    @ObservedObject var browser: CookieBrowser

    var body: some View {
        ZStack(alignment: .top) {
            CookieWebView(browser: browser)
            if browser.loading {
                DSSpinner(tint: STVTheme.accent)
                    .padding(10)
                    .background(STVTheme.sheet.opacity(0.9), in: Circle())
                    .padding(.top, 12)
            }
            if let lastError = browser.lastError, !browser.loading {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.stv(13))
                        .foregroundStyle(STVTheme.accentWarm)
                    Text("登录页加载失败：\(lastError)")
                        .font(.stv(12.5))
                        .foregroundStyle(STVTheme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("重试") {
                        DS.tick()
                        browser.reload()
                    }
                    .font(.stv(13, weight: .semibold))
                    .foregroundStyle(STVTheme.accent)
                    .buttonStyle(.plain)
                }
                .padding(12)
                .background(STVTheme.warmSoft, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                .padding(12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 一个轻量的 WKWebView 宿主：登录用，顺便读 Cookie。
/// `isolated=true`（添加账号）用 `.nonPersistent()` 数据仓，打开即未登录，
/// 且不污染默认会话；普通登录用默认数据仓，保持原行为。
final class CookieBrowser: NSObject, ObservableObject, WKNavigationDelegate {
    let webView: WKWebView
    private let initialURL: URL
    @Published var loading = false
    @Published var lastError: String?
    /// 要求隔离却回落到共享会话：数据仓是持久化的，或打开前就已有目标站的
    /// 登录 Cookie——页面很可能仍是旧账号登录态，父级必须明确提示用户。
    @Published private(set) var isolationFailed = false

    /// 各平台登录 Cookie 名（打开前探到即说明不是干净的隔离会话）。
    private static let loginCookieNames: Set<String> = [
        "sessionid", "sessionid_ss", "sid_tt", "uid_tt", "uid_tt_ss", "sid_guard",
        "sessdata", "bili_jct", "dedeuserid", "dedeuserid__ckmd5"
    ]

    init(url: URL, isolated: Bool = false, hostSuffix: String = "douyin.com") {
        initialURL = url
        let config = WKWebViewConfiguration()
        config.websiteDataStore = isolated ? .nonPersistent() : .default()
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        loading = true
        guard isolated else {
            webView.load(URLRequest(url: url))
            return
        }
        // 隔离实测：.nonPersistent 数据仓不该是持久化的；若回落成共享会话，
        // 立刻标记，父级横幅提示用户先退出旧账号再登录，不要直接导入。
        if webView.configuration.websiteDataStore.isPersistent {
            isolationFailed = true
            webView.load(URLRequest(url: url))
            return
        }
        // 加载前先探一遍 Cookie：干净的隔离仓里不该有目标站登录 Cookie，
        // 有就说明会话被共享了（旧账号登录态）。探完再加载，避免站点
        // 新下的访客 Cookie 误报。
        let suffix = hostSuffix.lowercased()
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            guard let self else { return }
            let hasLoginCookie = cookies.contains { cookie in
                var domain = cookie.domain.lowercased()
                if domain.hasPrefix(".") { domain.removeFirst() }
                let hostMatches = domain == suffix || domain.hasSuffix("." + suffix)
                    || suffix.hasSuffix("." + domain)
                let name = cookie.name.lowercased()
                return hostMatches && !cookie.value.isEmpty
                    && (Self.loginCookieNames.contains(name) || name.contains("session"))
            }
            DispatchQueue.main.async {
                if hasLoginCookie { self.isolationFailed = true }
                self.webView.load(URLRequest(url: url))
            }
        }
    }

    func reload() {
        lastError = nil
        loading = true
        if webView.url == nil {
            webView.load(URLRequest(url: initialURL))
        } else {
            webView.reload()
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        loading = true
        lastError = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading = false
        lastError = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        noteFailure(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        noteFailure(error)
    }

    private func noteFailure(_ error: Error) {
        // 跳转/重定向触发的取消不是加载失败，不上屏吓人。
        if (error as NSError).code == NSURLErrorCancelled { return }
        loading = false
        lastError = error.localizedDescription
    }

    /// 拼 Cookie 头：只取目标域名（及其子域）的 Cookie，同名去重只留一份——
    /// 优先域名最贴合的（sessionid 在多个子域各有一份时不拼出两份互相打架）。
    func cookieHeader(hostSuffix: String) async -> String {
        let store = webView.configuration.websiteDataStore.httpCookieStore
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            store.getAllCookies { continuation.resume(returning: $0) }
        }
        let suffix = hostSuffix.lowercased()
        func domain(of cookie: HTTPCookie) -> String {
            var domain = cookie.domain.lowercased()
            if domain.hasPrefix(".") { domain.removeFirst() }
            return domain
        }
        let mine = cookies.filter { cookie in
            let domain = domain(of: cookie)
            return domain == suffix
                || domain.hasSuffix("." + suffix)
                || suffix.hasSuffix("." + domain)
        }
        var order: [String] = []
        var best: [String: HTTPCookie] = [:]
        func score(_ cookie: HTTPCookie) -> (Int, Int, Int, Double) {
            let domain = domain(of: cookie)
            // 域名与目标完全一致最优先，其次域名越长越具体；再比 Secure 与过期时间。
            return (domain == suffix ? 1 : 0,
                    domain.count,
                    cookie.isSecure ? 1 : 0,
                    cookie.expiresDate?.timeIntervalSince1970 ?? 0)
        }
        for cookie in mine where !cookie.value.isEmpty {
            if let existing = best[cookie.name] {
                if score(cookie) > score(existing) { best[cookie.name] = cookie }
            } else {
                order.append(cookie.name)
                best[cookie.name] = cookie
            }
        }
        return order.compactMap { name in best[name].map { "\(name)=\($0.value)" } }
            .joined(separator: "; ")
    }
}

struct CookieWebView: UIViewRepresentable {
    @ObservedObject var browser: CookieBrowser

    func makeUIView(context: Context) -> WKWebView { browser.webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
