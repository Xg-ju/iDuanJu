import Foundation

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

/// 内核在整个进程里只能起一次，起好后所有平台共用同一个本地 HTTP 服务。
actor MyDouyinCoreRuntime {
    static let shared = MyDouyinCoreRuntime()

    /// 内核本地 API 的地址，供同步代码（章节图片拼相对路径等）直接取用；启动成功后写入。
    nonisolated(unsafe) static var cachedApiBaseURL = ""

    private var ready: CoreRuntimeInfo?
    private var starting: Task<CoreRuntimeInfo, Error>?

    func info() async throws -> CoreRuntimeInfo {
        if let ready { return ready }
        if let starting { return try await starting.value }
        let task = Task<CoreRuntimeInfo, Error> { try await Self.startCore() }
        starting = task
        do {
            let info = try await task.value
            ready = info
            Self.cachedApiBaseURL = info.apiBaseURL
            return info
        } catch {
            starting = nil
            throw error
        }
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

        struct InfoJSON: Decodable {
            var apiBaseUrl: String?
            var mediaBaseUrl: String?
            var token: String?
            var error: String?
        }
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
