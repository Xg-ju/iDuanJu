import SwiftUI
import UIKit

/// 内核代理设置：TikTok / YouTube 与部分插件要海外代理。
///
/// 这不是本地摆设——保存走内核 `PUT /api/v1/settings` 的 `proxyUrl`，
/// 内核校验格式后立刻下发给已建模式与插件（`applySettings`）。
/// 内核未内置时明确说明不可用，不假装保存成功。
///
/// 人性化约定（1.0.60 追加）：
/// - 格式即时校验且说人话：缺协议 / 协议不支持 / 缺主机 / 端口非数字或越界 /
///   全角符号 / 多余空格 / 带路径，各有各的提示，能一键修的给一键修按钮；
///   还在打字（没写出 `://`）时只做中性引导，不一上来就标红。
/// - 「测试连通」用当前填写（未保存也行）经代理真实请求 Google 204，
///   结果显形（通了+耗时 / 哪一步失败+怎么办）；https:// 代理系统无法直测，
///   明说不假测。测试只发请求，绝不保存、不改内核配置。
/// - 保存成功/失败明确区分（颜色+文案+触觉），成功回显生效配置且密码打码；
///   改了字段后旧的「已保存」立刻消失，并提示有未保存修改。
/// - 读取现有配置失败时保存禁用、字段不动，绝不拿空值清空已有配置。
struct CoreProxySettingsSheet: View {
    /// 保存成功（或点「仍然进入」）后回调；切换 sheet 用它决定是否进入平台。
    var onSaved: ((String) -> Void)? = nil
    /// 从某个需代理平台点进来时带上平台名，文案更具体。
    var forPlatform: DiscoverPlatform? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var proxy = ""
    @State private var region = ""
    @State private var tvboxUseProxy = false
    @State private var loaded = false
    /// 读取现有配置失败：此时字段里是空的，绝不能保存——会把内核里已有配置清空。
    @State private var loadFailed = false
    @State private var busy = false
    @State private var error: String?
    /// 保存成功的回显文案（已打码）；字段一改就清掉，避免「已保存」误导。
    @State private var savedMessage: String?
    /// 上次读到/保存成功的快照，用来判断「有未保存修改」。
    @State private var snapshot: Snapshot?
    @State private var testing = false
    @State private var testOutcome: ProxyTestOutcome?
    @State private var testTask: Task<Void, Never>?
    @FocusState private var proxyFocused: Bool

    private struct Snapshot: Equatable {
        var proxy: String
        var region: String
        var tvboxUseProxy: Bool
    }

    private var linked: Bool { MyDouyinCoreBuiltin.isLinked }
    private var trimmedProxy: String { proxy.trimmingCharacters(in: .whitespaces) }
    private var trimmedRegion: String {
        region.trimmingCharacters(in: .whitespaces).uppercased()
    }
    private var validation: ProxyValidation { ProxyValidation.validate(trimmedProxy) }
    private var regionValid: Bool {
        trimmedRegion.isEmpty
            || (trimmedRegion.count == 2 && trimmedRegion.allSatisfy { $0.isLetter && $0.isASCII })
    }
    private var currentSnapshot: Snapshot {
        Snapshot(proxy: trimmedProxy, region: trimmedRegion, tvboxUseProxy: tvboxUseProxy)
    }
    private var dirty: Bool {
        guard let snapshot else { return false }
        return snapshot != currentSnapshot
    }
    private var canSave: Bool {
        linked && !busy && loaded && !loadFailed && validation.isSaveable && regionValid
    }
    private var canTest: Bool {
        linked && !busy && !testing && loaded && !loadFailed && validation.isSaveable
    }

    var body: some View {
        AppModalContainer(
            title: "代理设置",
            cancelTitle: "取消",
            confirmTitle: busy ? "保存中…" : (dirty ? "保存修改" : "保存"),
            confirmDisabled: !canSave,
            onCancel: { dismiss() },
            onConfirm: { save() }
        ) {
            VStack(alignment: .leading, spacing: 16) {
                intro
                if !linked {
                    notice(kind: .warning, icon: "minus.circle",
                           text: "内核未内置，代理设置暂不可用。TikTok / YouTube 需要内核 + 海外代理才能打开。")
                } else if !loaded && error == nil {
                    HStack(spacing: 8) {
                        DSSpinner(tint: STVTheme.accent)
                        Text("正在读取内核设置…").font(.stv(13)).foregroundStyle(STVTheme.secondary)
                    }
                } else if loadFailed {
                    // 读失败不展示空表单：保存已被禁用，重读成功前不碰已有配置。
                    VStack(alignment: .leading, spacing: 10) {
                        Text("没读到内核里现有的代理配置。为避免把已有配置清空，保存已禁用；请重试读取。")
                            .font(.stv(13))
                            .foregroundStyle(STVTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button {
                            DS.tick()
                            Task { await load() }
                        } label: {
                            Text("重试读取")
                                .font(.stv(13, weight: .semibold))
                                .foregroundStyle(STVTheme.accent)
                                .padding(.horizontal, 14)
                                .frame(height: 36)
                                .background(STVTheme.accentSoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)
                    }
                } else {
                    proxyField
                    testRow
                    regionField
                    tvboxToggle
                    if dirty && savedMessage == nil {
                        Text("有未保存的修改，点右上角「保存修改」后才生效。")
                            .font(.stv(11))
                            .foregroundStyle(STVTheme.accentWarm)
                    }
                }
                if let error {
                    notice(kind: .warning, icon: "exclamationmark.triangle.fill", text: error)
                }
                if let savedMessage {
                    notice(kind: .success, icon: "checkmark.circle.fill", text: savedMessage)
                }
                if forPlatform != nil {
                    Button {
                        DS.tick()
                        onSaved?(trimmedProxy)
                        dismiss()
                    } label: {
                        Text("不设置代理，仍然进入\(forPlatform?.name ?? "")")
                            .font(.stv(14, weight: .medium))
                            .foregroundStyle(STVTheme.secondary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 42)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, DS.Space.page)
            .padding(.top, 14)
        }
        .presentationDetents([.fraction(0.56), .large])
        .task { await load() }
        .onDisappear { testTask?.cancel() }
        .onChange(of: proxy) { _ in fieldEdited() }
        .onChange(of: region) { _ in fieldEdited() }
        .onChange(of: tvboxUseProxy) { _ in fieldEdited() }
        .accessibilityIdentifier("screen.proxySettings")
    }

    /// 字段一改，旧结论全部作废：保存成功回显、保存失败原因、测试结果
    /// 都只对改之前的填写成立，留着只会误导。
    private func fieldEdited() {
        savedMessage = nil
        error = nil
        testOutcome = nil
    }

    private var intro: some View {
        Text(forPlatform.map { "\($0.name) 需要海外代理。填好代理地址保存到内核后即可进入；留空则跟随系统代理。" }
             ?? "TikTok / YouTube 与部分插件需要海外代理。代理保存在内核里，插件市场下载也走它；留空则跟随系统代理。")
            .font(.stv(13))
            .foregroundStyle(STVTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - 代理地址字段（即时校验 + 人话错误 + 一键修）

    private var proxyField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("代理地址").font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.text)
            HStack(spacing: 8) {
                Image(systemName: "network").font(.stv(14)).foregroundStyle(STVTheme.tertiary)
                TextField("http://127.0.0.1:7890 或 socks5://…", text: $proxy)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .font(.stv(14))
                    .foregroundStyle(STVTheme.text)
                    .focused($proxyFocused)
                if case .valid = validation, !trimmedProxy.isEmpty {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.stv(14))
                        .foregroundStyle(STVTheme.ok)
                        .accessibilityLabel("格式正确")
                }
                if !trimmedProxy.isEmpty {
                    Button {
                        proxy = ""
                        DS.tick()
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(STVTheme.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空代理")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                .stroke(borderColor, lineWidth: 0.7))
            proxyHint
            if trimmedProxy.isEmpty {
                quickFillRow
            }
        }
    }

    /// 还在打字、连 `://` 都没写出来时不标红，只给中性引导。
    private var softInvalid: Bool {
        if case .invalid = validation {
            return proxyFocused && !trimmedProxy.contains("://")
        }
        return false
    }

    private var borderColor: Color {
        if case .invalid = validation, !softInvalid { return STVTheme.accentWarm }
        return STVTheme.glassBorder
    }

    @ViewBuilder
    private var proxyHint: some View {
        switch validation {
        case .empty:
            hintText("留空 = 跟随系统代理。支持 http / https / socks5 / socks5h，可带账号密码（http://user:pass@host:port）。",
                     color: STVTheme.tertiary)
        case .incomplete(let message):
            hintText(message, color: STVTheme.tertiary)
        case .valid(_, let warning):
            if let warning {
                hintText(warning, color: STVTheme.accentWarm)
            } else {
                hintText("格式没问题。保存前可以先点下面「测试连通」，确认代理真的通。",
                         color: STVTheme.tertiary)
            }
        case .invalid(let message, let fixTitle, let fixedValue):
            VStack(alignment: .leading, spacing: 6) {
                hintText(message, color: softInvalid ? STVTheme.tertiary : STVTheme.accentWarm)
                if let fixTitle, let fixedValue {
                    Button {
                        proxy = fixedValue
                        DS.tick()
                    } label: {
                        Text(fixTitle)
                            .font(.stv(12, weight: .semibold))
                            .foregroundStyle(STVTheme.accent)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background(STVTheme.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func hintText(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.stv(11))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// 本地代理最常见的两个写法，免得手敲一长串还敲错。
    private var quickFillRow: some View {
        HStack(spacing: 8) {
            Text("常用本地代理：").font(.stv(11)).foregroundStyle(STVTheme.tertiary)
            ForEach(["http://127.0.0.1:7890", "socks5://127.0.0.1:1080"], id: \.self) { value in
                Button {
                    proxy = value
                    DS.tick()
                } label: {
                    Text(value)
                        .font(.stv(11, weight: .medium))
                        .foregroundStyle(STVTheme.accent)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(STVTheme.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - 测试连通（真实请求，结果显形）

    private var testRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    DS.tick()
                    testProxy()
                } label: {
                    HStack(spacing: 6) {
                        if testing {
                            DSSpinner(size: 14, tint: STVTheme.accent)
                        } else {
                            Image(systemName: "bolt.horizontal.circle").font(.stv(14))
                        }
                        Text(testing ? "测试中…" : "测试连通")
                            .font(.stv(13, weight: .semibold))
                    }
                    .foregroundStyle(canTest ? STVTheme.accent : STVTheme.tertiary)
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .background(STVTheme.accentSoft, in: Capsule())
                    .opacity(canTest ? 1 : 0.55)
                }
                .buttonStyle(.plain)
                .disabled(!canTest)
                .accessibilityLabel("测试代理连通性")
                Text(testing
                     ? "正在经代理请求 Google，最多等 10 秒…"
                     : (trimmedProxy.isEmpty
                        ? "未填代理时测的是当前网络（系统代理/直连）。"
                        : "用上面填写的地址实测，不用先保存。"))
                    .font(.stv(11))
                    .foregroundStyle(STVTheme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            if let testOutcome {
                notice(kind: testOutcome.kind,
                       icon: testOutcome.icon,
                       text: testOutcome.message)
            }
        }
    }

    private func testProxy() {
        guard canTest else { return }
        let target = trimmedProxy
        let endpoint: ProxyEndpoint?
        switch validation {
        case .empty:
            endpoint = nil
        case .valid(let value, _):
            endpoint = value
        case .incomplete, .invalid:
            return
        }
        // https:// 是「加密连到代理服务器」，URLSession 的代理字典表达不了，
        // 硬测会测成普通 http 代理、结论是假的——明说，不假测。
        if endpoint?.scheme == "https" {
            testOutcome = .warning(
                "https:// 代理没法在保存前直测（系统不支持这种测法），这里不假装测过。先保存，再打开 TikTok / YouTube 验证；打不开就回来改地址或换 http / socks5 代理。")
            return
        }
        testing = true
        testOutcome = nil
        testTask = Task {
            let outcome = await ProxyConnectivityTester.test(endpoint: endpoint)
            await MainActor.run {
                testing = false
                // 测试期间改过地址：结果对新填写不成立，直接丢弃不显形。
                guard trimmedProxy == target else { return }
                var result = outcome
                if case .success(let message) = outcome,
                   snapshot?.proxy != target {
                    result = .success(message + "还没保存，记得点右上角保存后才生效。")
                }
                testOutcome = result
                switch result {
                case .success:
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                case .warning:
                    UINotificationFeedbackGenerator().notificationOccurred(.warning)
                case .failure:
                    UINotificationFeedbackGenerator().notificationOccurred(.error)
                }
            }
        }
    }

    // MARK: - 地区 / TVBox

    private var regionField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("TikTok 地区").font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.text)
            HStack(spacing: 8) {
                Image(systemName: "globe").font(.stv(14)).foregroundStyle(STVTheme.tertiary)
                TextField("US", text: $region)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.stv(14))
                    .foregroundStyle(STVTheme.text)
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(STVTheme.glass, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                .stroke(regionValid ? STVTheme.glassBorder : STVTheme.accentWarm, lineWidth: 0.7))
            Text(regionValid
                 ? "国家/地区码，决定 TikTok For You 的地区内容；与代理出口地区一致效果最好。留空则由内核决定。"
                 : "地区码是两个英文字母，如 US / JP / HK；不确定就清空留空。")
                .font(.stv(11))
                .foregroundStyle(regionValid ? STVTheme.tertiary : STVTheme.accentWarm)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var tvboxToggle: some View {
        Toggle(isOn: $tvboxUseProxy) {
            VStack(alignment: .leading, spacing: 2) {
                Text("TVBox 也走代理").font(.stv(14)).foregroundStyle(STVTheme.text)
                Text("默认直连；订阅源在海外时再打开。")
                    .font(.stv(11)).foregroundStyle(STVTheme.tertiary)
            }
        }
        .tint(STVTheme.accent)
    }

    // MARK: - 提示条（成功/警告/信息分开配色，不再把成功画成警告）

    private func notice(kind: ProxyNoticeKind, icon: String, text: String) -> some View {
        let foreground: Color
        let background: Color
        switch kind {
        case .success:
            foreground = STVTheme.ok
            background = STVTheme.okSoft
        case .warning:
            foreground = STVTheme.accentWarm
            background = STVTheme.warmSoft
        case .info:
            foreground = STVTheme.accent
            background = STVTheme.accentSoft
        }
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).font(.stv(13)).foregroundStyle(foreground)
            Text(text).font(.stv(12)).foregroundStyle(STVTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(background, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
    }

    // MARK: - 读 / 存

    private func load() async {
        guard linked else { loaded = true; return }
        loaded = false
        error = nil
        do {
            let settings = try await CoreModeClient.shared.coreSettings()
            proxy = settings.proxyUrl ?? ""
            region = settings.tiktokRegion ?? ""
            tvboxUseProxy = settings.tvboxUseProxy ?? false
            snapshot = Snapshot(proxy: trimmedProxy, region: trimmedRegion,
                                tvboxUseProxy: tvboxUseProxy)
            loadFailed = false
            loaded = true
        } catch {
            // 读失败：字段保持原样、loadFailed 挡住保存，绝不拿空值覆盖已有配置。
            loadFailed = true
            self.error = "读取内核设置失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            loaded = true
        }
    }

    private func save() {
        guard canSave else { return }
        busy = true
        error = nil
        savedMessage = nil
        let submitted = currentSnapshot
        Task {
            do {
                let settings = try await CoreModeClient.shared.updateCoreSettings(
                    proxyUrl: submitted.proxy,
                    tiktokRegion: submitted.region,
                    tvboxUseProxy: submitted.tvboxUseProxy
                )
                await MainActor.run {
                    busy = false
                    snapshot = submitted
                    let effective = settings.proxyUrl ?? submitted.proxy
                    // 保存途中又改了字段：说清存的是刚才那版，新改动还没存。
                    savedMessage = currentSnapshot == submitted
                        ? Self.savedSummary(effectiveProxy: effective)
                        : "刚才那版已保存并立刻生效；你刚改的内容还没保存。"
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    DiscoverStatusStore.shared.noteProxy(effective)
                    onSaved?(effective)
                    if forPlatform != nil { dismiss() }
                }
            } catch {
                await MainActor.run {
                    busy = false
                    let detail = (error as? LocalizedError)?.errorDescription
                        ?? error.localizedDescription
                    self.error = "保存没成功：\(detail)。可以再点一次保存；不放心的话关掉重开本页，核对是不是原来的配置。"
                    UINotificationFeedbackGenerator().notificationOccurred(.error)
                }
            }
        }
    }

    /// 保存成功回显：说清生效的是什么，密码永远打码不回显。
    private static func savedSummary(effectiveProxy: String) -> String {
        let trimmed = effectiveProxy.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            return "已保存并立刻生效：不使用代理，跟随系统。"
        }
        if case .valid(let endpoint, _) = ProxyValidation.validate(trimmed) {
            return "已保存并立刻生效：\(endpoint.maskedDisplay)。"
        }
        return "已保存到内核，立刻生效。"
    }
}

// MARK: - 代理地址解析 / 校验

/// 解析成功的代理端点。`port` 为 nil 表示没写端口、走协议默认端口。
private struct ProxyEndpoint {
    var scheme: String
    var host: String
    var port: Int?
    var user: String?
    var password: String?

    var effectivePort: Int {
        if let port { return port }
        switch scheme {
        case "https": return 443
        case "socks5", "socks5h": return 1080
        default: return 80
        }
    }

    var hostPort: String {
        let shownHost = host.contains(":") ? "[\(host)]" : host
        return "\(shownHost):\(effectivePort)"
    }

    /// 回显用：带账号但密码打码。
    var maskedDisplay: String {
        var auth = ""
        if let user, !user.isEmpty {
            auth = password == nil ? "\(user)@" : "\(user):•••@"
        }
        let shownHost = host.contains(":") ? "[\(host)]" : host
        let shownPort = port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(auth)\(shownHost)\(shownPort)"
    }
}

private enum ProxyValidation {
    case empty
    /// 还在打字（如只敲了 "htt"）：中性引导，不算错、也不能保存。
    case incomplete(String)
    /// 格式成立；warning 是「能存但多半不是你想要的」（如没写端口）。
    case valid(ProxyEndpoint, warning: String?)
    /// 格式不成立；能一键修的带修复按钮文案与修好的值。
    case invalid(message: String, fixTitle: String?, fixedValue: String?)

    var isSaveable: Bool {
        switch self {
        case .empty, .valid: return true
        case .incomplete, .invalid: return false
        }
    }

    static func validate(_ raw: String) -> ProxyValidation {
        if raw.isEmpty { return .empty }

        // 中文键盘最常见的坑：全角符号混进地址。
        let fullwidth: [Character: Character] = [
            "：": ":", "／": "/", "。": ".", "＠": "@", "？": "?", "＃": "#",
        ]
        if raw.contains(where: { fullwidth[$0] != nil }) {
            let fixed = String(raw.map { fullwidth[$0] ?? $0 })
            return .invalid(
                message: "地址里有中文全角符号（：／。这类），代理地址要用英文半角符号。",
                fixTitle: "一键改成半角符号", fixedValue: fixed)
        }
        if raw.contains(where: { $0.isWhitespace }) {
            let fixed = String(raw.filter { !$0.isWhitespace })
            return .invalid(
                message: "地址中间有空格，多半是复制时带进来的，删掉空格再试。",
                fixTitle: "去掉空格", fixedValue: fixed)
        }

        guard let schemeRange = raw.range(of: "://") else {
            let lower = raw.lowercased()
            let schemes = ["http://", "https://", "socks5://", "socks5h://"]
            if schemes.contains(where: { $0.hasPrefix(lower) }) {
                return .incomplete("继续输入，如 http://127.0.0.1:7890 或 socks5://127.0.0.1:1080。")
            }
            if let bad = raw.range(of: ":/") ?? raw.range(of: ":\\") {
                var fixed = raw
                fixed.replaceSubrange(bad, with: "://")
                return .invalid(
                    message: "协议后面应该是 ://（冒号加两个斜杠）。",
                    fixTitle: "改成 ://", fixedValue: fixed)
            }
            return .invalid(
                message: "少了协议开头。本地代理一般填 http://127.0.0.1:7890，SOCKS 填 socks5://127.0.0.1:1080。",
                fixTitle: "补上 http://", fixedValue: "http://" + raw)
        }

        let scheme = raw[..<schemeRange.lowerBound].lowercased()
        let rest = String(raw[schemeRange.upperBound...])

        if scheme == "socks" {
            return .invalid(
                message: "SOCKS 代理要写 socks5://，不是 socks://。",
                fixTitle: "改成 socks5://",
                fixedValue: "socks5://" + rest)
        }
        if ["ss", "ssr", "vmess", "vless", "trojan", "hysteria", "hysteria2", "tuic"].contains(scheme) {
            return .invalid(
                message: "「\(scheme)://」是订阅/节点协议，内核不认。请先在代理软件里开启本地 HTTP 或 SOCKS 端口，再把 127.0.0.1:端口 填到这里。",
                fixTitle: nil, fixedValue: nil)
        }
        guard ["http", "https", "socks5", "socks5h"].contains(scheme) else {
            return .invalid(
                message: "协议「\(scheme)」不支持，只支持 http / https / socks5 / socks5h。",
                fixTitle: nil, fixedValue: nil)
        }
        if rest.isEmpty {
            return .invalid(
                message: "协议后面还差代理服务器地址，如 \(scheme)://127.0.0.1:7890。",
                fixTitle: nil, fixedValue: nil)
        }

        // 权威部分（账号@主机:端口）之后不该有路径/参数。
        let authorityEnd = rest.firstIndex(where: { "/?#".contains($0) }) ?? rest.endIndex
        let authority = String(rest[..<authorityEnd])
        let remainder = String(rest[authorityEnd...])
        if !remainder.isEmpty && remainder != "/" {
            return .invalid(
                message: "代理地址不需要路径或参数，只保留到端口为止，如 \(scheme)://127.0.0.1:7890。",
                fixTitle: "只保留地址部分",
                fixedValue: "\(scheme)://\(authority)")
        }

        // 账号密码（可选）：user[:pass]@host:port
        var hostPort = authority
        var user: String?
        var password: String?
        if let at = authority.lastIndex(of: "@") {
            let userinfo = String(authority[..<at])
            hostPort = String(authority[authority.index(after: at)...])
            if userinfo.isEmpty {
                return .invalid(
                    message: "「@」前面还差账号。没有账号密码就把「@」也删掉，只留主机:端口。",
                    fixTitle: nil, fixedValue: nil)
            }
            if let colon = userinfo.firstIndex(of: ":") {
                user = String(userinfo[..<colon]).removingPercentEncoding
                    ?? String(userinfo[..<colon])
                let rawPassword = String(userinfo[userinfo.index(after: colon)...])
                password = rawPassword.removingPercentEncoding ?? rawPassword
            } else {
                user = userinfo.removingPercentEncoding ?? userinfo
            }
        }
        if hostPort.isEmpty {
            return .invalid(
                message: "还差代理服务器地址（主机），如 127.0.0.1 或 proxy.example.com。",
                fixTitle: nil, fixedValue: nil)
        }

        // 主机与端口（支持 [IPv6]:端口）。
        var host: String
        var portText: String?
        if hostPort.hasPrefix("[") {
            guard let close = hostPort.firstIndex(of: "]") else {
                return .invalid(
                    message: "IPv6 地址少了右括号，应写成 [::1]:7890 这样。",
                    fixTitle: nil, fixedValue: nil)
            }
            host = String(hostPort[hostPort.index(after: hostPort.startIndex)..<close])
            let after = String(hostPort[hostPort.index(after: close)...])
            if after.isEmpty {
                portText = nil
            } else if after.hasPrefix(":") {
                portText = String(after.dropFirst())
            } else {
                return .invalid(
                    message: "IPv6 地址后面应直接跟 :端口，如 [::1]:7890。",
                    fixTitle: nil, fixedValue: nil)
            }
            if host.isEmpty {
                return .invalid(
                    message: "还差代理服务器地址（主机），如 127.0.0.1 或 proxy.example.com。",
                    fixTitle: nil, fixedValue: nil)
            }
        } else {
            let parts = hostPort.split(separator: ":", omittingEmptySubsequences: false)
            if parts.count > 2 {
                return .invalid(
                    message: "地址里冒号太多了。主机和端口之间只用一个冒号；IPv6 请写成 [::1]:7890。",
                    fixTitle: nil, fixedValue: nil)
            }
            host = String(parts[0])
            portText = parts.count == 2 ? String(parts[1]) : nil
            if host.isEmpty {
                return .invalid(
                    message: "还差代理服务器地址（主机），如 127.0.0.1 或 proxy.example.com。",
                    fixTitle: nil, fixedValue: nil)
            }
            if let bad = host.first(where: { !($0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".")) }) {
                if bad == "_" {
                    return .invalid(
                        message: "主机名里不能有下划线「_」，检查一下是不是抄错了。",
                        fixTitle: nil, fixedValue: nil)
                }
                return .invalid(
                    message: "主机名里有不该出现的字符「\(bad)」，主机只能是 IP 或域名，如 127.0.0.1、proxy.example.com。",
                    fixTitle: nil, fixedValue: nil)
            }
            // 四段纯数字按 IPv4 查，每段 0–255。
            let octets = host.split(separator: ".", omittingEmptySubsequences: false)
            if octets.count == 4,
               octets.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isNumber } }),
               octets.contains(where: { (Int($0) ?? 999) > 255 }) {
                return .invalid(
                    message: "IP 地址不对：每段要在 0–255 之间，检查一下是不是多打了数字。",
                    fixTitle: nil, fixedValue: nil)
            }
        }

        var port: Int?
        if let portText {
            if portText.isEmpty {
                return .invalid(
                    message: "冒号后面还差端口数字，如 :7890（Clash 常用）或 :1080（SOCKS 常用）。",
                    fixTitle: nil, fixedValue: nil)
            }
            guard portText.allSatisfy({ $0.isNumber }), let value = Int(portText) else {
                return .invalid(
                    message: "端口只能是数字，你填的是「\(portText)」。本地代理常见端口是 7890 / 1080。",
                    fixTitle: nil, fixedValue: nil)
            }
            guard (1...65535).contains(value) else {
                return .invalid(
                    message: "端口要在 1–65535 之间，你填的是 \(value)，检查一下是不是多打了一位。",
                    fixTitle: nil, fixedValue: nil)
            }
            port = value
        }

        let endpoint = ProxyEndpoint(scheme: scheme, host: host, port: port,
                                     user: user, password: password)
        let warning = port == nil
            ? "没写端口，将按 \(scheme) 默认端口 \(endpoint.effectivePort) 连接；本地代理一般要写端口，如 :7890。"
            : nil
        return .valid(endpoint, warning: warning)
    }
}

/// 提示条配色类别：成功/警告/信息分开，不把成功画成警告。
private enum ProxyNoticeKind { case success, warning, info }

// MARK: - 连通性测试（真实请求）

private enum ProxyTestOutcome {
    case success(String)
    case warning(String)
    case failure(String)

    var message: String {
        switch self {
        case .success(let text), .warning(let text), .failure(let text): return text
        }
    }
    var icon: String {
        switch self {
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .failure: return "xmark.octagon.fill"
        }
    }
    var kind: ProxyNoticeKind {
        switch self {
        case .success: return .success
        case .warning, .failure: return .warning
        }
    }
}

/// 用候选代理真实请求 Google 的 generate_204：能拿到 HTTP 响应才算通，
/// 不是只 ping 一下代理端口。只发请求，不保存、不改内核任何配置。
private enum ProxyConnectivityTester {
    static func test(endpoint: ProxyEndpoint?) async -> ProxyTestOutcome {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 12
        config.waitsForConnectivity = false
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        if let endpoint {
            config.connectionProxyDictionary = proxyDictionary(for: endpoint)
        }
        let delegate = ProxyAuthDelegate(endpoint: endpoint)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: URL(string: "https://www.google.com/generate_204")!)
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let via = endpoint.map { "经 \($0.hostPort) " } ?? ""
        let start = Date()
        do {
            let (_, response) = try await session.data(for: request)
            let elapsed = Int(Date().timeIntervalSince(start) * 1000)
            guard let http = response as? HTTPURLResponse else {
                return .failure("测试没拿到正常响应。检查代理软件是否开启、地址和端口是否填对，再测一次。")
            }
            switch http.statusCode {
            case 200...399:
                if let endpoint {
                    return .success("代理通了：\(via)访问 Google 成功，用时 \(elapsed) ms。")
                }
                return .success("当前网络能访问 Google，用时 \(elapsed) ms（未填代理，走系统代理/直连）。TikTok 若仍打不开，再填海外代理。")
            case 407:
                return .failure("代理要求账号密码（HTTP 407）。把账号密码写进地址，如 http://user:pass@\(endpoint?.hostPort ?? "host:port")，或检查现有账号密码是否正确。")
            case 500...599:
                return .warning("能连上代理，但出口失败（HTTP \(http.statusCode)），节点可能不可用。换个节点或检查代理软件的规则后再测。")
            default:
                return .warning("能连通，但目标站拒绝了请求（HTTP \(http.statusCode)），出口地区可能不受支持。换个地区的节点再测。")
            }
        } catch let error as URLError {
            return .failure(humanMessage(for: error, endpoint: endpoint, via: via))
        } catch {
            return .failure("测试失败：\(error.localizedDescription)。检查代理软件是否开启、地址和端口是否填对，再测一次。")
        }
    }

    private static func proxyDictionary(for endpoint: ProxyEndpoint) -> [AnyHashable: Any] {
        switch endpoint.scheme {
        case "socks5", "socks5h":
            var dict: [AnyHashable: Any] = [
                "SOCKSEnable": 1,
                "SOCKSProxy": endpoint.host,
                "SOCKSPort": endpoint.effectivePort,
                "HTTPEnable": 0,
                "HTTPSEnable": 0,
            ]
            if let user = endpoint.user, !user.isEmpty {
                dict["SOCKSUser"] = user
                dict["SOCKSPassword"] = endpoint.password ?? ""
            }
            return dict
        default: // http（https 在调用方已拦下，不会走到这里）
            return [
                "HTTPEnable": 1,
                "HTTPProxy": endpoint.host,
                "HTTPPort": endpoint.effectivePort,
                "HTTPSEnable": 1,
                "HTTPSProxy": endpoint.host,
                "HTTPSPort": endpoint.effectivePort,
                "SOCKSEnable": 0,
            ]
        }
    }

    private static func humanMessage(for error: URLError,
                                     endpoint: ProxyEndpoint?,
                                     via: String) -> String {
        let target = endpoint?.hostPort ?? "当前网络"
        switch error.code {
        case .timedOut:
            return "测试超时：\(target) 没响应。检查代理软件是否开启、端口是否填对（Clash 常用 7890），或换个节点再测。"
        case .cannotConnectToHost, .networkConnectionLost:
            return "连不上 \(target)：代理可能没开启，或地址/端口填错。先在代理软件里确认本地端口，再回来核对。"
        case .cannotFindHost, .dnsLookupFailed:
            return "找不到代理服务器「\(endpoint?.host ?? "")」：域名可能填错，或当前网络解析不了它。本地代理请填 127.0.0.1。"
        case .notConnectedToInternet:
            return "设备当前没有网络连接，先连上 Wi-Fi / 蜂窝网络再测。"
        case .secureConnectionFailed, .serverCertificateUntrusted,
             .serverCertificateHasBadDate, .serverCertificateNotYetValid,
             .serverCertificateHasUnknownRoot:
            return "能连上代理，但加密连接（TLS）失败，出口可能被拦截或节点异常。换个节点再测。"
        case .userAuthenticationRequired:
            return "代理要求账号密码。把账号密码写进地址，如 http://user:pass@\(target)，或检查现有账号密码是否正确。"
        case .cancelled:
            return "测试已取消。"
        default:
            return "测试失败：\(via)没能完成请求（\(error.localizedDescription)）。检查代理软件是否开启、地址和端口是否填对，再测一次。"
        }
    }
}

/// HTTP 代理的账号密码走认证挑战；只把凭据给代理主机本身，
/// 绝不答目标站的认证挑战。
private final class ProxyAuthDelegate: NSObject, URLSessionTaskDelegate {
    private let endpoint: ProxyEndpoint?

    init(endpoint: ProxyEndpoint?) {
        self.endpoint = endpoint
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard let endpoint,
              let user = endpoint.user, !user.isEmpty,
              challenge.previousFailureCount == 0,
              challenge.protectionSpace.host.caseInsensitiveCompare(endpoint.host) == .orderedSame
        else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(
            .useCredential,
            URLCredential(user: user, password: endpoint.password ?? "", persistence: .none))
    }
}
