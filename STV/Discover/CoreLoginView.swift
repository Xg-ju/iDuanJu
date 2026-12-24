import SwiftUI
import WebKit

/// 平台网页登录：在内嵌 WKWebView 里打开该平台网页登录，登录完把它的 Cookie
/// 交给本地内核（`POST /api/v1/auth/{mode}/import`），之后所有请求都用这个账号。
struct CoreLoginSheet: View {
    let platform: DiscoverPlatform

    @Environment(\.dismiss) private var dismiss
    @StateObject private var browser: CookieBrowser
    @State private var busy = false
    @State private var error: String?
    @State private var account: String?
    @State private var showAccounts = false

    init(platform: DiscoverPlatform) {
        self.platform = platform
        _browser = StateObject(wrappedValue: CookieBrowser(url: CoreLoginSheet.loginURL(for: platform)))
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                CookieWebView(browser: browser)
                    .ignoresSafeArea(edges: .bottom)

                if browser.loading {
                    DSSpinner(tint: STVTheme.accent).padding(.bottom, 120)
                }

                VStack(spacing: 10) {
                    if let error {
                        Text(error)
                            .font(.stv(13))
                            .foregroundStyle(STVTheme.accentWarm)
                            .multilineTextAlignment(.center)
                    }
                    Button {
                        signIn()
                    } label: {
                        HStack(spacing: 8) {
                            if busy { DSSpinner(tint: STVTheme.onAccent) }
                            Text(busy ? "正在导入登录…" : "我已登录，导入 \(platform.name)")
                                .font(.stv(16, weight: .semibold))
                        }
                        .foregroundStyle(STVTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(STVTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)

                    if platform.mode == "douyin" {
                        // 阶段 B 多账号：已登录时再导入一个账号，内核会保留当前账号；
                        // 这里也能直接切换/删除已保存账号，不必先登录。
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

                    Text(platform.mode == "douyin"
                         ? "只取 \(platform.cookieHost ?? "该平台") 的登录 Cookie，存在本机内核里，不上传。已登录时导入新账号会保留当前账号，可随时切换。"
                         : "只取 \(platform.cookieHost ?? "该平台") 的登录 Cookie，存在本机内核里，不上传。")
                        .font(.stv(11))
                        .foregroundStyle(STVTheme.tertiary)
                        .multilineTextAlignment(.center)
                }
                .padding(16)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: DS.Radius.xxl, style: .continuous))
                .padding(16)
            }
            .background(STVTheme.sheet.ignoresSafeArea())
            .navigationTitle("登录\(platform.name)")
            .navigationBarTitleDisplayMode(.inline)
            .presentationDragIndicator(.hidden)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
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

    static func loginURL(for platform: DiscoverPlatform) -> URL {
        // 各平台自己的网页登录页；没有配置的平台回落到抖音（只有抖音提供网页登录）。
        URL(string: platform.loginURL ?? "https://www.douyin.com/") ?? URL(string: "https://www.douyin.com/")!
    }

    private func signIn() {
        busy = true
        error = nil
        Task {
            let header = await browser.cookieHeader(hostSuffix: platform.cookieHost ?? "douyin.com")
            guard !header.isEmpty else {
                await MainActor.run {
                    busy = false
                    error = "还没拿到登录 Cookie，先在页面里登录 \(platform.name)。"
                }
                return
            }
            do {
                let state = try await CoreModeClient.shared.importCookies(platform.mode, cookieHeader: header)
                await MainActor.run {
                    busy = false
                    if state.signedIn ?? false {
                        account = state.account ?? "已登录"
                    } else {
                        error = "内核没认出这份 Cookie，请确认登录的是 \(platform.name) 的主站。"
                    }
                }
            } catch {
                await MainActor.run {
                    busy = false
                    self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
            }
        }
    }
}

/// 一个轻量的 WKWebView 宿主：登录用，顺便读 Cookie。
final class CookieBrowser: NSObject, ObservableObject, WKNavigationDelegate {
    let webView: WKWebView
    @Published var loading = false
    @Published var lastError: String?

    init(url: URL) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        loading = true
        webView.load(URLRequest(url: url))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading = false
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loading = false
        lastError = error.localizedDescription
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loading = false
        lastError = error.localizedDescription
    }

    func cookieHeader(hostSuffix: String) async -> String {
        let store = webView.configuration.websiteDataStore.httpCookieStore
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            store.getAllCookies { continuation.resume(returning: $0) }
        }
        let mine = cookies.filter { $0.domain.lowercased().contains(hostSuffix) || hostSuffix.contains($0.domain.lowercased()) }
        return mine.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }
}

struct CookieWebView: UIViewRepresentable {
    @ObservedObject var browser: CookieBrowser

    func makeUIView(context: Context) -> WKWebView { browser.webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
