import Foundation

// MARK: - 插件市场 / 内核设置 wire models
//
// 字段对齐上游 `internal/core/plugin_market.go`（MarketPlugin）、
// `internal/core/mode_plugin.go`（PluginInfo）与 `internal/core/settings.go`
// （Settings 的代理相关子集）。全部可选 + 解码容错，理由同 CoreModeClient。

/// `GET /api/v1/plugins/market` 的一张卡：市场版本 + 本机已装状态。
struct CoreMarketPlugin: Decodable, Identifiable, Hashable {
    var id: String
    var label: String?
    var description: String?
    var author: String?
    var version: String?
    var installedVersion: String?
    /// `not_installed` / `installed` / `update_available`。
    var state: String?
    var group: String?
    var accentColor: String?
    var capabilities: [String]?
    var tags: [String]?
    var official: Bool?
    var iconUrl: String?

    var isInstalled: Bool { state == "installed" || state == "update_available" }
    var hasUpdate: Bool { state == "update_available" }
    var displayName: String {
        let name = (label ?? "").trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? id : name
    }
}

/// `GET /api/v1/plugins` 的已装插件（预装的懂片帝 / 微信读书也在内）。
struct CoreInstalledPlugin: Decodable, Identifiable, Hashable {
    var id: String
    var name: String?
    var label: String?
    var version: String?
    var group: String?
    var accentColor: String?
    var isVertical: Bool?
    var builtin: Bool?
    var capabilities: [String]?
    var iconUrl: String?
    var layout: String?
}

/// `GET /api/v1/settings` 里本页关心的子集。内核 `PUT` 是 patch 语义，
/// 只发改动的键，不会覆盖其他设置。
struct CoreCoreSettings: Decodable, Hashable {
    /// 海外代理（`http://` / `https://` / `socks5://` / `socks5h://`），
    /// 空 = 跟随系统 / 环境代理。改动后内核立刻下发给已建模式与插件。
    var proxyUrl: String?
    var tvboxUseProxy: Bool?
    /// TikTok 地区码（如 `US`），决定 For You 的地区内容。
    var tiktokRegion: String?
}

private struct CoreMarketResponse: Decodable { var plugins: [CoreMarketPlugin]? }
private struct CoreInstalledPluginsResponse: Decodable { var plugins: [CoreInstalledPlugin]? }
private struct CorePluginInstallResponse: Decodable {
    var ok: Bool?
    var plugin: CoreInstalledPlugin?
}
private struct CoreMarketOKResponse: Decodable { var ok: Bool? }

extension CoreModeClient {
    /// 全部模式（内置 + 已装插件），发现页状态灯 / 动态入口的唯一数据源。
    func modes() async throws -> [CoreModeInfo] {
        let response: CoreModesResponse = try await get("/api/v1/modes")
        return response.modes ?? []
    }

    /// 插件市场列表（官方种子包 + 订阅索引合并，含已装但市场没有的插件）。
    func marketPlugins() async throws -> [CoreMarketPlugin] {
        let response: CoreMarketResponse = try await get("/api/v1/plugins/market")
        return response.plugins ?? []
    }

    func installedPlugins() async throws -> [CoreInstalledPlugin] {
        let response: CoreInstalledPluginsResponse = try await get("/api/v1/plugins")
        return response.plugins ?? []
    }

    /// 从市场安装 / 更新一个插件；装好后它立刻成为一个 mode。
    @discardableResult
    func installMarketPlugin(_ id: String) async throws -> CoreInstalledPlugin? {
        let response: CorePluginInstallResponse = try await post(
            "/api/v1/plugins/market/\(id)/install", body: [:]
        )
        return response.plugin
    }

    func removePlugin(_ id: String) async throws {
        let _: CoreMarketOKResponse = try await send(
            "/api/v1/plugins/\(id)", query: [], method: "DELETE", body: nil, photos: false
        )
    }

    func coreSettings() async throws -> CoreCoreSettings {
        try await get("/api/v1/settings")
    }

    /// 写代理设置。内核会校验地址格式（`netproxy.Parse`），无效直接报错，
    /// 不会出现「保存了但没生效」的假象。
    @discardableResult
    func updateCoreSettings(proxyUrl: String? = nil,
                            tiktokRegion: String? = nil,
                            tvboxUseProxy: Bool? = nil) async throws -> CoreCoreSettings {
        var patch: [String: Any] = [:]
        if let proxyUrl { patch["proxyUrl"] = proxyUrl }
        if let tiktokRegion { patch["tiktokRegion"] = tiktokRegion }
        if let tvboxUseProxy { patch["tvboxUseProxy"] = tvboxUseProxy }
        let data = try JSONSerialization.data(withJSONObject: patch)
        return try await send("/api/v1/settings", query: [], method: "PUT", body: data, photos: false)
    }
}
