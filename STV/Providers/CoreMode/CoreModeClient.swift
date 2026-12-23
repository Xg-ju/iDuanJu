import Foundation

// MARK: - Wire models (contract §6 of MyDouyin's local API)

struct CoreMediaCard: Decodable, Hashable {
    var source: String?
    var id: String
    var title: String?
    var subtitle: String?
    var author: String?
    var cover: String?
    var aspect: String?
    var durationSec: Int?
    var totalEpisodes: Int?
    var episode: Int?
    var isVertical: Bool?
}

struct CoreShelf: Decodable, Hashable {
    var id: String?
    var title: String?
    var items: [CoreMediaCard]?
    var hasMore: Bool?
    var cursor: String?
}

struct CoreFeedPage: Decodable {
    var hero: CoreMediaCard?
    var shelves: [CoreShelf]?
    var items: [CoreMediaCard]?
    var nextCursor: String?
    var hasMore: Bool?
}

struct CoreChannelTab: Decodable, Hashable {
    var id: String
    var title: String
    var kind: String?
}

struct CoreModeInfo: Decodable, Identifiable, Hashable {
    var id: String
    var name: String?
    var label: String?
    var isVertical: Bool?
    var ready: Bool?
    var signedIn: Bool?
    var needsLogin: Bool?
    var accentColor: String?
}

struct CoreEpisode: Decodable, Hashable {
    var index: Int
    var id: String
    var title: String?
    var durationSec: Int?
}

struct CoreRoute: Decodable, Hashable {
    var id: String
    var name: String?
    var episodes: [CoreEpisode]?
}

struct CoreDetail: Decodable {
    var card: CoreMediaCard
    var description: String?
    var routes: [CoreRoute]?
    var related: [CoreMediaCard]?
    var actors: [String]?
    var tags: [String]?
    var year: String?
    var area: String?
}

struct CorePlaySession: Decodable {
    var streamUrl: String?
    var streamType: String?
    var headers: [String: String]?
    var isVertical: Bool?
    var durationSec: Int?
    var episodes: [CoreEpisode]?
    var currentEpisodeIndex: Int?
}

struct CoreSearchSection: Decodable {
    var source: String?
    var label: String?
    var items: [CoreMediaCard]?
    var nextCursor: String?
    var error: String?
}

struct CoreAuthState: Decodable {
    var signedIn: Bool?
    var account: String?
    var canQr: Bool?
    var canImport: Bool?
    var multiAccount: Bool?
}

/// One picture inside a chapter (fanqie / weread / 漫画插件).
struct CoreReadImage: Decodable, Hashable {
    var index: Int?
    var url: String
    var ratio: Double?
}

/// `GET /api/v1/modes/{mode}/chapter` —— 文本模式的章节正文。
struct CoreChapter: Decodable {
    var title: String?
    var index: Int?
    var total: Int?
    var paragraphs: [String]?
    var images: [CoreReadImage]?
    var locked: Bool?
    var notice: String?
    var prevId: String?
    var nextId: String?

    private enum CodingKeys: String, CodingKey {
        case title, index, total, paragraphs, images, locked, notice
        case prevId, nextId, prevID, nextID
        case snakePrev = "prev_id"
        case snakeNext = "next_id"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        index = try c.decodeIfPresent(Int.self, forKey: .index)
        total = try c.decodeIfPresent(Int.self, forKey: .total)
        paragraphs = try c.decodeIfPresent([String].self, forKey: .paragraphs)
        images = try c.decodeIfPresent([CoreReadImage].self, forKey: .images)
        locked = try c.decodeIfPresent(Bool.self, forKey: .locked)
        notice = try c.decodeIfPresent(String.self, forKey: .notice)
        prevId = try c.decodeIfPresent(String.self, forKey: .prevId)
            ?? c.decodeIfPresent(String.self, forKey: .prevID)
            ?? c.decodeIfPresent(String.self, forKey: .snakePrev)
        nextId = try c.decodeIfPresent(String.self, forKey: .nextId)
            ?? c.decodeIfPresent(String.self, forKey: .nextID)
            ?? c.decodeIfPresent(String.self, forKey: .snakeNext)
    }
}

private struct CoreModesResponse: Decodable { var modes: [CoreModeInfo]? }
private struct CoreAuthStatusResponse: Decodable { var modes: [String: CoreAuthState]? }
private struct CoreChannelsResponse: Decodable { var channels: [CoreChannelTab]? }
private struct CoreSearchResponse: Decodable { var sections: [CoreSearchSection]? }
private struct CoreErrorEnvelope: Decodable {
    struct Body: Decodable { var code: String?; var message: String? }
    var error: Body?
}

// MARK: - Client

/// 只跟本机内核说话：先 `MyDouyinCoreStart` 拿 `apiBaseUrl`，之后所有请求打本地 HTTP。
actor CoreModeClient {
    static let shared = CoreModeClient()

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 45
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    func modeInfo(_ mode: String) async throws -> CoreModeInfo? {
        let response: CoreModesResponse = try await get("/api/v1/modes")
        return response.modes?.first { $0.id == mode }
    }

    func channels(_ mode: String) async throws -> [CoreChannelTab] {
        let response: CoreChannelsResponse = try await get("/api/v1/modes/\(mode)/channels")
        return response.channels ?? []
    }

    func feed(_ mode: String, channel: String, cursor: String) async throws -> CoreFeedPage {
        var query = [URLQueryItem(name: "channel", value: channel)]
        if !cursor.isEmpty { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await get("/api/v1/modes/\(mode)/feed", query: query)
    }

    func detail(_ mode: String, id: String) async throws -> CoreDetail {
        try await get("/api/v1/modes/\(mode)/detail", query: [URLQueryItem(name: "id", value: id)])
    }

    func play(_ mode: String, id: String, episodeIndex: Int, routeID: String) async throws -> CorePlaySession {
        var body: [String: Any] = ["source": mode, "id": id, "episodeIndex": max(0, episodeIndex)]
        if !routeID.isEmpty { body["routeId"] = routeID }
        return try await post("/api/v1/play", body: body)
    }

    func search(_ mode: String, keyword: String, cursor: String) async throws -> [CoreMediaCard] {
        var query = [
            URLQueryItem(name: "mode", value: mode),
            URLQueryItem(name: "q", value: keyword)
        ]
        if !cursor.isEmpty { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        let response: CoreSearchResponse = try await get("/api/v1/search", query: query)
        return (response.sections ?? []).flatMap { $0.items ?? [] }
    }

    /// 文本模式的章节正文（番茄小说 / 微信读书 / 漫画）。
    func chapter(mode: String, book: String, item: String) async throws -> CoreChapter {
        var query = [URLQueryItem(name: "book", value: book)]
        if !item.isEmpty { query.append(URLQueryItem(name: "item", value: item)) }
        return try await get("/api/v1/modes/\(mode)/chapter", query: query)
    }

    // MARK: Auth

    func authState(_ mode: String) async throws -> CoreAuthState? {
        let response: CoreAuthStatusResponse = try await get("/api/v1/auth/status")
        return response.modes?[mode]
    }

    /// 导入网页登录拿到的 Cookie（`name=value; name2=value2`），内核自己校验并保存。
    func importCookies(_ mode: String, cookieHeader: String) async throws -> CoreAuthState {
        let info = try await MyDouyinCoreRuntime.shared.info()
        guard let url = URL(string: info.apiBaseURL + "/api/v1/auth/\(mode)/import") else {
            throw ProviderError.invalid("内核地址无效：\(info.apiBaseURL)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data(cookieHeader.utf8)
        request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if !info.token.isEmpty { request.setValue("Bearer \(info.token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let envelope = try? JSONDecoder().decode(CoreErrorEnvelope.self, from: data)
            let message = envelope?.error?.message ?? String(decoding: data.prefix(200), as: UTF8.self)
            throw ProviderError.upstream("导入登录失败（HTTP \(status)）：\(message)")
        }
        guard let state = try? JSONDecoder().decode(CoreAuthState.self, from: data) else {
            throw ProviderError.upstream("内核返回的登录状态无法解析")
        }
        return state
    }

    // MARK: Transport

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        try await send(path, query: query, method: "GET", body: nil)
    }

    private func post<T: Decodable>(_ path: String, body: [String: Any]) async throws -> T {
        let data = try JSONSerialization.data(withJSONObject: body)
        return try await send(path, query: [], method: "POST", body: data)
    }

    private func send<T: Decodable>(_ path: String, query: [URLQueryItem], method: String, body: Data?) async throws -> T {
        let info = try await MyDouyinCoreRuntime.shared.info()
        guard var components = URLComponents(string: info.apiBaseURL + path) else {
            throw ProviderError.invalid("内核地址无效：\(info.apiBaseURL)")
        }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw ProviderError.invalid("请求地址无效：\(path)") }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if !info.token.isEmpty { request.setValue("Bearer \(info.token)", forHTTPHeaderField: "Authorization") }

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let envelope = try? JSONDecoder().decode(CoreErrorEnvelope.self, from: data)
            let message = envelope?.error?.message ?? String(decoding: data.prefix(200), as: UTF8.self)
            throw ProviderError.upstream("内核 HTTP \(status) · \(message)")
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw ProviderError.upstream("内核返回无法解析：\(error.localizedDescription)")
        }
    }
}
