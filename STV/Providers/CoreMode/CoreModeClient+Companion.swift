import Foundation

// MARK: - 客厅伴侣配对（内核原生支持，客户端接通）
//
// 内核路由（上游 internal/core/server.go + companion.go，只读核对）：
//   GET    /api/v1/companion/discover     局域网 UDP 发现 {peers:[{id,name,ver,host,port}]}
//   POST   /api/v1/companion/pair         {host, port, code} code 为电脑显示的
//                                         6 位配对码；port 可省（0），内核用
//                                         UDP 探测补端口。成功 {paired,peerId,peerName}，
//                                         内核随即自动同步电脑配置/登录/历史。
//   DELETE /api/v1/companion/pair         解除当前配对
//   GET    /api/v1/companion/status       {paired,online,peerId,peerName,host,port,
//                                          capabilities,lastSyncAt,saved:[…]}
//   POST   /api/v1/companion/sync         手动同步 {files,history}
//   POST   /api/v1/companion/activate     {peerId} 切换到已保存的伴侣
//   DELETE /api/v1/companion/saved/{id}   删除已保存记录
//
// 配对后电脑成为 TVBox type-3 站点的安卓源引擎（SetExternalEngine）并提供
// 网页求值/YouTube 准备等 offload；配对状态由内核持久化（companion.json），
// 客户端不另存地址/配对码（配对码是一次性的，绝不落盘）。

struct CoreCompanionPeer: Decodable, Identifiable, Hashable {
    var id: String
    var name: String?
    var ver: String?
    var host: String?
    var port: Int?

    var displayName: String {
        let n = (name ?? "").trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? (host ?? id) : n
    }
    var address: String {
        guard let host, !host.isEmpty else { return "" }
        return port.map { "\(host):\($0)" } ?? host
    }
}

struct CoreCompanionSaved: Decodable, Identifiable, Hashable {
    var peerId: String
    var peerName: String?
    var host: String?
    var port: Int?
    var version: String?
    var active: Bool?
    var online: Bool?
    var capabilities: [String]?
    var lastSyncAt: String?
    var hasSnapshot: Bool?
    var snapshotFiles: Int?
    var id: String { peerId }

    var displayName: String {
        let n = (peerName ?? "").trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? (host ?? peerId) : n
    }
    var address: String {
        guard let host, !host.isEmpty else { return "" }
        return port.map { "\(host):\($0)" } ?? host
    }
}

struct CoreCompanionStatus: Decodable, Hashable {
    var paired: Bool?
    var online: Bool?
    var peerId: String?
    var peerName: String?
    var host: String?
    var port: Int?
    var capabilities: [String]?
    var lastSyncAt: String?
    var saved: [CoreCompanionSaved]?

    init() {}

    var isPaired: Bool { paired == true }
    var isOnline: Bool { online == true }
    var savedList: [CoreCompanionSaved] { saved ?? [] }
    var displayName: String {
        let n = (peerName ?? "").trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? (host ?? "客厅伴侣") : n
    }
}

struct CoreCompanionSyncResult: Decodable {
    var files: Int?
    var history: Int?
}

private struct CoreCompanionDiscoverResponse: Decodable { var peers: [CoreCompanionPeer]? }
private struct CoreCompanionPairResponse: Decodable {
    var paired: Bool?
    var peerId: String?
    var peerName: String?
}
private struct CoreCompanionOK: Decodable { var ok: Bool? }

extension CoreModeClient {
    func companionStatus() async throws -> CoreCompanionStatus {
        try await get("/api/v1/companion/status")
    }

    /// 局域网发现（内核 UDP 广播约 1.5s）。发现不到不等于不能配——
    /// 手填地址 + 配对码走同一条 pair 路由。
    func companionDiscover() async throws -> [CoreCompanionPeer] {
        let response: CoreCompanionDiscoverResponse = try await get("/api/v1/companion/discover")
        return response.peers ?? []
    }

    /// 配对。`host` 可带 `:port`（内核 parseCompanionAddr 解析，含全角标点
    /// 容错）；`port` 为 0 时内核 UDP 探测。`code` 必须 6 位，内核校验并
    /// 把失败原因（无路由/拒绝连接/超时…）写进错误文案，UI 原样显形。
    @discardableResult
    func companionPair(host: String, port: Int = 0, code: String) async throws -> String {
        let response: CoreCompanionPairResponse = try await post(
            "/api/v1/companion/pair",
            body: ["host": host, "port": port, "code": code])
        return response.peerName ?? ""
    }

    func companionUnpair() async throws {
        let _: CoreCompanionOK = try await send(
            "/api/v1/companion/pair", query: [], method: "DELETE", body: nil, photos: false)
    }

    func companionSync() async throws -> CoreCompanionSyncResult {
        try await post("/api/v1/companion/sync", body: [:])
    }

    func companionActivate(peerId: String) async throws {
        let _: CoreCompanionOK = try await post(
            "/api/v1/companion/activate", body: ["peerId": peerId])
    }

    func companionRemoveSaved(peerId: String) async throws {
        let escaped = peerId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? peerId
        let _: CoreCompanionOK = try await send(
            "/api/v1/companion/saved/\(escaped)", query: [],
            method: "DELETE", body: nil, photos: false)
    }
}
