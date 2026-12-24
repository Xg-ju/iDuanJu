import Foundation
import UIKit
import AVFoundation
import Speech

/// AI 聊天：可命名人格 + 长期记忆 + 多会话 + 图片理解 + 工具调用（找剧/记事/观影记录）
/// + 语音说话（系统 TTS）+ 语音输入（系统语音识别）。
/// 与 AI 插件工厂 / AI 全套共用用户自备 key（OpenAI 兼容，只存钥匙串）。
/// 会话与记忆只存本机 ApplicationSupport；图片单独存文件，不进备份。
/// 工具只读（找剧走既有全局搜索、观影记录只读本地），唯一写操作是记一条记忆，
/// 且记忆在设置里可见可删；不执行模型给的任何代码/链接。

// MARK: - 数据模型

struct AIChatMessage: Codable, Identifiable, Equatable {
    enum Role: String, Codable { case user, assistant, toolNote }
    var id = UUID()
    var role: Role
    var text: String
    /// 附图文件名（AIChatImages/ 下），图片理解用；仅 user 消息。
    var imageFile: String? = nil
    /// 工具找剧结果卡（附在 assistant 消息下展示）。
    var searchCards: [AIChatSearchCard]? = nil
    var searchKeyword: String? = nil
    var createdAt = Date()
}

struct AIChatSearchCard: Codable, Equatable, Identifiable {
    var id: String
    var title: String
    var group: String
    var meta: String
}

struct AIChatSession: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String = "新对话"
    var messages: [AIChatMessage] = []
    var updatedAt = Date()
}

/// 人格预设：名字可改，性格决定 system prompt 基调。
enum AIChatPersona: String, CaseIterable, Identifiable {
    case companion = "温柔陪看"
    case roast = "毒舌吐槽"
    case critic = "专业影评"
    case concise = "简洁助手"
    case custom = "自定义"
    var id: String { rawValue }
    var prompt: String {
        switch self {
        case .companion: return "性格温柔体贴，像一起追剧的好朋友，聊天自然口语化，会关心对方的心情和喜好。"
        case .roast: return "性格毒舌但有分寸，吐槽犀利幽默，不人身攻击，梗多但不低俗。"
        case .critic: return "像专业影评人，谈剧情/演技/镜头有条理有依据，不确定的细节明说不编造。"
        case .concise: return "回答简洁直接，先给结论，不绕弯子，不用多余寒暄。"
        case .custom: return ""
        }
    }
}

// MARK: - 店（人格 / 记忆 / 会话 / 发送）

@MainActor
final class AIChatStore: ObservableObject {
    static let shared = AIChatStore()

    // 人格与偏好（UserDefaults）
    @Published var name: String { didSet { d.set(name, forKey: "stv.aiChat.name") } }
    @Published var persona: AIChatPersona { didSet { d.set(persona.rawValue, forKey: "stv.aiChat.persona") } }
    @Published var customPrompt: String { didSet { d.set(customPrompt, forKey: "stv.aiChat.customPrompt") } }
    @Published var avatarSymbol: String { didSet { d.set(avatarSymbol, forKey: "stv.aiChat.avatar") } }
    @Published var temperature: Double { didSet { d.set(temperature, forKey: "stv.aiChat.temperature") } }
    @Published var memoryEnabled: Bool { didSet { d.set(memoryEnabled, forKey: "stv.aiChat.memoryOn") } }
    @Published var autoMemory: Bool { didSet { d.set(autoMemory, forKey: "stv.aiChat.autoMemory") } }
    @Published var toolsEnabled: Bool { didSet { d.set(toolsEnabled, forKey: "stv.aiChat.toolsOn") } }
    @Published var autoSpeak: Bool { didSet { d.set(autoSpeak, forKey: "stv.aiChat.autoSpeak") } }
    @Published var voiceIdentifier: String { didSet { d.set(voiceIdentifier, forKey: "stv.aiChat.voice") } }
    @Published var voiceRate: Double { didSet { d.set(voiceRate, forKey: "stv.aiChat.voiceRate") } }
    @Published var voicePitch: Double { didSet { d.set(voicePitch, forKey: "stv.aiChat.voicePitch") } }

    // 记忆与会话（文件持久化）
    @Published private(set) var memories: [String] = []
    @Published private(set) var sessions: [AIChatSession] = []
    @Published var currentID: UUID?
    @Published private(set) var sending = false
    @Published private(set) var statusText: String?

    private let d = UserDefaults.standard
    private var sendTask: Task<Void, Never>?
    /// 在途轮次的身份：回复/提示/状态只认发起时的会话与轮次，
    /// 中途切换会话不会串话，停止/删除/清空后迟到的结果直接丢弃。
    private var activeTurnID: UUID?
    private var activeSessionID: UUID?

    static let avatarChoices = ["sparkles", "heart.fill", "moon.stars.fill", "star.fill",
                                "cat.fill", "dog.fill", "leaf.fill", "flame.fill",
                                "crown.fill", "wand.and.stars"]
    static let nameLimit = 12
    static let memoryLimit = 60
    static let contextMessages = 30

    private init() {
        name = d.string(forKey: "stv.aiChat.name") ?? "AidenK"
        persona = AIChatPersona(rawValue: d.string(forKey: "stv.aiChat.persona") ?? "") ?? .companion
        customPrompt = d.string(forKey: "stv.aiChat.customPrompt") ?? ""
        avatarSymbol = d.string(forKey: "stv.aiChat.avatar") ?? "sparkles"
        temperature = d.object(forKey: "stv.aiChat.temperature") as? Double ?? 0.7
        memoryEnabled = d.object(forKey: "stv.aiChat.memoryOn") as? Bool ?? true
        autoMemory = d.object(forKey: "stv.aiChat.autoMemory") as? Bool ?? false
        toolsEnabled = d.object(forKey: "stv.aiChat.toolsOn") as? Bool ?? true
        autoSpeak = d.object(forKey: "stv.aiChat.autoSpeak") as? Bool ?? false
        voiceIdentifier = d.string(forKey: "stv.aiChat.voice") ?? ""
        voiceRate = d.object(forKey: "stv.aiChat.voiceRate") as? Double ?? Double(AVSpeechUtteranceDefaultSpeechRate)
        voicePitch = d.object(forKey: "stv.aiChat.voicePitch") as? Double ?? 1.0
        memories = Self.loadJSONArray("ai-chat-memory.json") ?? []
        sessions = Self.loadJSONArray("ai-chat-sessions.json") ?? []
        if sessions.isEmpty { sessions = [AIChatSession()] }
        currentID = sessions.first?.id
    }

    var displayName: String {
        let t = name.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "AidenK" : String(t.prefix(Self.nameLimit))
    }

    var current: AIChatSession? { sessions.first { $0.id == currentID } }

    // MARK: 会话管理

    func newSession() {
        if let cur = current, cur.messages.isEmpty { return }
        let s = AIChatSession()
        sessions.insert(s, at: 0)
        currentID = s.id
        persistSessions()
    }

    func select(_ id: UUID) { currentID = id }

    func renameSession(_ id: UUID, title: String) {
        let t = title.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, let i = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[i].title = String(t.prefix(30))
        persistSessions()
    }

    func deleteSession(_ id: UUID) {
        if activeSessionID == id { invalidateActiveTurn() }
        if let s = sessions.first(where: { $0.id == id }) {
            for m in s.messages { if let f = m.imageFile { Self.deleteImage(f) } }
        }
        sessions.removeAll { $0.id == id }
        if sessions.isEmpty { sessions = [AIChatSession()] }
        if currentID == id { currentID = sessions.first?.id }
        persistSessions()
    }

    func clearCurrent() {
        guard let i = sessions.firstIndex(where: { $0.id == currentID }) else { return }
        if activeSessionID == sessions[i].id { invalidateActiveTurn() }
        for m in sessions[i].messages { if let f = m.imageFile { Self.deleteImage(f) } }
        sessions[i].messages = []
        sessions[i].title = "新对话"
        persistSessions()
    }

    // MARK: 记忆

    func addMemory(_ raw: String) {
        let fact = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fact.isEmpty else { return }
        let clipped = String(fact.prefix(120))
        guard !memories.contains(clipped) else { return }
        memories.append(clipped)
        if memories.count > Self.memoryLimit { memories.removeFirst(memories.count - Self.memoryLimit) }
        persistMemories()
    }

    func deleteMemory(at offsets: IndexSet) {
        memories.remove(atOffsets: offsets)
        persistMemories()
    }

    func clearMemories() {
        memories = []
        persistMemories()
    }

    /// 从当前对话提炼长期记忆（模型只输出事实行，本地去重入库）。
    func extractMemories() {
        guard let cur = current, cur.messages.count >= 2, !sending else { return }
        let config = AIPluginFactory.Config.load()
        let transcript = cur.messages.suffix(20)
            .map { ($0.role == .user ? "用户：" : "\(displayName)：") + $0.text }
            .joined(separator: "\n")
        let sessionID = cur.id
        let turnID = beginTurn(sessionID: sessionID)
        statusText = "提炼记忆中…"
        sendTask = Task {
            defer { finishTurn(turnID) }
            do {
                let reply = try await AIPluginFactory.chat(
                    config: config,
                    system: "从对话中提炼值得长期记住的用户事实（喜好/身份/习惯/明确要求），每行一条、≤30字；没有就只输出「无」。不要编造。",
                    user: transcript)
                guard isActiveTurn(turnID, sessionID: sessionID) else { return }
                var added = 0
                for line in reply.components(separatedBy: "\n") {
                    let fact = line.trimmingCharacters(in: CharacterSet(charactersIn: " -·0123456789.、"))
                    if fact.count >= 4, fact != "无", !memories.contains(fact) {
                        addMemory(fact); added += 1
                    }
                }
                appendNote(added > 0 ? "已记住 \(added) 条，可在设置里查看/删除" : "这段对话没提炼出新记忆", sessionID: sessionID, turnID: turnID)
            } catch {
                appendNote("提炼失败：\(Self.describe(error))", sessionID: sessionID, turnID: turnID)
            }
        }
    }

    // MARK: 发送（多轮 + 图片 + 工具循环）

    func send(text raw: String, image: UIImage?) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || image != nil, !sending,
              let idx = sessions.firstIndex(where: { $0.id == currentID }) else { return }
        var imageFile: String?
        if let image { imageFile = Self.saveImage(image) }
        let userMsg = AIChatMessage(role: .user,
                                    text: text.isEmpty ? "（发了一张图片）" : text,
                                    imageFile: imageFile)
        sessions[idx].messages.append(userMsg)
        if sessions[idx].title == "新对话" {
            sessions[idx].title = String((text.isEmpty ? "图片对话" : text).prefix(18))
        }
        sessions[idx].updatedAt = Date()
        persistSessions()

        // 「记住…」本地直记，不依赖模型是否调工具
        if memoryEnabled, let fact = Self.rememberCommand(text) { addMemory(fact) }

        let sessionID = sessions[idx].id
        let turnID = beginTurn(sessionID: sessionID)
        statusText = "\(displayName) 思考中…"
        sendTask = Task { await self.runTurn(sessionID: sessionID, turnID: turnID) }
    }

    func stopSending() { invalidateActiveTurn() }

    private func beginTurn(sessionID: UUID) -> UUID {
        let turnID = UUID()
        activeTurnID = turnID
        activeSessionID = sessionID
        sending = true
        return turnID
    }

    private func finishTurn(_ turnID: UUID) {
        guard activeTurnID == turnID else { return }
        activeTurnID = nil
        activeSessionID = nil
        sending = false
        statusText = nil
    }

    private func invalidateActiveTurn() {
        sendTask?.cancel()
        sendTask = nil
        activeTurnID = nil
        activeSessionID = nil
        sending = false
        statusText = nil
    }

    private func isActiveTurn(_ turnID: UUID, sessionID: UUID) -> Bool {
        activeTurnID == turnID && activeSessionID == sessionID
            && sessions.contains { $0.id == sessionID }
    }

    /// 重新生成最后一条回复：删掉尾部 assistant/toolNote 后重跑。
    func regenerate() {
        guard !sending, let idx = sessions.firstIndex(where: { $0.id == currentID }) else { return }
        while let last = sessions[idx].messages.last, last.role != .user {
            sessions[idx].messages.removeLast()
        }
        guard sessions[idx].messages.last?.role == .user else { return }
        persistSessions()
        let sessionID = sessions[idx].id
        let turnID = beginTurn(sessionID: sessionID)
        statusText = "\(displayName) 思考中…"
        sendTask = Task { await self.runTurn(sessionID: sessionID, turnID: turnID) }
    }

    private func runTurn(sessionID: UUID, turnID: UUID) async {
        defer { finishTurn(turnID) }
        let config = AIPluginFactory.Config.load()
        guard !config.apiKey.trimmingCharacters(in: .whitespaces).isEmpty,
              !config.model.trimmingCharacters(in: .whitespaces).isEmpty else {
            appendNote("先在下方设置里填你自己的 API key 和模型名（与 AI 全套共用，只存本机钥匙串）", sessionID: sessionID, turnID: turnID)
            return
        }
        var wire = wireMessages(sessionID: sessionID)
        var cards: [AIChatSearchCard] = []
        var keyword: String?
        var tools = toolsEnabled ? Self.toolDefinitions : nil
        do {
            for _ in 0..<4 {
                if Task.isCancelled { return }
                let message: [String: Any]
                do {
                    message = try await AIPluginFactory.chatRaw(
                        config: config, messages: wire, tools: tools,
                        temperature: min(max(temperature, 0), 1.5))
                } catch {
                    // 接口/模型不支持 tools 时降级为纯聊天，不让整轮失败
                    guard tools != nil else { throw error }
                    tools = nil
                    appendNote("当前模型不支持工具调用，已切换为纯聊天", sessionID: sessionID, turnID: turnID)
                    continue
                }
                let calls = message["tool_calls"] as? [[String: Any]] ?? []
                if calls.isEmpty {
                    let reply = (message["content"] as? String ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    appendAssistant(reply.isEmpty ? "（模型没有返回内容，换个模型试试）" : reply,
                                    cards: cards, keyword: keyword, sessionID: sessionID, turnID: turnID)
                    if autoMemory, memoryEnabled, isActiveTurn(turnID, sessionID: sessionID) {
                        extractMemoriesQuietly(config: config, sessionID: sessionID)
                    }
                    return
                }
                wire.append(message)
                for call in calls {
                    let fn = call["function"] as? [String: Any] ?? [:]
                    let fname = fn["name"] as? String ?? ""
                    let args = Self.parseArgs(fn["arguments"] as? String ?? "{}")
                    if isActiveTurn(turnID, sessionID: sessionID) {
                        statusText = Self.toolStatus(fname, args: args)
                    }
                    let result = await runTool(fname, args: args, cards: &cards, keyword: &keyword)
                    guard isActiveTurn(turnID, sessionID: sessionID) else { return }
                    wire.append(["role": "tool",
                                 "tool_call_id": call["id"] as? String ?? fname,
                                 "content": result])
                }
                if isActiveTurn(turnID, sessionID: sessionID) {
                    statusText = "\(displayName) 思考中…"
                }
            }
            appendAssistant("工具调用轮次用完了，换个问法试试。", cards: cards, keyword: keyword,
                            sessionID: sessionID, turnID: turnID)
        } catch {
            if !Task.isCancelled {
                appendNote("出错了：\(Self.describe(error))", sessionID: sessionID, turnID: turnID)
            }
        }
    }

    private func extractMemoriesQuietly(config: AIPluginFactory.Config, sessionID: UUID) {
        guard let cur = sessions.first(where: { $0.id == sessionID }) else { return }
        let transcript = cur.messages.suffix(6)
            .map { ($0.role == .user ? "用户：" : "\(displayName)：") + $0.text }
            .joined(separator: "\n")
        Task {
            guard self.sessions.contains(where: { $0.id == sessionID }),
                  let reply = try? await AIPluginFactory.chat(
                config: config,
                system: "从对话中提炼值得长期记住的用户事实（喜好/身份/习惯），每行一条≤30字；没有就只输出「无」。不要编造。",
                user: transcript) else { return }
            guard self.sessions.contains(where: { $0.id == sessionID }) else { return }
            for line in reply.components(separatedBy: "\n") {
                let fact = line.trimmingCharacters(in: CharacterSet(charactersIn: " -·0123456789.、"))
                if fact.count >= 4, fact != "无" { addMemory(fact) }
            }
        }
    }

    // MARK: 工具

    static let toolDefinitions: [[String: Any]] = [
        ["type": "function", "function": [
            "name": "search_drama",
            "description": "在 App 内全局搜索短剧/影视/抖音/小说/音乐/直播。用户想找剧、问哪里能看、要推荐具体作品时调用。",
            "parameters": ["type": "object",
                           "properties": ["keyword": ["type": "string", "description": "搜索关键词，如剧名或类型"]],
                           "required": ["keyword"]],
        ]],
        ["type": "function", "function": [
            "name": "remember_fact",
            "description": "把一条关于用户的长期事实存入记忆（喜好/身份/习惯）。",
            "parameters": ["type": "object",
                           "properties": ["fact": ["type": "string", "description": "一句话事实，≤30字"]],
                           "required": ["fact"]],
        ]],
        ["type": "function", "function": [
            "name": "watch_history",
            "description": "读取用户最近的观影记录与收藏，用于个性化推荐。",
            "parameters": ["type": "object", "properties": [String: Any]()],
        ]],
        ["type": "function", "function": [
            "name": "current_time",
            "description": "获取当前日期时间。",
            "parameters": ["type": "object", "properties": [String: Any]()],
        ]],
    ]

    private static func toolStatus(_ name: String, args: [String: Any]) -> String {
        switch name {
        case "search_drama": return "正在找剧：\(args["keyword"] as? String ?? "")…"
        case "remember_fact": return "记下了…"
        case "watch_history": return "翻观影记录…"
        default: return "处理中…"
        }
    }

    private func runTool(_ name: String, args: [String: Any],
                         cards: inout [AIChatSearchCard], keyword: inout String?) async -> String {
        switch name {
        case "search_drama":
            let kw = (args["keyword"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard !kw.isEmpty else { return "关键词为空" }
            let model = GlobalSearchModel()
            model.search(kw)
            // 全局搜索是渐进式聚合；等全部路返回或超时 25 秒，取已有结果
            let deadline = Date().addingTimeInterval(25)
            while model.searching, Date() < deadline {
                try? await Task.sleep(nanoseconds: 300_000_000)
                if Task.isCancelled { break }
            }
            model.cancel()
            var lines: [String] = []
            for group in GlobalSearchGroup.allCases {
                for item in (model.items[group] ?? []).prefix(4) {
                    let meta = [item.meta, item.subtitle].filter { !$0.isEmpty }.joined(separator: " · ")
                    cards.append(AIChatSearchCard(id: item.id, title: item.title,
                                                  group: group.title, meta: meta))
                    lines.append("[\(group.title)] \(item.title)\(meta.isEmpty ? "" : "（\(meta)）")")
                }
            }
            keyword = kw
            if lines.isEmpty {
                return "站内没搜到「\(kw)」的结果（可能片源未装或内核未连接）。如实告诉用户，不要编造剧名。"
            }
            return "站内搜索「\(kw)」结果（只推荐这些真实存在的，不要编造）：\n" + lines.prefix(16).joined(separator: "\n")
        case "remember_fact":
            guard memoryEnabled else { return "用户已关闭记忆，未保存" }
            let fact = args["fact"] as? String ?? ""
            addMemory(fact)
            return "已记住：\(fact)"
        case "watch_history":
            let recent = LibraryStore.shared.continueWatching.prefix(10)
                .map { "\($0.series.title)（\($0.resumeLabel)）" }
            let favs = LibraryStore.shared.favorites.prefix(10).map { $0.title }
            if recent.isEmpty, favs.isEmpty { return "用户暂无观影记录与收藏" }
            return "最近观看：\(recent.joined(separator: "、"))\n收藏：\(favs.joined(separator: "、"))"
        case "current_time":
            let f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            f.dateFormat = "yyyy年M月d日 EEEE HH:mm"
            return f.string(from: Date())
        default:
            return "未知工具 \(name)"
        }
    }

    // MARK: 组装请求

    func systemPrompt() -> String {
        var parts = ["你叫「\(displayName)」，是这个追剧 App 里的 AI 伙伴。用简体中文聊天。"]
        let p = persona == .custom ? customPrompt : persona.prompt
        if !p.trimmingCharacters(in: .whitespaces).isEmpty { parts.append(p) }
        if persona != .custom, !customPrompt.trimmingCharacters(in: .whitespaces).isEmpty {
            parts.append("补充设定：" + customPrompt)
        }
        if memoryEnabled, !memories.isEmpty {
            parts.append("你记得关于用户的事（自然地用，不要逐条复述）：\n"
                         + memories.suffix(30).map { "- \($0)" }.joined(separator: "\n"))
        }
        if toolsEnabled {
            parts.append("找剧/推荐具体作品时先用 search_drama 查站内真实结果再回答，不要编造剧名；用户透露喜好时用 remember_fact 记住。")
        }
        parts.append("回复适合朗读：少用表格和复杂符号，段落简短。")
        return parts.joined(separator: "\n")
    }

    private func wireMessages(sessionID: UUID) -> [[String: Any]] {
        var wire: [[String: Any]] = [["role": "system", "content": systemPrompt()]]
        guard let cur = sessions.first(where: { $0.id == sessionID }) else { return wire }
        for m in cur.messages.suffix(Self.contextMessages) {
            switch m.role {
            case .user:
                if let file = m.imageFile, let dataURL = Self.imageDataURL(file) {
                    wire.append(["role": "user", "content": [
                        ["type": "text", "text": m.text],
                        ["type": "image_url", "image_url": ["url": dataURL]],
                    ]])
                } else {
                    wire.append(["role": "user", "content": m.text])
                }
            case .assistant:
                wire.append(["role": "assistant", "content": m.text])
            case .toolNote:
                break
            }
        }
        return wire
    }

    private func appendAssistant(_ text: String, cards: [AIChatSearchCard], keyword: String?,
                                 sessionID: UUID, turnID: UUID) {
        guard isActiveTurn(turnID, sessionID: sessionID),
              let idx = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        sessions[idx].messages.append(AIChatMessage(
            role: .assistant, text: text,
            searchCards: cards.isEmpty ? nil : Array(cards.prefix(12)),
            searchKeyword: keyword))
        sessions[idx].updatedAt = Date()
        moveSessionToTop(idx)
        persistSessions()
        // 用户已切到别的会话时不突然朗读旧会话的回复。
        if autoSpeak, currentID == sessionID { AIChatSpeaker.shared.speak(text, store: self) }
    }

    private func appendNote(_ text: String, sessionID: UUID, turnID: UUID) {
        guard isActiveTurn(turnID, sessionID: sessionID),
              let idx = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        sessions[idx].messages.append(AIChatMessage(role: .toolNote, text: text))
        persistSessions()
    }

    private func moveSessionToTop(_ idx: Int) {
        guard idx > 0 else { return }
        let s = sessions.remove(at: idx)
        sessions.insert(s, at: 0)
    }

    // MARK: 纯函数（可测）

    /// 「记住…/记一下…」本地直记，返回要记的事实。
    static func rememberCommand(_ text: String) -> String? {
        for prefix in ["请记住", "记住", "记一下", "帮我记"] {
            if text.hasPrefix(prefix) {
                let rest = text.dropFirst(prefix.count)
                    .trimmingCharacters(in: CharacterSet(charactersIn: " ：:，,"))
                return rest.isEmpty ? nil : String(rest.prefix(120))
            }
        }
        return nil
    }

    static func parseArgs(_ json: String) -> [String: Any] {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    // MARK: 持久化

    private static var dir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("AIChat", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func loadJSON<T: Decodable>(_ name: String) -> T? {
        SafeStoreCodec.decode(T.self, from: try? Data(contentsOf: dir.appendingPathComponent(name)), label: "aichat.\(name)")
    }

    private static func loadJSONArray<Element: Decodable>(_ name: String) -> [Element]? {
        SafeStoreCodec.decodeArray(Element.self, from: try? Data(contentsOf: dir.appendingPathComponent(name)), label: "aichat.\(name)")
    }

    private func persistSessions() {
        // 会话数与单会话消息数封顶，防无限膨胀
        if sessions.count > 50 { sessions = Array(sessions.prefix(50)) }
        for i in sessions.indices where sessions[i].messages.count > 300 {
            sessions[i].messages = Array(sessions[i].messages.suffix(300))
        }
        if let data = try? JSONEncoder().encode(sessions) {
            try? data.write(to: Self.dir.appendingPathComponent("ai-chat-sessions.json"), options: .atomic)
        }
    }

    private func persistMemories() {
        if let data = try? JSONEncoder().encode(memories) {
            try? data.write(to: Self.dir.appendingPathComponent("ai-chat-memory.json"), options: .atomic)
        }
    }

    // MARK: 图片文件

    private static var imageDir: URL {
        let dir = dir.appendingPathComponent("Images", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 压到最长边 1024 的 JPEG 存文件，返回文件名。
    static func saveImage(_ image: UIImage) -> String? {
        let maxSide: CGFloat = 1024
        let size = image.size
        let scale = min(1, maxSide / max(size.width, size.height))
        let target = CGSize(width: max(1, size.width * scale), height: max(1, size.height * scale))
        let renderer = UIGraphicsImageRenderer(size: target)
        let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
        guard let data = resized.jpegData(compressionQuality: 0.8) else { return nil }
        let name = UUID().uuidString + ".jpg"
        do {
            try data.write(to: imageDir.appendingPathComponent(name), options: .atomic)
            return name
        } catch { return nil }
    }

    static func loadImage(_ file: String) -> UIImage? {
        UIImage(contentsOfFile: imageDir.appendingPathComponent(file).path)
    }

    private static func imageDataURL(_ file: String) -> String? {
        guard let data = try? Data(contentsOf: imageDir.appendingPathComponent(file)) else { return nil }
        return "data:image/jpeg;base64," + data.base64EncodedString()
    }

    private static func deleteImage(_ file: String) {
        try? FileManager.default.removeItem(at: imageDir.appendingPathComponent(file))
    }
}

// MARK: - 语音说话（TTS）

@MainActor
final class AIChatSpeaker: NSObject, ObservableObject {
    static let shared = AIChatSpeaker()
    @Published private(set) var speakingID: UUID?
    private let synth = AVSpeechSynthesizer()

    override init() {
        super.init()
        synth.delegate = self
    }

    var isSpeaking: Bool { synth.isSpeaking }

    /// 中文音色列表（系统已下载的），设置页选。
    static var chineseVoices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("zh") }
            .sorted { $0.name < $1.name }
    }

    func speak(_ text: String, store: AIChatStore, messageID: UUID? = nil) {
        let clean = Self.speakable(text)
        guard !clean.isEmpty else { return }
        stop()
        // 播放类会话：静音开关下也能出声（与视频播放一致）
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio,
                                                         options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        for chunk in Self.chunks(clean) {
            let u = AVSpeechUtterance(string: chunk)
            if !store.voiceIdentifier.isEmpty,
               let v = AVSpeechSynthesisVoice(identifier: store.voiceIdentifier) {
                u.voice = v
            } else {
                u.voice = AVSpeechSynthesisVoice(language: "zh-CN")
            }
            u.rate = Float(min(max(store.voiceRate, 0.3), 0.65))
            u.pitchMultiplier = Float(min(max(store.voicePitch, 0.5), 1.8))
            synth.speak(u)
        }
        speakingID = messageID
    }

    func stop() {
        if synth.isSpeaking || synth.isPaused {
            synth.stopSpeaking(at: .immediate)
        }
        speakingID = nil
    }

    /// 去 Markdown 符号/链接/代码块，留可朗读文本。纯函数，可测。
    static func speakable(_ text: String) -> String {
        var s = text
        s = s.replacingOccurrences(of: "```[\\s\\S]*?```", with: "（代码略）", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\[([^\\]]+)\\]\\([^)]+\\)", with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "[#>*_`~|]", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n{2,}", with: "。", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n", with: "，", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 按句切分，长回复逐句排队念，中途可停。
    static func chunks(_ text: String, limit: Int = 120) -> [String] {
        var out: [String] = []
        var current = ""
        for ch in text {
            current.append(ch)
            if "。！？；.!?;".contains(ch), current.count >= 20 {
                out.append(current); current = ""
            } else if current.count >= limit {
                out.append(current); current = ""
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }
}

extension AIChatSpeaker: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if !synthesizer.isSpeaking { speakingID = nil }
        }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in speakingID = nil }
    }
}

// MARK: - 语音输入（系统语音识别）

@MainActor
final class AIChatDictation: ObservableObject {
    @Published private(set) var listening = false
    @Published var transcript = ""
    @Published private(set) var errorText: String?

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    func toggle() {
        listening ? stop() : start()
    }

    func start() {
        errorText = nil
        guard let recognizer, recognizer.isAvailable else {
            errorText = "当前设备语音识别不可用"
            return
        }
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            Task { @MainActor in
                guard let self else { return }
                guard status == .authorized else {
                    self.errorText = "没给语音识别权限，去系统设置里打开"
                    return
                }
                AVAudioSession.sharedInstance().requestRecordPermission { granted in
                    Task { @MainActor in
                        guard granted else {
                            self.errorText = "没给麦克风权限，去系统设置里打开"
                            return
                        }
                        self.begin(recognizer)
                    }
                }
            }
        }
    }

    private func begin(_ recognizer: SFSpeechRecognizer) {
        stop()
        transcript = ""
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            errorText = "麦克风启动失败：\(error.localizedDescription)"
            return
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = true
        }
        request = req
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            req.append(buffer)
        }
        engine.prepare()
        do { try engine.start() } catch {
            errorText = "麦克风启动失败：\(error.localizedDescription)"
            return
        }
        listening = true
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                if let result {
                    self.transcript = result.bestTranscription.formattedString
                    if result.isFinal { self.stop() }
                }
                if let error, self.listening {
                    // 识别到静默超时等常见错误：保留已转文字，只停录音
                    _ = error
                    self.stop()
                }
            }
        }
    }

    func stop() {
        if engine.isRunning {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        if listening {
            listening = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}
