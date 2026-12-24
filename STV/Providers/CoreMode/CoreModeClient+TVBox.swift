import Foundation

// MARK: - TVBox 片源（内核原生解析，客户端只做管理 UI）
//
// 内核路由（上游 internal/core/server.go + tvbox_api.go + mode_tvbox_sources.go）：
//   GET    /api/v1/tvbox/sources              {subscriptions, disks, lives, activeSubId,
//                                              tmdbKey, sites, skippedType3, localType3,
//                                              engineUrl, filterAds}
//   POST   /api/v1/tvbox/sources              {kind: sub|disk|live|tmdb, name, url,
//                                              userAgent, type, username, password, token}
//                                              内核先真实加载校验（订阅能解析 / 网盘根目录
//                                              能列 / 直播列表有频道）才落盘；订阅添加后
//                                              自动成为启用订阅；同 URL 再 POST 是更新
//                                              名称/UA 并重新加载配置（= 刷新）。
//   DELETE /api/v1/tvbox/sources/{id}?kind=   删除（kind 可省，内核按 id 找）
//   POST   /api/v1/tvbox/sources/{id}/activate 启用该订阅
//
// 内核语义边界（UI 必须如实呈现，不造假开关）：
//   - 订阅只有一个「启用」位（activeSubId），没有独立的禁用：启用另一个即
//     禁用当前；想全部停用只能删除。直播/网盘没有启用位，全部参与聚合。
//   - 没有 edit / refresh 端点：编辑 = 重新 POST（URL 变了先加新、校验通过
//     再删旧，失败不丢旧源）；刷新启用订阅 = 同 URL 重新 POST 重新加载。
//   - 源数据由内核持久化（profileDir/tvbox），客户端不另存一份，避免双写漂移。

/// 订阅源（`subscriptions[]`）。`active` = 当前启用。
struct CoreTVBoxSubscription: Decodable, Identifiable, Hashable {
    var id: String
    var name: String?
    var url: String?
    var userAgent: String?
    var active: Bool?

    var displayName: String {
        let n = (name ?? "").trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? (url ?? id) : n
    }
    var isActive: Bool { active == true }
}

/// 网盘源（`disks[]`，OpenList / WebDAV）。内核不回密码/token，编辑需重填。
struct CoreTVBoxDisk: Decodable, Identifiable, Hashable {
    var id: String
    var name: String?
    var kind: String?
    var url: String?
    var username: String?
    var rootPath: String?

    var displayName: String {
        let n = (name ?? "").trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? (url ?? id) : n
    }
    var isWebDAV: Bool { (kind ?? "").lowercased().contains("webdav") }
}

/// 直播源（`lives[]`）。`fromSub` = 来自启用订阅自带直播，随订阅走、不能单独删。
struct CoreTVBoxLive: Decodable, Identifiable, Hashable {
    var id: String
    var name: String?
    var url: String?
    var userAgent: String?
    var fromSub: Bool?

    var displayName: String {
        let n = (name ?? "").trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? (url ?? id) : n
    }
    var isFromSub: Bool { fromSub == true }
}

/// 启用订阅解析出的站点（`sites[]`，订阅已加载时才有）。
struct CoreTVBoxSite: Decodable, Identifiable, Hashable {
    var key: String
    var name: String?
    var type: String?
    var searchable: Bool?
    var active: Bool?
    var id: String { key }
}

/// `GET /api/v1/tvbox/sources` 全量。
struct CoreTVBoxSources: Decodable, Hashable {
    var subscriptions: [CoreTVBoxSubscription]?
    var disks: [CoreTVBoxDisk]?
    var lives: [CoreTVBoxLive]?
    var activeSubId: String?
    var tmdbKey: String?
    var sites: [CoreTVBoxSite]?
    /// 因缺安卓源引擎被跳过的 type-3 站点名（显形，别假装站点不存在）。
    var skippedType3: [String]?
    var localType3: [String]?
    var engineUrl: String?
    var filterAds: Bool?

    var subs: [CoreTVBoxSubscription] { subscriptions ?? [] }
    var diskList: [CoreTVBoxDisk] { disks ?? [] }
    var liveList: [CoreTVBoxLive] { lives ?? [] }
    var siteList: [CoreTVBoxSite] { sites ?? [] }
    /// 一个可看的源都没有（无订阅 / 网盘 / 直播）→ 引导页，不进空壳网格。
    var isEmpty: Bool { subs.isEmpty && diskList.isEmpty && liveList.isEmpty }
    var activeSub: CoreTVBoxSubscription? { subs.first { $0.isActive } }
}

private struct CoreTVBoxAdded: Decodable {
    var id: String?
    var kind: String?
    var name: String?
}
private struct CoreTVBoxOK: Decodable { var ok: Bool? }

/// 片源种类（与内核 `kind` 一一对应；tmdb 不是片源、UI 不提供）。
enum TVBoxSourceKind: String, CaseIterable, Identifiable {
    case sub, live, disk
    var id: String { rawValue }
    var title: String {
        switch self {
        case .sub: return "订阅"
        case .live: return "直播"
        case .disk: return "网盘"
        }
    }
    var symbol: String {
        switch self {
        case .sub: return "play.square.stack.fill"
        case .live: return "dot.radiowaves.left.and.right"
        case .disk: return "externaldrive.fill"
        }
    }
}

extension CoreModeClient {
    func tvboxSources() async throws -> CoreTVBoxSources {
        try await get("/api/v1/tvbox/sources")
    }

    /// 添加（或同 URL 更新名称/UA 并重新加载）。内核校验失败直接抛错，
    /// 错误文案是内核给的（如「这不是订阅地址…」），UI 原样显形。
    @discardableResult
    func addTVBoxSource(kind: TVBoxSourceKind, name: String, url: String,
                        userAgent: String = "", diskType: String = "",
                        username: String = "", password: String = "",
                        token: String = "") async throws -> String {
        var body: [String: Any] = ["kind": kind.rawValue, "name": name, "url": url]
        if !userAgent.isEmpty { body["userAgent"] = userAgent }
        if kind == .disk {
            if !diskType.isEmpty { body["type"] = diskType }
            if !username.isEmpty { body["username"] = username }
            if !password.isEmpty { body["password"] = password }
            if !token.isEmpty { body["token"] = token }
        }
        let added: CoreTVBoxAdded = try await post("/api/v1/tvbox/sources", body: body)
        return added.id ?? ""
    }

    func removeTVBoxSource(id: String, kind: TVBoxSourceKind) async throws {
        let escaped = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let _: CoreTVBoxOK = try await send(
            "/api/v1/tvbox/sources/\(escaped)",
            query: [URLQueryItem(name: "kind", value: kind.rawValue)],
            method: "DELETE", body: nil, photos: false)
    }

    /// 启用该订阅（同时禁用此前启用的那个——内核只有一个启用位）。
    func activateTVBoxSource(id: String) async throws {
        let escaped = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let _: CoreTVBoxOK = try await post("/api/v1/tvbox/sources/\(escaped)/activate", body: [:])
    }
}

// MARK: - 粘贴文本导入解析（纯函数，可测）

/// 一条待导入的源：名称可空（内核会按地址起名）。
struct TVBoxImportItem: Equatable, Identifiable {
    var name: String
    var url: String
    var kind: TVBoxSourceKind
    var id: String { kind.rawValue + "|" + url }
}

enum TVBoxImportParser {
    /// 从粘贴文本里提取源地址。支持的形态（真实分享文本就这几种）：
    ///   - 一行一个裸链接
    ///   - `名称,链接` / `名称，链接` / `名称 链接` / `名称|链接` / `名称：链接`
    ///   - JSON 数组 `[{"name":"…","url":"…"}, …]` 或 `{"urls":[…]}` 类对象
    ///   - 一大段文字里混着链接（只抽链接，名称留空）
    /// 种类判定：`.m3u/.m3u8` 或路径含 `live` 的 `.txt` → 直播；其余按
    /// `defaultKind`（导入页选的）。同一 URL 去重、保序。抽不到返回空数组，
    /// 调用方必须把「没识别到链接」显形，不能静默成功。
    static func parse(_ text: String, defaultKind: TVBoxSourceKind = .sub) -> [TVBoxImportItem] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var items: [TVBoxImportItem] = []
        var seen = Set<String>()
        func append(name: String, url rawURL: String) {
            let url = cleanURL(rawURL)
            guard isHTTPURL(url), !seen.contains(url) else { return }
            seen.insert(url)
            items.append(TVBoxImportItem(
                name: name.trimmingCharacters(in: .whitespaces),
                url: url,
                kind: guessedKind(url) ?? defaultKind))
        }
        if let jsonItems = parseJSON(trimmed) {
            for item in jsonItems { append(name: item.name, url: item.url) }
            if !items.isEmpty { return items }
        }
        for rawLine in trimmed.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let urls = extractURLs(line)
            guard let first = urls.first else { continue }
            // 行首到链接之间是名称（去掉分隔符）；链接在行首则无名称。
            var name = ""
            if let range = line.range(of: first), range.lowerBound > line.startIndex {
                name = String(line[line.startIndex..<range.lowerBound])
                    .trimmingCharacters(in: CharacterSet(charactersIn: " ,，|：:;；\t-—·"))
            }
            append(name: name, url: first)
            for extra in urls.dropFirst() { append(name: "", url: extra) }
        }
        return items
    }

    static func guessedKind(_ url: String) -> TVBoxSourceKind? {
        let lower = url.lowercased()
        let path = URL(string: url)?.path.lowercased() ?? lower
        if path.hasSuffix(".m3u") || path.hasSuffix(".m3u8") { return .live }
        if path.hasSuffix(".txt"), lower.contains("live") { return .live }
        return nil
    }

    private static func isHTTPURL(_ s: String) -> Bool {
        guard let u = URL(string: s), let scheme = u.scheme?.lowercased(),
              scheme == "http" || scheme == "https", u.host != nil else { return false }
        return true
    }

    /// 去掉分享文本常带的首尾标点/引号（链接本身的 query 不动）。
    private static func cleanURL(_ s: String) -> String {
        var out = s.trimmingCharacters(in: .whitespaces)
        while let last = out.last, "，。；;、）)】」\"'".contains(last) { out.removeLast() }
        while let first = out.first, "（(【「\"'".contains(first) { out.removeFirst() }
        return out
    }

    private static func extractURLs(_ line: String) -> [String] {
        guard let regex = try? NSRegularExpression(
            pattern: #"https?://[^\s，。；;、）)】」\"'<>]+"#, options: [.caseInsensitive]) else { return [] }
        let ns = line as NSString
        return regex.matches(in: line, range: NSRange(location: 0, length: ns.length))
            .map { cleanURL(ns.substring(with: $0.range)) }
    }

    /// JSON 形态：数组元素是 {name/title, url/address} 或裸字符串；
    /// 对象则找第一个数组值（urls/sources/list…）。解析不出返回 nil 走逐行。
    private static func parseJSON(_ text: String) -> [(name: String, url: String)]? {
        guard text.hasPrefix("[") || text.hasPrefix("{"),
              let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) else { return nil }
        func items(from array: [Any]) -> [(String, String)] {
            array.compactMap { element in
                if let s = element as? String { return ("", s) }
                guard let dict = element as? [String: Any] else { return nil }
                let url = (dict["url"] as? String) ?? (dict["address"] as? String) ?? ""
                let name = (dict["name"] as? String) ?? (dict["title"] as? String) ?? ""
                return url.isEmpty ? nil : (name, url)
            }
        }
        if let array = obj as? [Any] { return items(from: array) }
        if let dict = obj as? [String: Any] {
            for key in ["urls", "sources", "list", "subscriptions", "lives"] {
                if let array = dict[key] as? [Any] { return items(from: array) }
            }
            if let url = dict["url"] as? String {
                return [((dict["name"] as? String) ?? "", url)]
            }
        }
        return nil
    }
}
