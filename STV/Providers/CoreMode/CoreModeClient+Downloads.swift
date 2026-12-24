import Combine
import Foundation

// MARK: - 离线下载（MyDouyin 内核 downloads.go / model.go DownloadItem）
//
// 接口照抄上游 iOS CoreClient + 内核路由（server.go）：
//   GET    /api/v1/downloads                      列表（新→旧）
//   POST   /api/v1/downloads                      入队 {source,id,title,…}
//   POST   /api/v1/downloads/{jobId}/cancel       取消（回更新后的 item）
//   POST   /api/v1/downloads/{jobId}/retry        重试（回更新后的 item）
//   DELETE /api/v1/downloads/{jobId}              删除任务+文件（回 {ok}）
// 完成件的播放地址在 item.fileUrl（内核本机服务，带 token；progressive 是
// 单文件、hls 是本地分片包），filePath 是容器内绝对路径。
// 内核还会发 WS `download.updated` 事件，本 App 没有事件通道，
// 改为有在途任务时轮询列表（本机请求，便宜且诚实，不假装实时推送）。

/// 一个下载任务（字段与上游 `CoreDownloadItem` 一致，全部可选容错）。
struct CoreDownloadItem: Decodable, Hashable {
    var jobId: String?
    var source: String?
    var id: String?
    var title: String?
    var subtitle: String?
    var author: String?
    var cover: String?
    var aspect: String?
    var episodeIndex: Int?
    var episodeId: String?
    var quality: String?
    /// "video" / "audio"。
    var mediaType: String?
    /// "progressive"（单文件）/ "hls"（本地分片包）。
    var streamType: String?
    /// queued / downloading / completed / failed / canceled。
    var status: String?
    /// 0...1。
    var progress: Double?
    var bytesDone: Int64?
    var bytesTotal: Int64?
    var filePath: String?
    var fileUrl: String?
    var error: String?
    var createdAt: String?
    var updatedAt: String?

    var identity: String { jobId ?? "\(source ?? "")|\(id ?? "")|\(episodeIndex ?? 0)" }
    // Identifiable.id 与内核内容 id 同名冲突：列表用 identity 做 ForEach id，
    // 这里的 id 仍是内容 id（与上游一致），故不让 ForEach 直接吃 element.id。

    enum Phase { case active, completed, failed }

    /// queued/downloading 在途；completed 完成；其余（含未知状态）按失败处理，
    /// 这样能重试/删除，不会卡死在「下载中」假象里（与上游 phase 同口径）。
    var phase: Phase {
        switch status {
        case "queued", "downloading": return .active
        case "completed": return .completed
        default: return .failed
        }
    }

    var isAudio: Bool { mediaType == "audio" }
    var isHLSBundle: Bool { streamType == "hls" }
    var clampedProgress: Double { min(1, max(0, progress ?? 0)) }

    var displayTitle: String {
        let text = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "未命名内容" : text
    }

    /// 来源的人话名（只认已知 mode，未知原样显示，不编造）。
    var sourceLabel: String {
        switch source {
        case "douyin": return "抖音"
        case "bili": return "哔哩哔哩"
        case "hongguo": return "红果短剧"
        case "renren": return "人人视频"
        case "ximalaya": return "喜马拉雅"
        case "tiktok": return "TikTok"
        case "youtube": return "YouTube"
        case "live": return "聚合直播"
        case "tvbox": return "TVBox"
        default: return source ?? "内核"
        }
    }

    /// 状态行文案：进度/大小/失败原因都来自内核回包，不本地推算冒充。
    var statusText: String {
        switch phase {
        case .active:
            if status == "queued" { return "排队中" }
            let percent = Int((clampedProgress * 100).rounded())
            var text = "下载中 \(percent)%"
            if let done = bytesDone, done > 0 {
                text += " · \(Self.byteText(done))"
                if let total = bytesTotal, total > done {
                    text += " / \(Self.byteText(total))"
                }
            }
            return text
        case .completed:
            var text = isAudio ? "已下载（音频）" : "已下载"
            if let total = bytesTotal, total > 0 {
                text += " · \(Self.byteText(total))"
            } else if let done = bytesDone, done > 0 {
                text += " · \(Self.byteText(done))"
            }
            if isHLSBundle { text += " · 分片包（只能在本 App 播放）" }
            return text
        case .failed:
            if status == "canceled" { return "已取消" }
            let reason = (error ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return reason.isEmpty ? "下载失败" : "下载失败：\(reason)"
        }
    }

    static func byteText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// 完成件的本地单文件（progressive 且文件还在容器里）。
    var localFileURL: URL? {
        guard phase == .completed, !isHLSBundle,
              let filePath, !filePath.isEmpty,
              FileManager.default.fileExists(atPath: filePath) else { return nil }
        return URL(fileURLWithPath: filePath)
    }
}

private struct CoreDownloadsResponse: Decodable { var items: [CoreDownloadItem]? }
private struct CoreDownloadOKResponse: Decodable { var ok: Bool? }

extension CoreModeClient {
    func downloads() async throws -> [CoreDownloadItem] {
        let response: CoreDownloadsResponse = try await get("/api/v1/downloads")
        return response.items ?? []
    }

    /// 入队一个内容（抖音一条视频 / 其他模式一集）。内核对同 source+id+集数
    /// 的在途/已完成任务去重，直接回已有任务——调用方按回包 status 措辞，
    /// 不要无条件说「已加入」。
    func enqueueDownload(mode: String, card: CoreMediaCard,
                         quality: String = "",
                         episodeIndex: Int = 0, episodeId: String = "",
                         routeId: String = "") async throws -> CoreDownloadItem {
        var body: [String: Any] = [
            "source": mode,
            "id": card.id,
            "title": card.title ?? "",
            "subtitle": card.subtitle ?? "",
            "author": card.author ?? "",
            "cover": card.cover ?? "",
            "aspect": card.aspect ?? "",
            "routeId": routeId,
            "episodeIndex": max(0, episodeIndex),
            "episodeId": episodeId,
            "quality": quality,
            "audioQuality": ""
        ]
        if body["title"] as? String == "" { body["title"] = card.author ?? "" }
        return try await post("/api/v1/downloads", body: body)
    }

    func cancelDownload(jobId: String) async throws -> CoreDownloadItem {
        try await post("/api/v1/downloads/\(Self.downloadPathEscaped(jobId))/cancel", body: [:])
    }

    func retryDownload(jobId: String) async throws -> CoreDownloadItem {
        try await post("/api/v1/downloads/\(Self.downloadPathEscaped(jobId))/retry", body: [:])
    }

    func deleteDownload(jobId: String) async throws {
        let _: CoreDownloadOKResponse = try await send(
            "/api/v1/downloads/\(Self.downloadPathEscaped(jobId))",
            query: [], method: "DELETE", body: nil, photos: false)
    }

    /// 清除最近搜索（DELETE /api/v1/search/recent?q=，空 q 清全部；
    /// 上游 deleteRecent 同口径）。此前前端只读 recent、从没接删除。
    func deleteRecentSearch(query: String = "") async throws {
        let _: CoreDownloadOKResponse = try await send(
            "/api/v1/search/recent",
            query: [URLQueryItem(name: "q", value: query)],
            method: "DELETE", body: nil, photos: false)
    }

    private static func downloadPathEscaped(_ raw: String) -> String {
        raw.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? raw
    }
}

// MARK: - 下载状态店

/// 全 App 一份下载列表：抖音更多菜单、模式长按菜单、下载管理页共用。
/// 有在途任务时每 2 秒轮询内核列表（内核无事件通道接入前的诚实做法）；
/// 全部结束即停表，不后台空转。失败原因原样保留给 UI，不吞。
@MainActor
final class CoreDownloadsStore: ObservableObject {
    static let shared = CoreDownloadsStore()

    @Published private(set) var items: [CoreDownloadItem] = []
    @Published private(set) var loading = false
    /// 最近一次拉列表失败的原因（内核未内置/未启动等）；成功后清空。
    @Published private(set) var loadError: String?
    private var pollTask: Task<Void, Never>?
    private var didLoadOnce = false

    var activeCount: Int { items.filter { $0.phase == .active }.count }
    var completedCount: Int { items.filter { $0.phase == .completed }.count }

    /// 首次进下载相关页面时拉一次；之后靠轮询/动作回包维护。
    func loadIfNeeded() {
        guard !didLoadOnce else { return }
        Task { await refresh() }
    }

    func refresh() async {
        if items.isEmpty { loading = true }
        defer { loading = false }
        do {
            items = try await CoreModeClient.shared.downloads()
            loadError = nil
            didLoadOnce = true
        } catch {
            if error.isStaleAccount { return }
            loadError = Self.message(for: error)
        }
        updatePolling()
    }

    /// 入队并回任务本体（调用方据 status 措辞：排队/下载中/已下载过）。
    @discardableResult
    func enqueue(mode: String, card: CoreMediaCard, quality: String = "") async throws -> CoreDownloadItem {
        let item = try await CoreModeClient.shared.enqueueDownload(
            mode: mode, card: card, quality: quality)
        upsert(item)
        didLoadOnce = true
        updatePolling()
        return item
    }

    func cancel(_ item: CoreDownloadItem) async throws {
        guard let jobId = item.jobId, !jobId.isEmpty else { return }
        upsert(try await CoreModeClient.shared.cancelDownload(jobId: jobId))
        updatePolling()
    }

    func retry(_ item: CoreDownloadItem) async throws {
        guard let jobId = item.jobId, !jobId.isEmpty else { return }
        upsert(try await CoreModeClient.shared.retryDownload(jobId: jobId))
        updatePolling()
    }

    func delete(_ item: CoreDownloadItem) async throws {
        guard let jobId = item.jobId, !jobId.isEmpty else { return }
        try await CoreModeClient.shared.deleteDownload(jobId: jobId)
        items.removeAll { $0.jobId == jobId }
        updatePolling()
    }

    /// 入队成功的人话提示（去重命中已完成时不说「已加入」）。
    static func enqueueNotice(for item: CoreDownloadItem) -> String {
        switch item.phase {
        case .completed: return "这条已经下载过了，在「下载管理」里"
        case .active: return "已加入离线下载，可在「下载管理」看进度"
        case .failed: return "下载没能开始：\(item.statusText)"
        }
    }

    static func message(for error: Error) -> String {
        if let api = error as? CoreAPIError { return api.message }
        if error is CoreRuntimeError {
            return (error as? LocalizedError)?.errorDescription ?? "抖音内核不可用，下载暂时用不了"
        }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private func upsert(_ item: CoreDownloadItem) {
        if let jobId = item.jobId,
           let index = items.firstIndex(where: { $0.jobId == jobId }) {
            items[index] = item
        } else {
            items.insert(item, at: 0)
        }
    }

    private func updatePolling() {
        if activeCount > 0 {
            guard pollTask == nil else { return }
            pollTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    guard let self, !Task.isCancelled else { return }
                    await self.refresh()
                    if self.activeCount == 0 { break }
                }
                self?.pollTask = nil
            }
        } else {
            pollTask?.cancel()
            pollTask = nil
        }
    }
}
