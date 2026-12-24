import Foundation

// MARK: - 阶段 C 模式扩展（红果 / B站通用模式浏览器）
//
// 内核路由（上游 internal/core/server.go）：
//   GET    /api/v1/auth/{mode}/accounts                 多账号列表（bili）
//   POST   /api/v1/auth/{mode}/accounts/{id}/switch     切换账号
//   DELETE /api/v1/auth/{mode}/accounts/{id}            移除已保存账号
//   POST   /api/v1/auth/{mode}/logout                   退出当前账号
//   GET    /api/v1/modes/{mode}/folders?id=             收藏夹列表（folderCollector 模式）
//   POST   /api/v1/modes/{mode}/folders                 新建收藏夹 {title, private, id?}
//   POST   /api/v1/play/interact                        带 folderId 的收藏
//
// 注意：当前上游 bili 未实现 folderCollector，folders 接口会对 bili 返回
// unsupported；bili 的收藏走 interact collect（默认收藏夹），收藏夹内容在
// mine 频道的 shelves 里。客户端把 unsupported 当「无收藏夹选择」优雅降级。

/// 可收藏进的收藏夹（`CollectFolder`，folders.go）。`contains` = 是否已含当前视频。
struct CoreCollectFolder: Decodable, Hashable, Identifiable {
    var id: String
    var title: String?
    var `private`: Bool?
    var contains: Bool?
}

private struct CoreAccountsResponse: Decodable { var accounts: [CoreSavedAccount]? }
private struct CoreFoldersResponse: Decodable { var folders: [CoreCollectFolder]? }
private struct CoreModeOKResponse: Decodable { var ok: Bool? }

extension CoreModeClient {

    // 多账号方法见 CoreModeClient+StageB.swift（合并去重）。

    // MARK: 收藏夹

    /// 当前视频可收藏进的收藏夹（含是否已在夹内）。
    func collectFolders(_ mode: String, id: String) async throws -> [CoreCollectFolder] {
        let response: CoreFoldersResponse = try await get(
            "/api/v1/modes/\(mode)/folders",
            query: [URLQueryItem(name: "id", value: id)])
        return response.folders ?? []
    }

    /// 新建收藏夹；`id` 非空时新建即把该视频收进去。
    func createCollectFolder(_ mode: String, title: String, isPrivate: Bool = false,
                             id: String = "") async throws -> CoreCollectFolder {
        var body: [String: Any] = ["title": title, "private": isPrivate]
        if !id.isEmpty { body["id"] = id }
        return try await post("/api/v1/modes/\(mode)/folders", body: body)
    }

    /// 带收藏夹的互动：`collect` + `folderId` 把视频收进/移出指定夹；
    /// folderId 为空等同原 `interact`（模式默认收藏夹）。
    func interact(mode: String, id: String, authorId: String,
                  action: String, on: Bool, folderId: String) async throws -> CorePlayActions {
        var body: [String: Any] = ["source": mode, "id": id, "action": action, "on": on]
        if !authorId.isEmpty { body["authorId"] = authorId }
        if !folderId.isEmpty { body["folderId"] = folderId }
        return try await post("/api/v1/play/interact", body: body)
    }

    /// 带 episodeId 的播放：B站合集/收藏夹的每一集是另一个 BV 号，
    /// 内核靠 episodeId 定位（mode_bili.go playVideo），只传 index 会播错集。
    func play(mode: String, id: String, episodeIndex: Int, routeID: String,
              episodeId: String) async throws -> CorePlaySession {
        var body: [String: Any] = ["source": mode, "id": id,
                                   "episodeIndex": max(0, episodeIndex)]
        if !routeID.isEmpty { body["routeId"] = routeID }
        if !episodeId.isEmpty { body["episodeId"] = episodeId }
        return try await post("/api/v1/play", body: body)
    }

    // MARK: 弹幕

    /// 内核点播弹幕是 6 分钟一段（adaptDanmakuSeg）；长视频逐段拉齐合并。
    /// `durationSec` 未知（0）时拉到空段为止，上限 40 段（4 小时）防失控。
    func danmakuAllSegments(mode: String, id: String, episode: Int = 0,
                            durationSec: Int = 0) async throws -> [CoreDanmakuItem] {
        let segmentSec = 360
        let maxSegments = durationSec > 0
            ? min(40, max(1, (durationSec + segmentSec - 1) / segmentSec))
            : 40
        var all: [CoreDanmakuItem] = []
        for segment in 0..<maxSegments {
            let items = try await danmaku(mode: mode, id: id, episode: episode, segment: segment)
            if items.isEmpty, segment > 0 { break }
            all.append(contentsOf: items)
            if items.isEmpty { break }
        }
        return all.sorted { $0.timeSec < $1.timeSec }
    }

    /// 把内核相对路径（如 play session 的 `danmaku.endpoint`）拼成带 token 的
    /// 绝对地址，供播放器弹幕管线（DanmakuFile）直接拉取；token 走 query 是
    /// 内核为图片/字幕/弹幕这类无请求头场景预留的鉴权方式（core.go authorized）。
    func absoluteCoreURL(_ path: String) async -> String? {
        guard !path.isEmpty else { return nil }
        if path.hasPrefix("http://") || path.hasPrefix("https://") { return path }
        guard let info = try? await MyDouyinCoreRuntime.shared.info() else { return nil }
        var url = info.apiBaseURL + (path.hasPrefix("/") ? path : "/" + path)
        if !info.token.isEmpty {
            url += (url.contains("?") ? "&" : "?") + "token="
                + (info.token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? info.token)
        }
        return url
    }

    private static func pathEscaped(_ raw: String) -> String {
        raw.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? raw
    }
}
