import Foundation

/// 用户可见错误文案的唯一收口（收敛批6 状态系统）。
///
/// 规则：
/// - 先按类别给人话：无网络 / 超时 / 连不上 / 未登录 / 需验证 / 不支持；
/// - 本 App 自己写的 `LocalizedError` 文案（中文）原样用，但把「内核」
///   这类内部词换掉、上游/参数前缀去掉；
/// - 系统/第三方英文原文不直抛 UI，只进日志（同文案 60 秒内只记一次，
///   避免视图 body 反复调用刷屏）。
/// 不引入全局网络监听：分类只看这一次错误本身。
func userMessage(_ error: Error) -> String {
    if error is CancellationError { return "操作已取消" }

    if let urlError = error as? URLError {
        return networkMessage(code: urlError.code)
    }
    let ns = error as NSError
    if ns.domain == NSURLErrorDomain {
        return networkMessage(code: URLError.Code(rawValue: ns.code))
    }

    if let core = error as? CoreAPIError {
        if core.isNeedLogin { return "还没有登录，登录后才能看这里的内容" }
        if core.isNeedVerify { return "需要先完成验证，验证后再重试" }
        if core.isUnsupported { return "此版本暂不支持这个功能" }
        return sanitized(core.message) ?? "操作失败，请稍后重试"
    }
    if let site = error as? SiteError, case .needsVerification = site {
        return sanitized(site.errorDescription ?? "") ?? "需要先完成网页验证，验证后再重试"
    }
    if error is CoreRuntimeError {
        return "此版本暂不支持该平台"
    }
    if let connection = error as? CoreConnectionError {
        switch connection.code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            return "当前没有网络连接，连上网络后重试"
        case .timedOut:
            return "连接超时，检查网络后重试"
        default:
            return "连不上本机平台服务；若开着 VPN/代理，请确认它没有拦截本机连接，或先关掉再重试"
        }
    }
    if let provider = error as? ProviderError {
        switch provider {
        case .unsupported(let m):
            return sanitized(m).map { "此版本暂不支持：\($0)" } ?? "此版本暂不支持"
        case .upstream(let m), .invalid(let m):
            if let classified = classifyByText(m) { return classified }
            return sanitized(m) ?? "操作失败，请稍后重试"
        }
    }

    // 自己写的 LocalizedError：中文文案可直接给用户（仍做内部词清理）。
    if let localized = error as? LocalizedError,
       let text = localized.errorDescription {
        if let classified = classifyByText(text) { return classified }
        if let clean = sanitized(text) { return clean }
    }
    // 插件/书源等透传的文本：先按关键词分类，中文短句才原样给。
    let raw = error.localizedDescription
    if let classified = classifyByText(raw) { return classified }
    if let clean = sanitized(raw) { return clean }

    logRawError(error)
    return "操作失败，请稍后重试"
}

private func networkMessage(code: URLError.Code) -> String {
    switch code {
    case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
        return "当前没有网络连接，连上网络后重试"
    case .timedOut:
        return "连接超时，检查网络后重试"
    case .cannotFindHost, .dnsLookupFailed:
        return "找不到服务器，检查网络或代理后重试"
    case .cannotConnectToHost, .networkConnectionLost, .resourceUnavailable:
        return "连不上服务器，检查网络或代理后重试"
    case .secureConnectionFailed, .serverCertificateUntrusted,
         .serverCertificateHasBadDate, .serverCertificateNotYetValid,
         .serverCertificateHasUnknownRoot, .clientCertificateRejected,
         .clientCertificateRequired:
        return "安全连接失败，检查系统时间或代理后重试"
    case .userAuthenticationRequired, .userCancelledAuthentication:
        return "登录已失效，重新登录后再试"
    case .cancelled:
        return "操作已取消"
    case .fileDoesNotExist, .noPermissionsToReadFile:
        return "文件不存在或没有读取权限"
    case .fileIsDirectory, .cannotOpenFile, .cannotCloseFile,
         .cannotRemoveFile, .cannotMoveFile, .cannotWriteToFile:
        return "文件读写失败，请重试"
    default:
        return "网络请求失败，检查网络后重试"
    }
}

/// 按文本关键词分类（插件 JS / 书源 / 平台透传的错误没有类型信息）。
private func classifyByText(_ raw: String) -> String? {
    let text = raw.lowercased()
    if text.contains("need_login") || text.contains("need login")
        || text.contains("未登录") || text.contains("请先登录")
        || text.contains("登录已失效") || text.contains("login required")
        || text.contains("unauthorized") || text.contains("http 401") {
        return "还没有登录或登录已失效，登录后重试"
    }
    if text.contains("need_verify") || text.contains("需要验证")
        || text.contains("人机验证") || text.contains("cloudflare")
        || text.contains("captcha") || text.contains("验证码") {
        return "需要先完成验证，验证后再重试"
    }
    if text.contains("timed out") || text.contains("timeout")
        || text.contains("超时") {
        return "连接超时，检查网络后重试"
    }
    if text.contains("not connected to the internet")
        || text.contains("no internet") || text.contains("没有网络")
        || text.contains("无网络") || text.contains("network is unreachable") {
        return "当前没有网络连接，连上网络后重试"
    }
    if text.contains("couldn't be completed") || text.contains("could not be completed") {
        return "操作失败，请稍后重试"
    }
    if text.contains("could not connect") || text.contains("cannot connect")
        || text.contains("connection lost") || text.contains("连不上") {
        return "连不上服务器，检查网络或代理后重试"
    }
    return nil
}

/// 清理内部词与无意义前缀；清理后若不是中文短句则返回 nil（不直抛）。
private func sanitized(_ raw: String) -> String? {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    for prefix in ["上游错误：", "上游错误:", "参数错误：", "参数错误:", "暂不支持：", "暂不支持:"] {
        if text.hasPrefix(prefix) { text = String(text.dropFirst(prefix.count)) }
    }
    text = text
        .replacingOccurrences(of: "抖音内核未内置", with: "此版本暂不支持抖音")
        .replacingOccurrences(of: "内核未内置", with: "此版本暂不支持该平台")
        .replacingOccurrences(of: "没有内置内核", with: "此版本暂不支持该平台")
        .replacingOccurrences(of: "当前内核不支持", with: "此版本暂不支持")
        .replacingOccurrences(of: "内核暂不支持", with: "此版本暂不支持")
        .replacingOccurrences(of: "内核不支持", with: "此版本暂不支持")
        .replacingOccurrences(of: "更新内核", with: "更新 App")
        .replacingOccurrences(of: "升级内核", with: "更新 App")
        .replacingOccurrences(of: "本机内核", with: "本机")
        .replacingOccurrences(of: "内核里", with: "本机")
        .replacingOccurrences(of: "内核", with: "平台服务")
    // 纯英文/符号的系统原文不给用户；含中文且不太长才原样。
    let hasChinese = text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    guard hasChinese, text.count <= 160 else { return nil }
    return text
}

private let rawErrorLogLock = NSLock()
private var lastRawErrorLog: (signature: String, at: Date)?

private func logRawError(_ error: Error) {
    let ns = error as NSError
    let signature = "\(ns.domain)|\(ns.code)|\(error.localizedDescription)"
    rawErrorLogLock.lock()
    let now = Date()
    if let last = lastRawErrorLog, last.signature == signature,
       now.timeIntervalSince(last.at) < 60 {
        rawErrorLogLock.unlock()
        return
    }
    lastRawErrorLog = (signature, now)
    rawErrorLogLock.unlock()
    NSLog("%@", "[STV] userMessage raw error: \(signature)")
}

/// 首屏失败标题（句式定版「X加载失败」+ 分类）：无网络/超时/未登录/需验证
/// 先说清类别，其余统一「加载失败」。
func errorStateTitle(_ error: Error) -> String {
    if let core = error as? CoreAPIError {
        if core.isNeedLogin { return "还没有登录" }
        if core.isNeedVerify { return "需要验证" }
        if core.isUnsupported { return "此版本暂不支持" }
    }
    if error is CoreRuntimeError { return "此版本暂不支持" }
    let message = userMessage(error)
    if message.hasPrefix("当前没有网络") { return "没有网络连接" }
    if message.hasPrefix("连接超时") { return "连接超时" }
    if message.contains("还没有登录") || message.contains("登录已失效") { return "还没有登录" }
    if message.contains("完成验证") || message.contains("网页验证") || message.contains("站点验证") { return "需要验证" }
    return "加载失败"
}
