import Foundation

// MARK: - 聚合直播 / 喜马拉雅的内核接口（阶段 C-2）
//
// 字段对齐上游 `internal/core/model.go` + `mode_live.go` / `mode_ximalaya.go`
// / `live_comment.go` / `live_follow.go`。基础模型（卡片/频道/筛选/互动）复用
// CoreModeClient.swift 里的类型；这里只补直播与听书多出来的部分：
// - detail 的 resume* / canFollow / canCollect（专辑续听、直播关注、订阅）
// - play 的 routes（直播线路）/ episodes 带 ref（喜马拉雅 trackId）/ nextCard
// - POST /api/v1/live/comment（仅抖音直播间，内核 liveMode.SendLiveComment）
// - POST /api/v1/live/follows（粘贴链接/房间号加关注）
// - POST /api/v1/play/progress 带 episodeIndex/ref（喜马拉雅靠它记收听历史
//   与免费听时计量，见 mode_ximalaya.go Report）
// - WS 弹幕地址拼装（PlaySession.danmaku.wsEndpoint 是相对路径）
//
// 传输层在这里自带一份最小实现，不动 CoreModeClient 的私有 send()：
// 并行任务都在改客户端时，这份扩展可以独立合并。

/// 直播卡片 extra 里的平台/房间/状态（内核 statusCard / biliRoomCard /
/// douyinVideoLiveCard / searchRoomCard 统一写入）。
extension CoreMediaCard {
    /// `huya` / `douyu` / `bilibili` / `douyin`。
    var livePlatform: String? { extra?["platform"]?.stringValue }
    /// extra.roomId 内核可能给字符串也可能给数字（虎牙/斗鱼/B站房间号是数字），
    /// 只认 stringValue 时数字房号取不到、进房/弹幕拿错号。
    var liveRoomId: String? { extra?["roomId"]?.idStringValue }
    /// `live` / `offline` / `replay` / `unknown`（内核 live.State*）。
    var liveState: String? { extra?["state"]?.stringValue ?? extra?["liveStatus"]?.stringValue }
    var isRoomOnline: Bool { isLive == true || liveState == "live" }

    var livePlatformLabel: String? {
        switch livePlatform {
        case "huya": return "虎牙"
        case "douyu": return "斗鱼"
        case "bilibili": return "B站"
        case "douyin": return "抖音"
        default: return nil
        }
    }
}

/// 选集里的一集。喜马拉雅：`id`/`ref` 都是 trackId，`extra.albumId` 是专辑；
/// 直播 detail 只有一集「进入直播间」。
struct LiveAudioEpisode: Decodable, Hashable, Identifiable {
    var index: Int
    var id: String
    var title: String?
    var ref: Int64?
    var durationSec: Int?
    var extra: [String: CoreExtraValue]?

    var isPaid: Bool { extra?["isPaid"]?.boolValue == true }
}

struct LiveAudioRoute: Decodable, Hashable, Identifiable {
    var id: String
    var name: String?
    var episodes: [LiveAudioEpisode]?
}

/// `GET /api/v1/modes/{mode}/detail` 的完整版（比 CoreDetail 多 resume 与关注态）。
struct LiveAudioDetail: Decodable {
    var card: CoreMediaCard
    var description: String?
    var tags: [String]?
    var year: String?
    var area: String?
    var actors: [String]?
    var routes: [LiveAudioRoute]?
    var resumeRouteId: String?
    var resumeEpisodeIndex: Int?
    var resumePositionSec: Int?
    var related: [CoreMediaCard]?
    var canCollect: Bool?
    var collected: Bool?
    var canFollow: Bool?
    var followed: Bool?

    /// 全部选集拍平（喜马拉雅超过 200 集时内核按 200 一组拆 route，index 全局连续）。
    var allEpisodes: [LiveAudioEpisode] {
        (routes ?? []).flatMap { $0.episodes ?? [] }.sorted { $0.index < $1.index }
    }
}

/// 播放会话里的线路引用：直播是 CDN 线路（含 H.264 兼容线路），喜马拉雅恒为选集。
struct LiveAudioRouteRef: Decodable, Hashable, Identifiable {
    var id: String
    var name: String?
    var active: Bool?
}

/// `POST /api/v1/play` 的完整版（比 CorePlaySession 多 routes/nextCard，episodes 带 ref）。
struct LiveAudioPlaySession: Decodable {
    var sessionId: String?
    var source: String?
    var id: String?
    var title: String?
    var subtitle: String?
    var author: String?
    var cover: String?
    var isLive: Bool?
    var streamUrl: String?
    var streamType: String?
    var headers: [String: String]?
    var durationSec: Int?
    var resumePositionSec: Int?
    var qualities: [CoreQuality]?
    var routes: [LiveAudioRouteRef]?
    var episodes: [LiveAudioEpisode]?
    var currentEpisodeIndex: Int?
    var danmaku: CoreDanmakuInfo?
    var actions: CorePlayActions?
    var nextCard: CoreMediaCard?
}

/// `POST /api/v1/live/comment` 返回：评论以弹幕条目回显。
struct LiveCommentResult: Decodable {
    var item: CoreDanmakuItem
}

/// `POST /api/v1/live/follows` 返回：被关注的房间卡片，`added=false` 表示本来就关注了。
struct LiveFollowResult: Decodable {
    var card: CoreMediaCard
    var added: Bool?
}

extension CoreModeClient {
    /// 完整 detail（直播间信息 / 专辑详情 + 选集 + 续听位置）。
    func liveAudioDetail(_ mode: String, id: String) async throws -> LiveAudioDetail {
        try await liveAudioGet("/api/v1/modes/\(mode)/detail",
                               query: [URLQueryItem(name: "id", value: id)])
    }

    /// 完整 play。直播：`routeId` 选线路、`quality` 选清晰度、`extra` 回传卡片
    /// extra（内核用 rawCover 记历史封面）；喜马拉雅：`episodeId` 是 trackId，
    /// 不传则按 `episodeIndex` 取集。
    func liveAudioPlay(_ mode: String, id: String, episodeIndex: Int = 0,
                       episodeId: String = "", routeId: String = "",
                       quality: String = "",
                       extra: [String: Any] = [:]) async throws -> LiveAudioPlaySession {
        var body: [String: Any] = ["source": mode, "id": id,
                                   "episodeIndex": max(0, episodeIndex)]
        if !episodeId.isEmpty { body["episodeId"] = episodeId }
        if !routeId.isEmpty { body["routeId"] = routeId }
        if !quality.isEmpty { body["quality"] = quality }
        if !extra.isEmpty { body["extra"] = extra }
        return try await liveAudioPost("/api/v1/play", body: body)
    }

    /// 直播间发评论。内核只支持抖音房（source=`live` 时 id=`douyin:<webRID>`，
    /// source=`douyin` 时 id=`live:<webRID>`），且要已登录抖音 + 本机 WebView 签名；
    /// 不满足时抛 CoreAPIError（need_login / unsupported / companion），原样给用户看。
    func sendLiveComment(source: String, id: String, text: String) async throws -> CoreDanmakuItem {
        let result: LiveCommentResult = try await liveAudioPost(
            "/api/v1/live/comment",
            body: ["source": source, "id": id, "text": text]
        )
        return result.item
    }

    /// 粘贴直播间链接 / 分享口令 / 房间号（如 `hy:660000`）加关注。
    func followLiveByInput(_ input: String) async throws -> LiveFollowResult {
        try await liveAudioPost("/api/v1/live/follows", body: ["input": input])
    }

    /// 带集数/引用的进度回写。喜马拉雅靠它记收听历史、续听位置与免费听时计量，
    /// `ref` 必须是 trackId；直播只记 hub 历史。失败静默（与 reportProgress 一致）。
    func reportLiveAudioProgress(mode: String, id: String, sessionId: String = "",
                                 episodeIndex: Int, episodeId: String = "", ref: Int64 = 0,
                                 positionSec: Int, durationSec: Int, finished: Bool,
                                 card: CoreMediaCard? = nil) async {
        var cardBody: [String: Any] = ["source": mode, "id": id]
        if let card {
            if let title = card.title { cardBody["title"] = title }
            if let author = card.author { cardBody["author"] = author }
            if let authorId = card.authorId { cardBody["authorId"] = authorId }
            if let cover = card.cover { cardBody["cover"] = cover }
            if let isLive = card.isLive { cardBody["isLive"] = isLive }
        }
        var body: [String: Any] = [
            "source": mode, "id": id,
            "episodeIndex": max(0, episodeIndex),
            "positionSec": max(0, positionSec),
            "durationSec": max(0, durationSec),
            "finished": finished, "card": cardBody
        ]
        if !sessionId.isEmpty { body["sessionId"] = sessionId }
        if !episodeId.isEmpty { body["episodeId"] = episodeId }
        if ref != 0 { body["ref"] = ref }
        let _: LiveAudioOK? = try? await liveAudioPost("/api/v1/play/progress", body: body)
    }

    /// 把 PlaySession 给的相对 WS 路径（`/api/v1/danmaku/ws?source=live&roomId=…`）
    /// 拼成本机内核的 ws:// 地址，并带上鉴权 token（内核 authorized() 认 query token
    /// 与 Bearer 头；WS 握手带头也可以，但 query 更省事且只连本机）。
    func liveDanmakuWebSocketURL(endpointPath: String) async throws -> URL {
        let info = try await MyDouyinCoreRuntime.shared.info()
        guard var components = URLComponents(string: info.apiBaseURL + endpointPath) else {
            throw ProviderError.invalid("弹幕地址无效：\(endpointPath)")
        }
        components.scheme = components.scheme == "https" ? "wss" : "ws"
        if !info.token.isEmpty {
            var query = components.queryItems ?? []
            query.append(URLQueryItem(name: "token", value: info.token))
            components.queryItems = query
        }
        guard let url = components.url else {
            throw ProviderError.invalid("弹幕地址无效：\(endpointPath)")
        }
        return url
    }

    // MARK: - 最小传输（与 CoreModeClient.send 同语义，独立一份避免动私有实现）

    private func liveAudioGet<T: Decodable>(_ path: String, query: [URLQueryItem]) async throws -> T {
        try await liveAudioSend(path, query: query, method: "GET", body: nil)
    }

    private func liveAudioPost<T: Decodable>(_ path: String, body: [String: Any]) async throws -> T {
        let data = try JSONSerialization.data(withJSONObject: body)
        return try await liveAudioSend(path, query: [], method: "POST", body: data)
    }

    private func liveAudioSend<T: Decodable>(_ path: String, query: [URLQueryItem],
                                             method: String, body: Data?) async throws -> T {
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
        if !info.token.isEmpty {
            request.setValue("Bearer \(info.token)", forHTTPHeaderField: "Authorization")
        }

        // 账号代次守卫与主 transport 同语义（直播/喜马拉雅切账号同样不串回调）。
        let accountGuard = await CoreAccountGuard.classify(
            path: path, query: query, body: body, method: method)
        do {
            let (data, response) = try await liveAudioURLSession.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                throw Self.liveAudioAPIError(data: data, status: status)
            }
            let decoded: T
            do {
                decoded = try JSONDecoder().decode(T.self, from: data)
            } catch {
                throw ProviderError.upstream("内核返回无法解析：\(error.localizedDescription)")
            }
            try await accountGuard.verifySuccess()
            return decoded
        } catch {
            try await accountGuard.verifyFailure(error)
        }
    }

    private static func liveAudioAPIError(data: Data, status: Int) -> CoreAPIError {
        struct Envelope: Decodable {
            struct Verify: Decodable { var pageUrl: String? }
            struct Body: Decodable {
                var code: String?
                var message: String?
                var action: String?
                var verify: Verify?
            }
            var error: Body?
        }
        let body = (try? JSONDecoder().decode(Envelope.self, from: data))?.error
        let raw = String(decoding: data.prefix(200), as: UTF8.self)
        return CoreAPIError(
            code: body?.code ?? "http_\(status)",
            message: body?.message ?? (raw.isEmpty ? "内核 HTTP \(status)" : "内核 HTTP \(status) · \(raw)"),
            action: body?.action,
            status: status,
            verifyPageURL: body?.verify?.pageUrl
        )
    }
}

private struct LiveAudioOK: Decodable { var ok: Bool? }

/// 扩展里不能放存储属性，会话放文件级（与 CoreModeClient 自己的 session 同配置）。
private let liveAudioURLSession: URLSession = {
    let config = URLSessionConfiguration.default
    config.timeoutIntervalForRequest = 25
    config.timeoutIntervalForResource = 45
    config.httpShouldSetCookies = false
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    return URLSession(configuration: config)
}()
