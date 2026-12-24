import Foundation
import Security

/// AI 插件工厂 MVP：用户自备 OpenAI 兼容接口的 key，给一个站点网址，
/// 工厂抓取页面 → 脱敏成结构样本 → 让模型按 idj1 规范生成插件 →
/// 沙箱锁定权限 → 冒烟测试（真跑 home/search/detail）→ 失败把错误喂回模型自修（最多 3 轮）→
/// 通过后交给用户确认安装（走既有 PluginStore.commit，不绕过任何安装校验）。
///
/// 安全边界：
/// - key 只存 Keychain，只发给用户自己填的接口地址；不进备份、不进日志。
/// - 发给模型的只有脱敏结构样本（去脚本/样式、长 token/邮箱/电话抹除、文本截断），不带 Cookie。
/// - 生成插件的权限被宿主强制收紧：域名只许目标站同域、关 login/cloudflare/storage/cookieShare、
///   无 settings/update/integrity；脚本静态扫描拒绝 eval/import/fetch 等沙箱外能力。
/// - 运行时仍是既有 QuickJS 沙箱（域名白名单、内存/超时上限），工厂不新增任何执行通道。
enum AIPluginFactory {

    // MARK: - 配置（用户自备 key）

    struct Config {
        var baseURL: String
        var model: String
        var apiKey: String

        static func load() -> Config {
            let d = UserDefaults.standard
            return Config(
                baseURL: d.string(forKey: "stv.aiFactory.baseURL") ?? "https://api.openai.com/v1",
                model: d.string(forKey: "stv.aiFactory.model") ?? "",
                apiKey: Keychain.get() ?? ""
            )
        }

        func save() {
            let d = UserDefaults.standard
            d.set(baseURL, forKey: "stv.aiFactory.baseURL")
            d.set(model, forKey: "stv.aiFactory.model")
            Keychain.set(apiKey.isEmpty ? nil : apiKey)
        }
    }

    private enum Keychain {
        static let service = "stv.aiFactory"
        static let account = "apiKey"
        static func get() -> String? {
            let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                                      kSecAttrAccount: account, kSecReturnData: true,
                                      kSecMatchLimit: kSecMatchLimitOne]
            var r: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data else { return nil }
            return String(decoding: d, as: UTF8.self)
        }
        static func set(_ value: String?) {
            let base: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
            SecItemDelete(base as CFDictionary)
            guard let value, !value.isEmpty else { return }
            var add = base
            add[kSecValueData] = Data(value.utf8)
            add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    struct Request {
        var targetURL: String
        var name: String
        var type: PluginType
        var adult: Bool
    }

    struct Result {
        var pending: PendingInstall
        var rounds: Int
        var log: [String]
    }

    enum FactoryError: LocalizedError {
        case badInput(String)
        case http(String)
        case model(String)
        case exhausted([String])
        var errorDescription: String? {
            switch self {
            case .badInput(let m), .http(let m), .model(let m): return m
            case .exhausted(let log): return "自修 3 轮仍未通过冒烟测试：\n" + log.suffix(6).joined(separator: "\n")
            }
        }
    }

    // MARK: - 主流程

    static func generate(config: Config, request: Request,
                         progress: @escaping @MainActor (String) -> Void) async throws -> Result {
        var log: [String] = []
        func note(_ s: String) async { log.append(s); await progress(s) }

        guard let target = URL(string: request.targetURL.trimmingCharacters(in: .whitespaces)),
              let scheme = target.scheme, ["http", "https"].contains(scheme),
              let host = target.host, !host.isEmpty else {
            throw FactoryError.badInput("目标网址不合法，请填完整的 http(s) 地址")
        }
        guard !config.apiKey.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw FactoryError.badInput("先填你自己的 API key（只存本机钥匙串）")
        }
        guard !config.model.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw FactoryError.badInput("先填模型名，如 gpt-4o-mini / deepseek-chat")
        }

        await note("抓取目标页…")
        let html = try await fetchHTML(target)
        let sample = desensitize(html: html, base: target)
        await note("结构样本 \(sample.count) 字（已脱敏）")

        var feedback: String?
        var previousSource: String?
        for round in 1...3 {
            await note("第 \(round) 轮生成…")
            let reply = try await chat(config: config,
                                       system: systemPrompt(type: request.type),
                                       user: userPrompt(request: request, host: host, sample: sample,
                                                        feedback: feedback, previousSource: previousSource))
            do {
                let (manifestRaw, source) = try parseBundle(reply)
                let manifest = lock(manifestRaw, request: request, host: host)
                try scan(source: source)
                await note("校验 manifest + 编译检查…")
                let pending = try PluginStore.validate(manifest: manifest, source: Data(source.utf8),
                                                       origin: "AI 插件工厂")
                await note("冒烟测试（真跑 home/search/detail）…")
                let smokeNotes = try await smoke(manifest: manifest, source: source)
                for n in smokeNotes { await note(n) }
                await note("冒烟通过，等待确认安装")
                return Result(pending: pending, rounds: round, log: log)
            } catch {
                let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                await note("第 \(round) 轮未通过：\(msg)")
                feedback = msg
                if let (_, src) = try? parseBundle(reply) { previousSource = src }
                if round == 3 { throw FactoryError.exhausted(log) }
            }
        }
        throw FactoryError.exhausted(log)
    }

    // MARK: - 抓取与脱敏

    private static func fetchHTML(_ url: URL) async throws -> String {
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        req.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<400).contains(http.statusCode) {
            throw FactoryError.http("目标页返回 HTTP \(http.statusCode)，换个能直接打开的网址试试")
        }
        guard data.count <= 4 << 20 else { throw FactoryError.http("目标页过大（>4MB）") }
        return String(decoding: data, as: UTF8.self)
    }

    /// 把 HTML 压成脱敏结构样本：去 script/style/svg/注释，只留标签骨架 + class/id +
    /// 模板化 href 路径 + 截断文本；长 token、邮箱、手机号一律抹除。纯函数，可测。
    static func desensitize(html: String, base: URL) -> String {
        var s = html
        for tag in ["script", "style", "svg", "noscript", "iframe"] {
            s = s.replacingOccurrences(of: "(?is)<\(tag)\\b[^>]*>.*?</\(tag)>", with: "", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: "(?s)<!--.*?-->", with: "", options: .regularExpression)
        // 抹除疑似凭证/个人信息（在截断之前，避免半截泄漏）
        s = s.replacingOccurrences(of: "[A-Za-z0-9_\\-+/=]{32,}", with: "{token}", options: .regularExpression)
        s = s.replacingOccurrences(of: "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}", with: "{email}", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\b1[3-9]\\d{9}\\b", with: "{phone}", options: .regularExpression)

        var out: [String] = []
        if let title = firstMatch("(?is)<title[^>]*>(.*?)</title>", in: s) {
            out.append("TITLE: " + clip(stripTags(title), 80))
        }
        // 链接路径模板统计：/vod/123.html → /vod/{id}.html
        var patterns: [String: Int] = [:]
        for href in matches("(?i)href\\s*=\\s*[\"']([^\"']+)[\"']", in: s) {
            guard let u = URL(string: href, relativeTo: base) else { continue }
            let path = u.path.replacingOccurrences(of: "\\d+", with: "{id}", options: .regularExpression)
            if !path.isEmpty, path != "/" { patterns[path, default: 0] += 1 }
        }
        let topPatterns = patterns.sorted { $0.value > $1.value }.prefix(30)
        if !topPatterns.isEmpty {
            out.append("LINK_PATTERNS:")
            out.append(contentsOf: topPatterns.map { "  \($0.key) ×\($0.value)" })
        }
        // 标签骨架：只保留 tag + class/id，文本截断
        var skeleton = s
        skeleton = skeleton.replacingOccurrences(
            of: "(?i)<(\\w+)([^>]*)>",
            with: "<$1>",
            options: .regularExpression)
        // 上一步丢了 class/id；从原文另抽 class 词频补回结构线索
        var classes: [String: Int] = [:]
        for c in matches("(?i)class\\s*=\\s*[\"']([^\"']+)[\"']", in: s) {
            for w in c.split(separator: " ") where w.count >= 3 { classes[String(w), default: 0] += 1 }
        }
        let topClasses = classes.sorted { $0.value > $1.value }.prefix(40)
        if !topClasses.isEmpty {
            out.append("CLASSES: " + topClasses.map { "\($0.key)×\($0.value)" }.joined(separator: " "))
        }
        let text = stripTags(skeleton)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        out.append("TEXT_SAMPLE: " + clip(text, 3000))
        // 原始结构片段（脱敏后）：给模型看真实嵌套，截断封顶
        out.append("HTML_SAMPLE:\n" + clip(s, 16000))
        return clip(out.joined(separator: "\n"), 24000)
    }

    private static func stripTags(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func clip(_ s: String, _ n: Int) -> String {
        s.count <= n ? s : String(s.prefix(n)) + "…[截断]"
    }

    private static func firstMatch(_ pattern: String, in s: String) -> String? {
        matches(pattern, in: s).first
    }

    private static func matches(_ pattern: String, in s: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(s.startIndex..., in: s)
        return re.matches(in: s, range: range).compactMap { m in
            guard m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: s) else { return nil }
            return String(s[r])
        }
    }

    // MARK: - 提示词

    private static func systemPrompt(type: PluginType) -> String {
        """
        你是 i短剧 idj1 插件作者。只输出一个 JSON 对象，不要解释、不要代码围栏：
        {"manifest": {...}, "source": "<main.js 全文>"}

        manifest 字段：schema=1, id(反向域名小写), name, version="1.0.0",
        author={"name":"AI插件工厂"}, type="\(type.rawValue)", adult(布尔),
        minAppVersion="1.0.0", entry="main.js",
        permissions={"http":["目标域名","*.目标域名"]}, capabilities=[已实现函数名]。

        脚本规则（QuickJS 沙箱，单文件，无 import/require/eval/fetch/XMLHttpRequest）：
        export default { async home({}) {...}, async category({id,page}) {...},
          async search({keyword,page}) {...}, async detail({id}) {...}, async play({line,episodeId,id}) {...} }
        类型 \(type.rawValue) 必须实现：\(type.requiredCapabilities.joined(separator: ", "))，并尽量实现 home/category/search。
        网络只能用 await host.http.get(url) / host.http.post(url, body)，返回 {status, text, headers}；
        解析 HTML 用 host.html.parse(text, baseUrl)，节点有 text()/attr(k)/select(q)/selectFirst(q)。
        列表项 {id, title, cover?, remarks?}，id/title 不空，地址补全为绝对 http(s)。
        home 返回 {categories:[{id,name}], items:[...]}；category/search 返回 {items, page, hasMore}；
        detail 返回 {title, cover, desc, lines:[{name, episodes:[{id,name}]}]}（小说：chapters，漫画：chapters+pages）。
        play 返回 {streams:[{name,url,format:"hls"|"mp4",headers?}]}。
        出错 throw host.error('E_PARSE','原因')，不要吞错返回空列表冒充没数据。
        """
    }

    private static func userPrompt(request: Request, host: String, sample: String,
                                   feedback: String?, previousSource: String?) -> String {
        var p = """
        目标站：\(request.targetURL)（域名 \(host)）
        插件名：\(request.name.isEmpty ? host : request.name)
        类型：\(request.type.rawValue)（\(request.type.label)），adult=\(request.adult)

        以下是目标页的脱敏结构样本（脚本/样式已去除、token 已抹除）：
        \(sample)
        """
        if let feedback {
            p += "\n\n上一版未通过校验/冒烟，错误如下，请修正后输出完整新版 JSON：\n\(feedback)"
            if let previousSource {
                p += "\n\n上一版脚本：\n" + clip(previousSource, 12000)
            }
        }
        return p
    }

    // MARK: - 模型调用（OpenAI 兼容）

    /// OpenAI 兼容 chat 调用，AI 全套（AISuite）共用同一 key/接口。
    static func chat(config: Config, system: String, user: String) async throws -> String {
        let message = try await chatRaw(config: config, messages: [
            ["role": "system", "content": system],
            ["role": "user", "content": user],
        ], tools: nil, temperature: 0.2)
        guard let content = message["content"] as? String, !content.isEmpty else {
            throw FactoryError.model("接口返回格式不是 OpenAI 兼容的 chat/completions")
        }
        return content
    }

    /// 通用 chat/completions：多轮 messages（content 可为文本或图文数组）、
    /// 可选 tools（函数调用）。返回 choices[0].message 原始字典（含 tool_calls）。
    /// AI 聊天（AIChat）用它做多轮/图片理解/工具调用。
    static func chatRaw(config: Config, messages: [[String: Any]],
                        tools: [[String: Any]]?, temperature: Double) async throws -> [String: Any] {
        let base = config.baseURL.trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + "/chat/completions"), url.scheme == "https" || url.host == "localhost" else {
            throw FactoryError.badInput("接口地址不合法（需 https 的 OpenAI 兼容地址，如 https://api.openai.com/v1）")
        }
        var req = URLRequest(url: url, timeoutInterval: 180)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(config.apiKey.trimmingCharacters(in: .whitespaces))", forHTTPHeaderField: "Authorization")
        var body: [String: Any] = [
            "model": config.model.trimmingCharacters(in: .whitespaces),
            "temperature": temperature,
            "messages": messages,
        ]
        if let tools, !tools.isEmpty {
            body["tools"] = tools
            body["tool_choice"] = "auto"
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw FactoryError.model("接口无响应") }
        guard (200..<300).contains(http.statusCode) else {
            let hint = String(decoding: data.prefix(300), as: UTF8.self)
            throw FactoryError.model("接口返回 HTTP \(http.statusCode)：\(hint)")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any] else {
            throw FactoryError.model("接口返回格式不是 OpenAI 兼容的 chat/completions")
        }
        return message
    }

    static func parseBundle(_ reply: String) throws -> (PluginManifest, String) {
        var text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            text = text.replacingOccurrences(of: "^```[a-zA-Z]*\\n?", with: "", options: .regularExpression)
            if text.hasSuffix("```") { text = String(text.dropLast(3)) }
        }
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}") else {
            throw FactoryError.model("模型没有返回 JSON")
        }
        let json = String(text[start...end])
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let manifestObj = obj["manifest"] else {
            throw FactoryError.model("模型返回的 JSON 解析失败")
        }
        let source: String?
        if let s = obj["source"] as? String { source = s }
        else if let files = obj["files"] as? [String: Any] { source = files.values.compactMap { $0 as? String }.first }
        else { source = nil }
        guard let source, !source.isEmpty else { throw FactoryError.model("模型返回缺少脚本 source") }
        let manifestData = try JSONSerialization.data(withJSONObject: manifestObj)
        return (try PluginManifest.decode(manifestData), source)
    }

    // MARK: - 沙箱锁定与静态扫描

    /// 宿主强制收紧生成插件的权限面，模型说了不算。纯函数，可测。
    static func lock(_ m: PluginManifest, request: Request, host: String) -> PluginManifest {
        var m = m
        let suffix = registrableSuffix(host)
        func sameSite(_ rule: String) -> Bool {
            let d = rule.hasPrefix("*.") ? String(rule.dropFirst(2)) : rule
            return d == suffix || d.hasSuffix("." + suffix)
        }
        var http = m.permissions.http.filter(sameSite)
        if http.isEmpty { http = [host, "*." + suffix] }
        if !http.contains(host) { http.append(host) }
        m.permissions.http = Array(Set(http)).sorted()
        m.permissions.media = (m.permissions.media ?? []).filter(sameSite)
        if m.permissions.media?.isEmpty == true { m.permissions.media = nil }
        m.permissions.cloudflare = false
        m.permissions.storage = false
        m.permissions.login = false
        m.permissions.cookieShare = nil
        m.permissions.proxy = nil
        m.settings = nil
        m.update = nil
        m.integrity = nil
        m.loginUrl = nil
        m.schema = 1
        m.entry = "main.js"
        m.type = request.type
        m.adult = request.adult
        if !request.name.trimmingCharacters(in: .whitespaces).isEmpty { m.name = request.name }
        m.author = .init(name: "AI插件工厂", contact: nil)
        if m.id.range(of: #"^[a-z0-9]+(\.[a-z0-9-]+){2,}$"#, options: .regularExpression) == nil {
            let slug = suffix.replacingOccurrences(of: ".", with: "-")
            m.id = "com.aifactory.\(slug)"
        }
        if PluginManifest.semver(m.version) == nil { m.version = "1.0.0" }
        m.minAppVersion = "1.0.0"
        return m
    }

    static func registrableSuffix(_ host: String) -> String {
        let parts = host.lowercased().split(separator: ".").map(String.init)
        guard parts.count > 2 else { return host.lowercased() }
        // 常见二级后缀粗判（co.uk / com.cn 等），其余取末两段
        let secondLevel: Set<String> = ["co", "com", "net", "org", "gov", "edu", "ac"]
        if parts.count > 3, secondLevel.contains(parts[parts.count - 2]) {
            return parts.suffix(3).joined(separator: ".")
        }
        return parts.suffix(2).joined(separator: ".")
    }

    /// 静态扫描：沙箱本就没有这些能力，提前拦下是为了给模型可修的明确反馈。纯函数，可测。
    static func scan(source: String) throws {
        let banned: [(String, String)] = [
            (#"\beval\s*\("#, "eval"),
            (#"\bFunction\s*\("#, "Function 构造器"),
            (#"^\s*import\s"#, "import"),
            (#"\brequire\s*\("#, "require"),
            (#"\bfetch\s*\("#, "fetch（改用 host.http.get）"),
            (#"XMLHttpRequest"#, "XMLHttpRequest（改用 host.http.get）"),
            (#"\bWebSocket\b"#, "WebSocket"),
            (#"\bprocess\s*\."#, "process"),
        ]
        for (pattern, label) in banned
        where source.range(of: pattern, options: [.regularExpression, .anchorsMatchLines]) != nil {
            throw FactoryError.model("脚本使用了沙箱外能力：\(label)")
        }
        guard source.contains("export default") else {
            throw FactoryError.model("脚本缺少 export default")
        }
    }

    // MARK: - 冒烟测试（真跑，网络只许声明域名）

    private static func smoke(manifest: PluginManifest, source: String) async throws -> [String] {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("ai-factory-smoke-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let inst = try PluginInstance(manifest: manifest, source: source, dir: tmp,
                                      settings: [:], extraDomains: [], learnedUA: nil)
        defer { inst.shutdown() }
        var notes: [String] = []
        var firstID: String?

        if inst.exported.contains("home") {
            let r = try await inst.call("home", [:], timeout: 20)
            let dict = try requireDict(r, "home")
            let items = dict["items"] as? [Any] ?? []
            let cats = dict["categories"] as? [Any] ?? []
            guard !items.isEmpty || !cats.isEmpty else {
                throw FactoryError.model("home() 返回空 categories 且空 items，解析大概率没对上页面结构")
            }
            notes.append("home() ✓ 分类 \(cats.count) / 条目 \(items.count)")
            firstID = (items.first as? [String: Any])?["id"] as? String
            if firstID == nil, let cat = cats.first as? [String: Any], let cid = cat["id"] as? String,
               inst.exported.contains("category") {
                let cr = try await inst.call("category", ["id": cid, "page": 1], timeout: 20)
                let cdict = try requireDict(cr, "category")
                let citems = cdict["items"] as? [Any] ?? []
                guard !citems.isEmpty else { throw FactoryError.model("category(\(cid)) 返回空 items") }
                notes.append("category() ✓ 条目 \(citems.count)")
                firstID = (citems.first as? [String: Any])?["id"] as? String
            }
        }
        if inst.exported.contains("search") {
            let r = try await inst.call("search", ["keyword": "a", "page": 1], timeout: 20)
            let dict = try requireDict(r, "search")
            guard dict["items"] is [Any] else { throw FactoryError.model("search() 没返回 items 数组") }
            notes.append("search() ✓ 条目 \((dict["items"] as? [Any])?.count ?? 0)")
            if firstID == nil { firstID = ((dict["items"] as? [Any])?.first as? [String: Any])?["id"] as? String }
        }
        if let firstID, !firstID.isEmpty, inst.exported.contains("detail") {
            let r = try await inst.call("detail", ["id": firstID], timeout: 20)
            let dict = try requireDict(r, "detail")
            let hasLines = (dict["lines"] as? [Any])?.isEmpty == false
            let hasChapters = (dict["chapters"] as? [Any])?.isEmpty == false
            let hasBlocks = (dict["blocks"] as? [Any])?.isEmpty == false
            let hasItems = (dict["items"] as? [Any])?.isEmpty == false
            guard hasLines || hasChapters || hasBlocks || hasItems else {
                throw FactoryError.model("detail() 没有 lines/chapters/blocks/items，拿不到可播/可读内容")
            }
            notes.append("detail() ✓")
        }
        if notes.isEmpty { throw FactoryError.model("没有可冒烟的入口（home/search 都未实现）") }
        return notes
    }

    private static func requireDict(_ v: Any, _ fn: String) throws -> [String: Any] {
        guard let d = v as? [String: Any] else { throw FactoryError.model("\(fn)() 返回的不是对象") }
        return d
    }
}
