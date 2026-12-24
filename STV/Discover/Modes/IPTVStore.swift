import Foundation

// MARK: - 电视直播（IPTV）数据层
//
// 合规边界：App 不内置、不推荐、不预置任何直播源。频道只来自用户自己
// 粘贴 / 输入 URL / 导入文件的 m3u 列表，存在本机 Application Support，
// 播放时设备直连用户给的地址。这里的解析器与插件导入的 `M3UImport`
// 不同：那个是「审核过的静态插件」通道，规则严格（仅 HTTPS 公网域名）；
// 用户自己的 IPTV 列表常见 http、非标端口、局域网 IP、带签名参数，
// 一律拒绝等于不能用，所以这里按真实列表的宽容度解析，只挡危险 scheme
// （file / data 等本机地址伪装）与 HLS 播放清单误导入。

/// 一个频道：同组同名的多条线路合并到 `urls`（播放失败时轮换下一条）。
struct IPTVChannel: Codable, Hashable, Identifiable {
    var name: String
    var group: String
    var logo: String?
    var urls: [String]
    var headers: [String: String] = [:]

    var id: String { group + "\u{1}" + name + "\u{1}" + (urls.first ?? "") }
}

/// 用户导入的一份列表（一个「源」）。
struct IPTVSource: Codable, Hashable, Identifiable {
    enum Kind: String, Codable {
        case paste
        case url
        case file

        var label: String {
            switch self {
            case .paste: return "粘贴导入"
            case .url: return "链接订阅"
            case .file: return "文件导入"
            }
        }
    }

    var id: String
    var name: String
    var kind: Kind
    /// kind == .url 时的订阅地址（刷新 / 去重用）。
    var urlString: String?
    var channels: [IPTVChannel]
    var importedAt: Date
    var updatedAt: Date

    /// 分组（保持列表原序去重）。
    var groups: [String] {
        var seen = Set<String>()
        return channels.map(\.group).filter { seen.insert($0).inserted }
    }
}

// MARK: 解析

enum IPTVParser {
    enum Failure: LocalizedError, Equatable {
        case empty
        case hlsPlaylist
        case noChannels
        case unreadable

        var errorDescription: String? {
            switch self {
            case .empty: return "内容是空的，粘贴 m3u 列表或输入列表链接再试。"
            case .hlsPlaylist: return "这是单个频道的 HLS 播放清单（m3u8），不是频道列表。请导入包含 #EXTINF 的 m3u 频道表。"
            case .noChannels: return "没解析出频道。确认是 m3u 频道列表（每行频道有 #EXTINF 和播放地址）。"
            case .unreadable: return "无法识别文件编码，请确认是文本 m3u 文件。"
            }
        }
    }

    private static let maxChannels = 20_000
    private static let maxURLsPerChannel = 8
    private static let allowedSchemes: Set<String> = ["http", "https", "rtsp", "rtmp"]
    static let ungrouped = "未分组"

    /// 解析 m3u 文本；没有 #EXTINF 时按 TVBox 常见的 txt 格式兜底
    /// （`分组,#genre#` + `频道名,地址`），真实用户手里的列表两种都有。
    static func parse(_ text: String, baseURL: URL? = nil) throws -> [IPTVChannel] {
        var body = text
        while body.unicodeScalars.first == "\u{FEFF}" { body.unicodeScalars.removeFirst() }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Failure.empty }

        let lines = body.components(separatedBy: .newlines)
        let hasExtinf = lines.contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("#EXTINF") }
        if !hasExtinf {
            // 单频道 HLS 清单误导入：明确报错，而不是解析出 0 个频道让人猜。
            let upper = trimmed.uppercased()
            if upper.contains("#EXT-X-TARGETDURATION") || upper.contains("#EXT-X-STREAM-INF")
                || upper.contains("#EXT-X-MEDIA-SEQUENCE") {
                throw Failure.hlsPlaylist
            }
            let txt = parseGenreText(lines: lines, baseURL: baseURL)
            guard !txt.isEmpty else { throw Failure.noChannels }
            return txt
        }

        var channels: [IPTVChannel] = []
        var indexByKey: [String: Int] = [:]
        var pending: (name: String, group: String, logo: String?, headers: [String: String])?

        func append(name: String, group: String, logo: String?,
                    url rawURL: String, headers: [String: String]) {
            guard channels.count < maxChannels,
                  let url = normalizedURL(rawURL, baseURL: baseURL) else { return }
            let key = group + "\u{1}" + name
            if let i = indexByKey[key] {
                if !channels[i].urls.contains(url),
                   channels[i].urls.count < maxURLsPerChannel {
                    channels[i].urls.append(url)
                }
                if channels[i].logo == nil { channels[i].logo = logo }
                return
            }
            indexByKey[key] = channels.count
            channels.append(IPTVChannel(name: name, group: group, logo: logo,
                                        urls: [url], headers: headers))
        }

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#EXTINF") {
                pending = parseExtinf(line)
            } else if line.hasPrefix("#EXTGRP:"), var current = pending {
                let group = String(line.dropFirst("#EXTGRP:".count))
                    .trimmingCharacters(in: .whitespaces)
                if !group.isEmpty { current.group = group }
                pending = current
            } else if line.hasPrefix("#EXTVLCOPT:"), var current = pending {
                let option = String(line.dropFirst("#EXTVLCOPT:".count))
                if let eq = option.firstIndex(of: "=") {
                    let key = String(option[..<eq]).lowercased()
                    let value = String(option[option.index(after: eq)...])
                        .trimmingCharacters(in: .whitespaces)
                    if let header = vlcHeaderName(key), !value.isEmpty {
                        current.headers[header] = value
                    }
                }
                pending = current
            } else if line.hasPrefix("#EXTHTTP:"), var current = pending {
                let json = String(line.dropFirst("#EXTHTTP:".count))
                if let data = json.data(using: .utf8),
                   let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    for (key, value) in object {
                        if let value = value as? String, !value.isEmpty,
                           isSafeHeaderName(key) {
                            current.headers[canonicalHeaderName(key)] = value
                        }
                    }
                }
                pending = current
            } else if line.hasPrefix("#") {
                continue
            } else if let current = pending {
                // 地址行可能带内联头：url|User-Agent=…&Referer=…
                let (url, inlineHeaders) = splitInlineHeaders(line)
                var headers = current.headers
                for (key, value) in inlineHeaders where headers[key] == nil {
                    headers[key] = value
                }
                append(name: current.name, group: current.group, logo: current.logo,
                       url: url, headers: headers)
                pending = nil
            }
            // 没有 #EXTINF 的裸地址行忽略（多半是清单残片）。
        }
        guard !channels.isEmpty else { throw Failure.noChannels }
        return channels
    }

    /// TVBox txt 格式：`分组名,#genre#` 开组，其后 `频道名,播放地址`。
    private static func parseGenreText(lines: [String], baseURL: URL?) -> [IPTVChannel] {
        var channels: [IPTVChannel] = []
        var indexByKey: [String: Int] = [:]
        var group = ungrouped
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if line.hasSuffix(",#genre#") {
                let name = String(line.dropLast(",#genre#".count))
                    .trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { group = String(name.prefix(60)) }
                continue
            }
            // 频道名可能含逗号，地址从最后一个「,http」切。
            guard let comma = line.range(of: ",http", options: [.backwards, .caseInsensitive])
                    ?? line.range(of: ",rtsp", options: [.backwards, .caseInsensitive])
                    ?? line.range(of: ",rtmp", options: [.backwards, .caseInsensitive])
            else { continue }
            let name = String(line[..<comma.lowerBound]).trimmingCharacters(in: .whitespaces)
            let rest = String(line[line.index(after: comma.lowerBound)...])
                .trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            let (url, headers) = splitInlineHeaders(rest)
            guard let normalized = normalizedURL(url, baseURL: baseURL) else { continue }
            let key = group + "\u{1}" + name
            if let i = indexByKey[key] {
                if !channels[i].urls.contains(normalized),
                   channels[i].urls.count < maxURLsPerChannel {
                    channels[i].urls.append(normalized)
                }
                continue
            }
            guard channels.count < maxChannels else { break }
            indexByKey[key] = channels.count
            channels.append(IPTVChannel(name: String(name.prefix(120)), group: group,
                                        logo: nil, urls: [normalized], headers: headers))
        }
        return channels
    }

    /// `#EXTINF:-1 tvg-logo="…" group-title="…",频道名`
    private static func parseExtinf(_ line: String)
        -> (name: String, group: String, logo: String?, headers: [String: String])? {
        // 频道名是引号外最后一个逗号之后的部分（属性值里可能有逗号）。
        var inQuotes = false
        var commaIndex: String.Index?
        for i in line.indices {
            if line[i] == "\"" { inQuotes.toggle() }
            if line[i] == ",", !inQuotes { commaIndex = i }
        }
        let attrsPart = commaIndex.map { String(line[..<$0]) } ?? line
        var name = commaIndex.map {
            String(line[line.index(after: $0)...]).trimmingCharacters(in: .whitespaces)
        } ?? ""
        let attrs = attributes(in: attrsPart)
        if name.isEmpty { name = attrs["tvg-name"] ?? "" }
        guard !name.isEmpty else { return nil }
        // group-title 可能是「央视;高清」多组，取第一组做分组。
        let group = (attrs["group-title"] ?? "")
            .split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ungrouped
        let logo = attrs["tvg-logo"].flatMap { $0.isEmpty ? nil : $0 }
        return (String(name.prefix(120)), String(group.prefix(60)), logo, [:])
    }

    private static func attributes(in text: String) -> [String: String] {
        var out: [String: String] = [:]
        let ns = text as NSString
        let pattern = #"([\w-]+)="([^"]*)""#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return out }
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let key = ns.substring(with: match.range(at: 1)).lowercased()
            out[key] = ns.substring(with: match.range(at: 2))
        }
        return out
    }

    private static func splitInlineHeaders(_ raw: String) -> (url: String, headers: [String: String]) {
        guard let bar = raw.firstIndex(of: "|") else { return (raw, [:]) }
        let url = String(raw[..<bar]).trimmingCharacters(in: .whitespaces)
        let tail = String(raw[raw.index(after: bar)...])
        var headers: [String: String] = [:]
        for pair in tail.split(separator: "&") {
            guard let eq = pair.firstIndex(of: "=") else { continue }
            let key = String(pair[..<eq]).trimmingCharacters(in: .whitespaces)
            var value = String(pair[pair.index(after: eq)...])
                .trimmingCharacters(in: .whitespaces)
            value = value.removingPercentEncoding ?? value
            guard isSafeHeaderName(key), !value.isEmpty, value.count <= 1000 else { continue }
            headers[canonicalHeaderName(key)] = value
        }
        return (url, headers)
    }

    private static func vlcHeaderName(_ key: String) -> String? {
        switch key {
        case "http-user-agent": return "User-Agent"
        case "http-referrer", "http-referer": return "Referer"
        case "http-origin": return "Origin"
        case "http-cookie": return "Cookie"
        default: return nil
        }
    }

    private static func isSafeHeaderName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 64
            && name.unicodeScalars.allSatisfy {
                CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_"
            }
    }

    private static func canonicalHeaderName(_ name: String) -> String {
        switch name.lowercased() {
        case "user-agent": return "User-Agent"
        case "referer", "referrer": return "Referer"
        case "origin": return "Origin"
        case "cookie": return "Cookie"
        default: return name
        }
    }

    /// 只放行能播的 scheme；相对地址按列表 URL 解析。http / 非标端口 /
    /// 局域网 IP / 签名参数都放行——这是用户自己的列表。
    private static func normalizedURL(_ raw: String, baseURL: URL?) -> String? {
        let value = raw.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty, value.count <= 4096,
              !value.unicodeScalars.contains(where: { $0.value <= 0x20 || $0.value == 0x7F })
        else { return nil }
        let url: URL?
        if let absolute = URL(string: value), absolute.scheme != nil {
            url = absolute
        } else if let baseURL {
            url = URL(string: value, relativeTo: baseURL)?.absoluteURL
        } else {
            url = nil
        }
        guard let url, let scheme = url.scheme?.lowercased(),
              allowedSchemes.contains(scheme), url.host != nil else { return nil }
        return url.absoluteString
    }

    /// 文件 / URL 拉回的字节 → 文本（UTF-8 优先，GB18030 兜底，复用小说导入的解码）。
    static func decode(_ data: Data) throws -> String {
        guard let text = NovelImport.decodeText(data) else { throw Failure.unreadable }
        return text
    }
}

// MARK: 存储

/// 源与收藏的本机存储。频道表可能上千条，落 Application Support 的 JSON，
/// 不进 UserDefaults；收藏是小集合，进 UserDefaults。
@MainActor
final class IPTVStore: ObservableObject {
    static let shared = IPTVStore()

    @Published private(set) var sources: [IPTVSource] = []
    @Published private(set) var favorites: Set<String> = []

    /// 与播放器 `LiveHooks` 共用的收藏键（频道名集合）。
    private static let favoritesKey = "stv.live.favorites"
    private static let selectedKey = "iptv.selectedSourceID"

    var selectedSourceID: String? {
        get { UserDefaults.standard.string(forKey: Self.selectedKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.selectedKey) }
    }

    private init() {
        favorites = Set(UserDefaults.standard.stringArray(forKey: Self.favoritesKey) ?? [])
        sources = Self.loadFromDisk()
    }

    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask)[0]
        return base.appendingPathComponent("iptv/sources.json")
    }

    private static func loadFromDisk() -> [IPTVSource] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([IPTVSource].self, from: data)) ?? []
    }

    private func saveToDisk() {
        let url = Self.fileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(sources) else { return }
        try? data.write(to: url, options: [.atomic])
    }

    // MARK: 增删改

    /// 新增或更新一个源。URL 订阅按地址去重（重复导入同一链接 = 刷新）；
    /// 粘贴 / 文件每次都是新源（同名列表可能是不同版本，不擅自合并）。
    @discardableResult
    func addSource(name: String, kind: IPTVSource.Kind, urlString: String?,
                   channels: [IPTVChannel]) -> IPTVSource {
        let now = Date()
        if kind == .url, let urlString,
           let i = sources.firstIndex(where: { $0.kind == .url && $0.urlString == urlString }) {
            sources[i].channels = channels
            sources[i].updatedAt = now
            if !name.isEmpty { sources[i].name = name }
            saveToDisk()
            return sources[i]
        }
        let source = IPTVSource(id: UUID().uuidString,
                                name: name.isEmpty ? "未命名列表" : name,
                                kind: kind, urlString: urlString,
                                channels: channels, importedAt: now, updatedAt: now)
        sources.append(source)
        saveToDisk()
        return source
    }

    func removeSource(id: String) {
        sources.removeAll { $0.id == id }
        // 收藏按频道名存（与播放器共用），删源不删收藏：重新导入同一
        // 列表时收藏还在。
        if selectedSourceID == id { selectedSourceID = sources.first?.id }
        saveToDisk()
    }

    func renameSource(id: String, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let i = sources.firstIndex(where: { $0.id == id }) else { return }
        sources[i].name = trimmed
        saveToDisk()
    }

    /// 刷新 URL 订阅源（重新拉取并替换频道表）。
    func refreshSource(id: String) async throws {
        guard let i = sources.firstIndex(where: { $0.id == id }),
              let urlString = sources[i].urlString else { return }
        let channels = try await Self.fetchChannels(urlString: urlString)
        guard let j = sources.firstIndex(where: { $0.id == id }) else { return }
        sources[j].channels = channels
        sources[j].updatedAt = Date()
        saveToDisk()
    }

    // MARK: 收藏
    //
    // 与播放器共用同一份收藏（`LiveHooks` 的频道名集合，键
    // `stv.live.favorites`）：网格里点星、播放器频道面板里点星是同一件事，
    // 不会出现两边状态不一致。代价是同名频道跨源共享收藏——对电视台
    // 来说这正是想要的（CCTV-1 就是 CCTV-1）。

    func isFavorite(channel: IPTVChannel) -> Bool {
        favorites.contains(channel.name)
    }

    func toggleFavorite(channel: IPTVChannel) {
        if favorites.contains(channel.name) {
            favorites.remove(channel.name)
        } else {
            favorites.insert(channel.name)
        }
        UserDefaults.standard.set(Array(favorites).sorted(), forKey: Self.favoritesKey)
    }

    /// 播放器里改过收藏后回读（LiveHooks 直接写同一键）。
    func refreshFavorites() {
        let latest = Set(UserDefaults.standard.stringArray(forKey: Self.favoritesKey) ?? [])
        if latest != favorites { favorites = latest }
    }

    // MARK: 拉取

    /// 拉取订阅链接并解析。限 10MB、20s 超时；只接受 http(s) 列表地址。
    static func fetchChannels(urlString: String) async throws -> [IPTVChannel] {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host != nil else {
            throw ProviderError.invalid("列表链接无效，请确认是 http(s) 地址")
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) "
                         + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.0 Mobile/15E148 Safari/604.1",
                         forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ProviderError.upstream("列表拉取失败（HTTP \(http.statusCode)）")
        }
        guard data.count <= 10 * 1024 * 1024 else {
            throw ProviderError.upstream("列表文件太大（超过 10MB）")
        }
        let text = try IPTVParser.decode(data)
        return try IPTVParser.parse(text, baseURL: response.url ?? url)
    }
}

// MARK: - 播放桥接（复用现有播放器）

/// 把一份源的频道表装进现有播放器的直播骨架：`detail.isLive` + 频道即
/// episodes（`page` = 分组、`media` 带 logo/线路数，播放器频道面板直接
/// 可用），resolve 按频道给流。HLS 走本地代理（带用户列表里的请求头），
/// 其余地址直连；同频道多线路在失败重试时轮换。
enum IPTVPlayback {
    static func series(for source: IPTVSource) -> HGSeries {
        HGSeries(source: .iptv,
                 seriesId: source.id,
                 title: source.name,
                 cover: source.channels.first(where: { !($0.logo ?? "").isEmpty })?.logo ?? "",
                 subtitle: "电视直播",
                 episodeCount: source.channels.count,
                 orientation: "landscape",
                 tags: ["直播"])
    }

    static func detail(for source: IPTVSource) -> HGSeriesDetail {
        let episodes = source.channels.enumerated().map { index, channel in
            HGEpisode(ep: index + 1,
                      vid: channel.urls.first ?? "",
                      duration: 0,
                      title: channel.name,
                      page: channel.group,
                      media: mediaJSON(channel))
        }
        var detail = HGSeriesDetail(source: .iptv,
                                    seriesId: source.id,
                                    title: source.name,
                                    cover: series(for: source).cover,
                                    desc: "",
                                    author: nil,
                                    actors: [],
                                    onlineTime: 0,
                                    totalEps: episodes.count,
                                    episodes: episodes,
                                    episodeLabel: "共\(episodes.count)个频道")
        detail.isLive = true
        return detail
    }

    private static func mediaJSON(_ channel: IPTVChannel) -> String {
        var object: [String: Any] = ["urls": channel.urls]
        if let logo = channel.logo, !logo.isEmpty { object["logo"] = logo }
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// resolve 闭包：每次调用轮换到下一条线路（首播用第一条，播放器
    /// 失败重试时自动换线，不用用户手动切）。
    static func resolver(for source: IPTVSource) -> (Int) async throws -> PlaybackCoordinator.Source {
        let channels = source.channels
        let attempts = IPTVAttemptBox()
        return { index in
            guard channels.indices.contains(index) else {
                throw ProviderError.upstream("频道不存在")
            }
            let channel = channels[index]
            guard !channel.urls.isEmpty else {
                throw ProviderError.upstream("这个频道没有播放地址")
            }
            let attempt = attempts.next(for: index)
            let raw = channel.urls[attempt % channel.urls.count]
            guard let url = URL(string: raw) else {
                throw ProviderError.upstream("播放地址无效")
            }
            let lower = raw.lowercased()
            let isHLS = lower.contains(".m3u8") || lower.contains("/m3u8/")
                || url.path.lowercased().hasSuffix(".m3u")
            if isHLS, (url.scheme == "http" || url.scheme == "https"),
               let proxied = LocalHLSProxy.shared.playlistURL(
                   raw, headers: channel.headers, strip: false, budget: 0),
               let proxiedURL = URL(string: proxied) {
                return .direct(proxiedURL)
            }
            return .remote(url, channel.headers)
        }
    }
}

/// resolve 调用计数（闭包可能在任意线程被调，用锁保护）。
private final class IPTVAttemptBox: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [Int: Int] = [:]

    func next(for index: Int) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let value = counts[index, default: 0]
        counts[index] = value + 1
        return value
    }
}
