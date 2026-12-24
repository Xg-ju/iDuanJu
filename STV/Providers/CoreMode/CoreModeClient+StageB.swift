import Foundation

// MARK: - 阶段 B 客户端扩展：多账号 / 登录态 / 直播评论与弹幕 WS
//
// 路由与字段对齐上游内核（只读核对）：
// - `GET    /api/v1/auth/{mode}/accounts`            → `{accounts:[SavedAccount]}`
// - `POST   /api/v1/auth/{mode}/accounts/{id}/switch`→ 同上（切换后的列表）
// - `DELETE /api/v1/auth/{mode}/accounts/{id}`       → 同上（删除后的列表；删当前账号等于退出它，
//                                                       内核会自动启用剩下的第一个账号）
// - `POST   /api/v1/auth/{mode}/logout`              → `{ok}`（退出并忘记当前账号，同上自动切换）
// - `POST   /api/v1/auth/{mode}/verified`            → `{ok}`（本机过完验证后通知内核）
// - `POST   /api/v1/live/comment` `{source,id,text}` → `{item:DanmakuItem}`；
//   抖音 id 形如 `live:<webRID>`，文本 1...50 字（内核 `dy.LiveCommentLimit`），
//   未登录回 `need_login`，本机无 WebView 签名页回 `need_companion`，都不假装成功。
// - `GET    /api/v1/danmaku/ws?source=&roomId=`      → WS，每帧一个 DanmakuItem JSON；
//   roomId 是去掉 `live:` 前缀的 webRID（play 会话 `danmaku.wsEndpoint` 已拼好相对路径）。
// SavedAccount（model.go）：`{id,name,handle?,avatar?,active}`；id 是 secUID 或
// `s-<session 摘要>`，进 URL 前仍做百分号编码，不假设字符集。
//
// 传输层自带一份（不改 CoreModeClient.swift 的 private send，避免与并行任务冲突）；
// 错误信封解析与主文件一致，抛同一个 CoreAPIError，need_verify/need_login 判断复用阶段 A。

/// 内核保存的一个登录账号（`GET /auth/{mode}/accounts`）。
struct CoreSavedAccount: Decodable, Hashable, Identifiable {
    var id: String
    var name: String?
    var handle: String?
    var avatar: String?
    var active: Bool?

    var isActive: Bool { active ?? false }
    var displayName: String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "已保存账号" : trimmed
    }
}

/// 扫码登录开始（`QRStart`，model.go）：`qrUrl` 两种形态——
/// `data:` 图片（红果/喜马拉雅，内核直接给二维码图）或待编码的文本
/// URL（B站/人人/YouTube 设备码激活链接，客户端自己生成二维码）。
/// YouTube 另带 `userCode`/`verificationUrl` 供手动输入。
struct CoreQRStart: Decodable {
    var sessionId: String?
    var qrUrl: String?
    var userCode: String?
    var verificationUrl: String?
    var expiresInSec: Int?
    var pollIntervalSec: Int?
    var hint: String?
}

/// 扫码轮询（`QRPoll`）：status = waiting/scanned/confirmed/expired/failed。
struct CoreQRPoll: Decodable {
    var qrUrl: String?
    var slowDown: Bool?
    var status: String?
    var account: String?
    var message: String?
}

private struct CoreAccountsResponse: Decodable { var accounts: [CoreSavedAccount]? }
private struct CoreLiveCommentResponse: Decodable { var item: CoreDanmakuItem? }
private struct CoreStageBOKResponse: Decodable { var ok: Bool? }
private struct CoreStageBErrorEnvelope: Decodable {
    struct Verify: Decodable { var pageUrl: String?; var probeUrl: String? }
    struct Body: Decodable {
        var code: String?
        var message: String?
        var action: String?
        var verify: Verify?
    }
    var error: Body?
}

extension CoreModeClient {

    // MARK: 多账号

    /// 已保存账号列表（含当前启用标记）。不支持多账号的模式内核回 `unsupported`。
    func accounts(_ mode: String) async throws -> [CoreSavedAccount] {
        let response: CoreAccountsResponse = try await stageBSend(
            "/api/v1/auth/\(mode)/accounts", method: "GET", body: nil)
        return response.accounts ?? []
    }

    /// 切换到已保存账号，返回切换后的列表。切换后旧账号的分页/缓存由内核清掉，
    /// 调用方应重拉当前频道，不要沿用旧账号的列表。
    func switchAccount(_ mode: String, id: String) async throws -> [CoreSavedAccount] {
        let response: CoreAccountsResponse = try await stageBSend(
            "/api/v1/auth/\(mode)/accounts/\(Self.pathEscaped(id))/switch",
            method: "POST", body: nil)
        return response.accounts ?? []
    }

    /// 删除一个已保存账号，返回删除后的列表。删的是当前账号时内核会退出它，
    /// 并自动启用剩下的第一个（没有则变未登录）——UI 文案要把这点讲清。
    func removeAccount(_ mode: String, id: String) async throws -> [CoreSavedAccount] {
        let response: CoreAccountsResponse = try await stageBSend(
            "/api/v1/auth/\(mode)/accounts/\(Self.pathEscaped(id))",
            method: "DELETE", body: nil)
        return response.accounts ?? []
    }

    /// 退出当前账号（内核同时忘记它；有其他已保存账号时自动切换过去）。
    func logout(_ mode: String) async throws {
        let _: CoreStageBOKResponse = try await stageBSend(
            "/api/v1/auth/\(mode)/logout", method: "POST", body: nil)
    }

    /// 本机页面过完平台验证后通知内核（`need_verify` 的收尾；无此能力的模式回 unsupported）。
    func markVerified(_ mode: String) async throws {
        let _: CoreStageBOKResponse = try await stageBSend(
            "/api/v1/auth/\(mode)/verified", method: "POST", body: nil)
    }

    // MARK: 直播

    /// 直播间发评论。`id` 是直播卡 id（抖音 `live:<webRID>`）。
    /// 成功返回内核确认的弹幕条目（可直接上屏）；失败抛 CoreAPIError，
    /// 调用方按 need_login / need_verify / need_companion 分别引导，绝不先上屏假装发了。
    func sendLiveComment(mode: String, id: String, text: String) async throws -> CoreDanmakuItem {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = try JSONSerialization.data(withJSONObject: [
            "source": mode, "id": id, "text": trimmed
        ])
        let response: CoreLiveCommentResponse = try await stageBSend(
            "/api/v1/live/comment", method: "POST", body: body)
        guard let item = response.item else {
            throw ProviderError.upstream("内核没有返回直播评论结果")
        }
        return item
    }

    /// 直播弹幕 WS 地址：优先用 play 会话给的 `danmaku.wsEndpoint`（相对路径），
    /// 没有就按 `source + roomId` 自己拼。内核鉴权认 `Authorization: Bearer` 或
    /// `?token=`（core.go authorized），WS 握手带不了自定义头时靠 query token。
    func liveDanmakuURL(mode: String, roomId: String, wsEndpoint: String?) async throws -> URL {
        let info = try await MyDouyinCoreRuntime.shared.info()
        let path: String
        if let wsEndpoint, !wsEndpoint.isEmpty {
            path = wsEndpoint
        } else {
            var query = URLComponents()
            query.queryItems = [
                URLQueryItem(name: "source", value: mode),
                URLQueryItem(name: "roomId", value: roomId)
            ]
            path = "/api/v1/danmaku/ws" + (query.percentEncodedQuery.map { "?\($0)" } ?? "")
        }
        guard var components = URLComponents(string: info.apiBaseURL + path) else {
            throw ProviderError.invalid("弹幕地址无效：\(path)")
        }
        components.scheme = (components.scheme == "https") ? "wss" : "ws"
        if !info.token.isEmpty {
            var items = components.queryItems ?? []
            if !items.contains(where: { $0.name == "token" }) {
                items.append(URLQueryItem(name: "token", value: info.token))
                components.queryItems = items
            }
        }
        guard let url = components.url else {
            throw ProviderError.invalid("弹幕地址无效：\(path)")
        }
        return url
    }

    // MARK: 扫码登录（可选登录平台：红果/人人/B站/YouTube/喜马拉雅/插件）

    /// 开始扫码登录：`POST /api/v1/auth/{mode}/qr/start`。
    /// 内核不支持扫码的模式回 `unsupported`，调用方据此给诚实说明。
    func qrStart(_ mode: String) async throws -> CoreQRStart {
        try await stageBSend("/api/v1/auth/\(mode)/qr/start", method: "POST", body: nil)
    }

    /// 轮询扫码状态：`GET /api/v1/auth/{mode}/qr/poll?sessionId=`。
    /// confirmed 时内核已保存登录并触发云同步（红果收藏/历史），
    /// 账号代次只在 confirmed 时递增，waiting 轮询不误杀在途请求。
    func qrPoll(_ mode: String, sessionId: String) async throws -> CoreQRPoll {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+")
        let escaped = sessionId.addingPercentEncoding(
            withAllowedCharacters: allowed) ?? sessionId
        return try await stageBSend(
            "/api/v1/auth/\(mode)/qr/poll?sessionId=\(escaped)",
            method: "GET", body: nil,
            accountChangedWhen: { $0.status == "confirmed" })
    }

    /// Token 导入（人人）：内核 `ImportAuth` 收 `{"token":"…"}`，
    /// 与 Cookie 导入共用 import 路由，只是 body 不是 Cookie 头。
    func importToken(_ mode: String, token: String) async throws -> CoreAuthState {
        let data = try JSONSerialization.data(withJSONObject: ["token": token])
        return try await importCookies(mode, cookieHeader: String(decoding: data, as: UTF8.self))
    }

    // MARK: Transport（阶段 B 自带，与主文件同语义）

    private static func pathEscaped(_ value: String) -> String {
        // 账号 id 进路径段：secUID 一般是 [A-Za-z0-9_-]，仍按段编码兜底，
        // 避免 id 里出现 / ? # 时把路由打歪。
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private func stageBSend<T: Decodable>(_ path: String, method: String, body: Data?,
                                          accountChangedWhen: ((T) -> Bool)? = nil) async throws -> T {
        // 账号代次守卫与主 transport 同语义：switch/remove/logout 成功递增代次，
        // 切换前发出的在途请求回包即丢弃，不写新账号状态。
        let accountGuard = await CoreAccountGuard.classify(
            path: path, query: [], body: body, method: method)
        do {
            // 回环直连（关系统代理）+ 连接失败恢复内核重试，见 CoreLoopbackNet；
            // 此前用 URLSession.shared，VPN 系统代理会劫持 127.0.0.1 请求。
            let (data, response) = try await CoreLoopbackNet.perform { info in
                guard let url = URL(string: info.apiBaseURL + path) else {
                    throw ProviderError.invalid("内核地址无效：\(info.apiBaseURL)")
                }
                var request = URLRequest(url: url)
                request.httpMethod = method
                request.httpBody = body
                request.timeoutInterval = 25
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
                if !info.token.isEmpty {
                    request.setValue("Bearer \(info.token)", forHTTPHeaderField: "Authorization")
                }
                return request
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                let envelope = try? JSONDecoder().decode(CoreStageBErrorEnvelope.self, from: data)
                let errorBody = envelope?.error
                let raw = String(decoding: data.prefix(200), as: UTF8.self)
                throw CoreAPIError(
                    code: errorBody?.code ?? "http_\(status)",
                    message: errorBody?.message ?? (raw.isEmpty ? "内核 HTTP \(status)" : "内核 HTTP \(status) · \(raw)"),
                    action: errorBody?.action,
                    status: status,
                    verifyPageURL: errorBody?.verify?.pageUrl
                )
            }
            let decoded: T
            do {
                decoded = try JSONDecoder().decode(T.self, from: data)
            } catch {
                throw ProviderError.upstream("内核返回无法解析：\(error.localizedDescription)")
            }
            try await accountGuard.verifySuccess(
                accountChanged: accountChangedWhen?(decoded) ?? true)
            return decoded
        } catch {
            try await accountGuard.verifyFailure(error)
        }
    }
}
