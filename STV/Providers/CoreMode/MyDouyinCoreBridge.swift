import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(Darwin)
import Darwin
#endif

#if canImport(MyDouyinCore)
import MyDouyinCore
#endif

/// 抖音 / 人人视频走 MyDouyin 的 Go 内核（上游 `cmd/ioscore`）：内核在 App 进程内起一个本地
/// HTTP 服务，Swift 侧只请求 `apiBaseUrl`，签名、Cookie、播放解析都在 Go 里。
///
/// 框架由 `.github/workflows/build-core-ipa.yml` 从 `margbug01/MyDouyin` 编成
/// `Frameworks/MyDouyinCore.xcframework` 后链进来；没有链进来时 App 照常编译，
/// 「发现」里的平台卡片显示「内核未内置」，不会白屏。
enum MyDouyinCoreBuiltin {
    static var isLinked: Bool {
        #if canImport(MyDouyinCore)
        return true
        #else
        return false
        #endif
    }
}

struct CoreRuntimeInfo: Hashable {
    var apiBaseURL: String
    var mediaBaseURL: String
    var token: String
}

enum CoreRuntimeError: LocalizedError {
    case notLinked
    case start(String)

    var errorDescription: String? {
        switch self {
        case .notLinked:
            return "抖音内核未内置：先跑一遍「Build core + IPA」把 MyDouyinCore.xcframework 编出来再打包。"
        case .start(let message):
            return "抖音内核启动失败：\(message)"
        }
    }
}

/// 连不上本机内核（127.0.0.1）时的人话错误。原始 URLError 是英文
/// 「Could not connect to the server.」，直接上屏用户完全看不懂，
/// 也分不清是抖音挂了、VPN 拦了还是内核监听被系统回收了。
struct CoreConnectionError: LocalizedError {
    var code: URLError.Code
    /// 是否已经自动走过一轮内核恢复（Resume 重绑监听）仍失败。
    var recoveryAttempted: Bool

    var errorDescription: String? {
        let base = "连不上本机抖音内核（127.0.0.1 本地服务）"
        switch code {
        case .cannotConnectToHost, .cannotFindHost:
            return recoveryAttempted
                ? "\(base)，已自动尝试恢复内核仍失败。若开着 VPN/代理，请确认它没有拦截本机回环连接，或先关掉 VPN 再重试；仍不行请杀掉 App 重开。"
                : "\(base)。若开着 VPN/代理，请确认它没有拦截本机回环连接，或先关掉 VPN 再重试。"
        case .timedOut:
            return "\(base)，请求超时。内核可能正忙或已被系统挂起，稍后再试；若开着 VPN/代理可先关掉再试。"
        case .networkConnectionLost:
            return "\(base)，连接中途断开（常见于 App 切后台后内核监听被系统回收）。请重试，仍失败就杀掉 App 重开。"
        case .notConnectedToInternet:
            return "当前没有网络连接，抖音内容加载不了。连上网络后重试。"
        default:
            return "\(base)（\(code.rawValue)）。请重试；若开着 VPN/代理可先关掉再试，仍不行请杀掉 App 重开。"
        }
    }
}

/// 只跟本机内核（127.0.0.1）说话的传输层。
///
/// 两个曾经让「抖音所有分类加载失败」的坑都在这里堵：
/// 1. **系统代理劫持回环**：`URLSessionConfiguration.default` 会继承
///    VPN/代理 App（Shadowrocket/Clash 等）写入的系统 HTTP 代理，
///    连 127.0.0.1 内核的请求也被送去代理，代理连不上回环目标就回
///    `cannotConnectToHost`。音乐/红果早已显式关代理，内核通道漏了。
///    本机回环永远直连，这里把 HTTP/HTTPS/SOCKS 全部关掉。
/// 2. **后台挂起后监听被回收**：iOS 挂起 App 后 Go 内核的监听 socket
///    可能被系统回收，旧 `apiBaseUrl` 端口再也连不上；此前 App 从不
///    调用内核的 Suspend/Resume，地址还永久缓存，点「重新加载」也
///    只是重打死端口，直到杀 App。`perform` 撞 `cannotConnectToHost`
///    时先让内核 Resume（探活+重绑监听，可能换端口）再用新地址
///    重试一次；前后台切换也主动 Suspend/Resume。
enum CoreLoopbackNet {
    static let noProxyDictionary: [AnyHashable: Any] = [
        "HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
        "HTTPProxy": "", "HTTPSProxy": "", "SOCKSProxy": ""
    ]

    static func makeSession(timeout: TimeInterval = 25,
                            resourceTimeout: TimeInterval = 45) -> URLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = resourceTimeout
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        // 回环直连：绝不让 VPN/代理 App 的系统代理劫持本机内核请求。
        config.connectionProxyDictionary = noProxyDictionary
        return URLSession(configuration: config)
    }

    /// 共享回环会话（弹幕 WS 等无状态场景用）。
    static let session = makeSession()

    /// 是否值得「恢复内核后用新地址重试」：连接根本没建立
    /// （cannotConnectToHost/cannotFindHost）时请求确定没到内核，
    /// POST 重试也不会重复执行；超时/中途断开可能已执行，不自动重试。
    static func shouldRecoverAndRetry(_ code: URLError.Code) -> Bool {
        code == .cannotConnectToHost || code == .cannotFindHost
    }

    /// 发一次到本机内核的请求。`build` 拿到当前内核信息拼请求；
    /// 撞连接失败时恢复内核（可能换端口）后用新信息重拼重试一次。
    /// URLError 一律转人话 `CoreConnectionError`，不再把英文原样上屏。
    static func perform(session: URLSession = CoreLoopbackNet.session,
                        build: (CoreRuntimeInfo) throws -> URLRequest) async throws -> (Data, URLResponse) {
        let info = try await MyDouyinCoreRuntime.shared.info()
        do {
            return try await session.data(for: build(info))
        } catch let error as URLError {
            guard shouldRecoverAndRetry(error.code) else {
                // 超时/断开也顺手恢复内核，让下一次手动重试打到活端口。
                if error.code == .timedOut || error.code == .networkConnectionLost {
                    _ = await MyDouyinCoreRuntime.shared.recover()
                }
                throw CoreConnectionError(code: error.code, recoveryAttempted: false)
            }
            guard let recovered = await MyDouyinCoreRuntime.shared.recover() else {
                throw CoreConnectionError(code: error.code, recoveryAttempted: true)
            }
            do {
                return try await session.data(for: build(recovered))
            } catch let retryError as URLError {
                throw CoreConnectionError(code: retryError.code, recoveryAttempted: true)
            }
        }
    }
}

/// 内核在整个进程里只能起一次，起好后所有平台共用同一个本地 HTTP 服务。
actor MyDouyinCoreRuntime {
    static let shared = MyDouyinCoreRuntime()

    /// 内核本地 API 的地址，供同步代码（章节图片拼相对路径等）直接取用；启动成功后写入。
    nonisolated(unsafe) static var cachedApiBaseURL = ""

    private var ready: CoreRuntimeInfo?
    private var starting: Task<CoreRuntimeInfo, Error>?
    private var recovering: Task<CoreRuntimeInfo?, Never>?
    private var lifecycleInstalled = false

    func info() async throws -> CoreRuntimeInfo {
        if let ready { return ready }
        if let starting { return try await starting.value }
        let task = Task<CoreRuntimeInfo, Error> { try await Self.startCore() }
        starting = task
        do {
            let info = try await task.value
            ready = info
            Self.cachedApiBaseURL = info.apiBaseURL
            installLifecycleObservers()
            return info
        } catch {
            starting = nil
            throw error
        }
    }

    /// 内核连接失败后的恢复：调内核 Resume（探活 /api/v1/health，
    /// 监听被系统回收就重绑，可能换端口），把新地址写回缓存。
    /// 并发调用合并成一次。内核没起过/没链进来时返回 nil。
    func recover() async -> CoreRuntimeInfo? {
        guard ready != nil else { return nil }
        if let recovering { return await recovering.value }
        let task = Task<CoreRuntimeInfo?, Never> { Self.resumeCore() }
        recovering = task
        let info = await task.value
        recovering = nil
        if let info {
            ready = info
            Self.cachedApiBaseURL = info.apiBaseURL
        }
        return info
    }

    /// 前后台生命周期：进后台让内核 Suspend（关空闲连接/媒体流），
    /// 回前台 Resume（探活+重绑被回收的监听）。上游专门导出了这对
    /// 接口给 iOS 用，此前 App 一次都没接，是后台回来全分类连不上的
    /// 主因之一。只在内核真起成功后装一次。
    private func installLifecycleObservers() {
        guard !lifecycleInstalled else { return }
        lifecycleInstalled = true
        #if canImport(UIKit)
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                           object: nil, queue: nil) { _ in
            Task { await MyDouyinCoreRuntime.shared.suspendCore() }
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification,
                           object: nil, queue: nil) { _ in
            Task { _ = await MyDouyinCoreRuntime.shared.recover() }
        }
        #endif
    }

    private func suspendCore() {
        guard ready != nil else { return }
        Self.callCoreVoid("MyDouyinCoreSuspend")
    }

    // MARK: 内核 C 接口（dlsym 动态取，旧预编译内核缺符号也不编译失败）

    private typealias CoreInfoFn = @convention(c) () -> UnsafeMutablePointer<CChar>?
    private typealias CoreVoidFn = @convention(c) () -> Void
    private typealias CoreFreeFn = @convention(c) (UnsafeMutablePointer<CChar>?) -> Void

    private static func coreSymbol<T>(_ name: String, as type: T.Type) -> T? {
        #if canImport(Darwin)
        guard let handle = dlopen(nil, RTLD_NOW),
              let sym = dlsym(handle, name) else { return nil }
        return unsafeBitCast(sym, to: T.self)
        #else
        return nil
        #endif
    }

    private static func callCoreVoid(_ name: String) {
        guard MyDouyinCoreBuiltin.isLinked,
              let fn = coreSymbol(name, as: CoreVoidFn.self) else { return }
        fn()
    }

    /// 调 `MyDouyinCoreResume` 并解析它返回的最新 Info。
    /// 符号不存在（旧内核）或返回 error 时返回 nil，调用方走人话报错。
    private static func resumeCore() -> CoreRuntimeInfo? {
        guard MyDouyinCoreBuiltin.isLinked,
              let fn = coreSymbol("MyDouyinCoreResume", as: CoreInfoFn.self),
              let raw = fn() else { return nil }
        defer {
            if let freeFn = coreSymbol("MyDouyinCoreFreeString", as: CoreFreeFn.self) {
                freeFn(raw)
            }
        }
        let json = String(cString: raw)
        guard let decoded = try? JSONDecoder().decode(InfoJSON.self, from: Data(json.utf8)),
              decoded.error?.isEmpty ?? true,
              let api = decoded.apiBaseUrl, !api.isEmpty,
              URL(string: api) != nil else { return nil }
        return CoreRuntimeInfo(apiBaseURL: api,
                               mediaBaseURL: decoded.mediaBaseUrl ?? "",
                               token: decoded.token ?? "")
    }

    private struct InfoJSON: Decodable {
        var apiBaseUrl: String?
        var mediaBaseUrl: String?
        var token: String?
        var error: String?
    }

    private static func startCore() async throws -> CoreRuntimeInfo {
        guard MyDouyinCoreBuiltin.isLinked else { throw CoreRuntimeError.notLinked }
        guard #available(iOS 17.0, *) else { throw CoreRuntimeError.start("该内核要求 iOS 17 及以上") }

        // 内核在 iOS 上要求 dataDir 就是 App 的 Application Support（它会和
        // os.UserConfigDir() 做 SameFile 比较），cacheDir 用 Caches，别自己再套子目录。
        let fm = FileManager.default
        guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            throw CoreRuntimeError.start("取不到 Application Support 目录")
        }
        try? fm.createDirectory(at: support, withIntermediateDirectories: true)
        try? fm.createDirectory(at: caches, withIntermediateDirectories: true)
        let dataDir = support
        let cacheDir = caches

        #if canImport(MyDouyinCore)
        guard let raw = MyDouyinCoreStart(dataDir.path, cacheDir.path, "{}") else {
            throw CoreRuntimeError.start("内核没有返回启动信息")
        }
        defer { MyDouyinCoreFreeString(raw) }
        let json = String(cString: raw)

        guard let decoded = try? JSONDecoder().decode(InfoJSON.self, from: Data(json.utf8)) else {
            throw CoreRuntimeError.start("启动信息无法解析：\(json.prefix(160))")
        }
        if let message = decoded.error, !message.isEmpty {
            throw CoreRuntimeError.start(message)
        }
        guard let api = decoded.apiBaseUrl, let url = URL(string: api), !api.isEmpty else {
            throw CoreRuntimeError.start("内核没有返回本地 API 地址")
        }
        _ = url
        return CoreRuntimeInfo(apiBaseURL: api, mediaBaseURL: decoded.mediaBaseUrl ?? "", token: decoded.token ?? "")
        #else
        throw CoreRuntimeError.notLinked
        #endif
    }
}
