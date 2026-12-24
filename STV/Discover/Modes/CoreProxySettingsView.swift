import SwiftUI

/// 内核代理设置：TikTok / YouTube 与部分插件要海外代理。
///
/// 这不是本地摆设——保存走内核 `PUT /api/v1/settings` 的 `proxyUrl`，
/// 内核校验格式后立刻下发给已建模式与插件（`applySettings`）。
/// 内核未内置时明确说明不可用，不假装保存成功。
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
    @State private var busy = false
    @State private var error: String?
    @State private var saved = false

    private var linked: Bool { MyDouyinCoreBuiltin.isLinked }
    private var trimmedProxy: String { proxy.trimmingCharacters(in: .whitespaces) }
    private var proxyLooksValid: Bool {
        if trimmedProxy.isEmpty { return true }
        guard let url = URL(string: trimmedProxy),
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "socks5", "socks5h"].contains(scheme),
              url.host != nil else { return false }
        return true
    }

    var body: some View {
        AppModalContainer(
            title: "代理设置",
            cancelTitle: "取消",
            confirmTitle: busy ? "保存中…" : "保存",
            confirmDisabled: !linked || busy || !loaded || !proxyLooksValid,
            onCancel: { dismiss() },
            onConfirm: { save() }
        ) {
            VStack(alignment: .leading, spacing: 16) {
                intro
                if !linked {
                    notice(icon: "minus.circle",
                           text: "内核未内置，代理设置暂不可用。TikTok / YouTube 需要内核 + 海外代理才能打开。")
                } else if !loaded && error == nil {
                    HStack(spacing: 8) {
                        DSSpinner(tint: STVTheme.accent)
                        Text("正在读取内核设置…").font(.stv(13)).foregroundStyle(STVTheme.secondary)
                    }
                } else {
                    proxyField
                    regionField
                    tvboxToggle
                }
                if let error {
                    notice(icon: "exclamationmark.triangle.fill", text: error)
                }
                if saved {
                    notice(icon: "checkmark.circle.fill", text: "已保存到内核，立刻生效。")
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
        .presentationDetents([.medium, .large])
        .task { await load() }
        .accessibilityIdentifier("screen.proxySettings")
    }

    private var intro: some View {
        Text(forPlatform.map { "\($0.name) 需要海外代理。填好代理地址保存到内核后即可进入；留空则跟随系统代理。" }
             ?? "TikTok / YouTube 与部分插件需要海外代理。代理保存在内核里，插件市场下载也走它；留空则跟随系统代理。")
            .font(.stv(13))
            .foregroundStyle(STVTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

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
                .stroke(proxyLooksValid ? STVTheme.glassBorder : STVTheme.accentWarm, lineWidth: 0.7))
            Text(proxyLooksValid
                 ? "支持 http / https / socks5 / socks5h，可带账号密码（http://user:pass@host:port）。"
                 : "格式不对：需要 http://、https://、socks5:// 或 socks5h:// 开头并带主机与端口。")
                .font(.stv(11))
                .foregroundStyle(proxyLooksValid ? STVTheme.tertiary : STVTheme.accentWarm)
        }
    }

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
                .stroke(STVTheme.glassBorder, lineWidth: 0.7))
            Text("国家/地区码，决定 TikTok For You 的地区内容；与代理出口地区一致效果最好。")
                .font(.stv(11)).foregroundStyle(STVTheme.tertiary)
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

    private func notice(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).font(.stv(13)).foregroundStyle(STVTheme.accentWarm)
            Text(text).font(.stv(12)).foregroundStyle(STVTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(STVTheme.warmSoft, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
    }

    private func load() async {
        guard linked else { loaded = true; return }
        do {
            let settings = try await CoreModeClient.shared.coreSettings()
            proxy = settings.proxyUrl ?? ""
            region = settings.tiktokRegion ?? ""
            tvboxUseProxy = settings.tvboxUseProxy ?? false
            loaded = true
        } catch {
            self.error = "读取内核设置失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            loaded = true
        }
    }

    private func save() {
        guard linked, !busy else { return }
        busy = true
        error = nil
        saved = false
        Task {
            do {
                let settings = try await CoreModeClient.shared.updateCoreSettings(
                    proxyUrl: trimmedProxy,
                    tiktokRegion: region.trimmingCharacters(in: .whitespaces).uppercased(),
                    tvboxUseProxy: tvboxUseProxy
                )
                await MainActor.run {
                    busy = false
                    saved = true
                    let effective = settings.proxyUrl ?? trimmedProxy
                    DiscoverStatusStore.shared.noteProxy(effective)
                    onSaved?(effective)
                    if forPlatform != nil { dismiss() }
                }
            } catch {
                await MainActor.run {
                    busy = false
                    self.error = "保存失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
                }
            }
        }
    }
}
