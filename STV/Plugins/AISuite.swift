import Foundation
import UIKit

/// AI 全套：与插件工厂 / 头像框共用用户自备 key（OpenAI 兼容接口，只存钥匙串）。
/// 覆盖：背景生成、徽章设计、主题配色、弹幕陪看、找剧推荐、剧情总结、字幕翻译、封面修复。
/// 所有产出先预览、用户点「应用」才落到对应 store；模型输出一律经本地校验/钳制。
enum AISuite {

    typealias Config = AIPluginFactory.Config
    typealias FactoryError = AIPluginFactory.FactoryError

    private static func requireKey(_ config: Config) throws {
        guard !config.apiKey.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw FactoryError.badInput("先填你自己的 API key（与 AI 插件工厂共用，只存本机钥匙串）")
        }
        guard !config.model.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw FactoryError.badInput("先填文本模型名，如 gpt-4o-mini / deepseek-chat")
        }
    }

    private static func chatJSON(_ config: Config, system: String, user: String) async throws -> [String: Any] {
        try requireKey(config)
        let reply = try await AIPluginFactory.chat(config: config, system: system, user: user)
        var text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            text = text.replacingOccurrences(of: "^```[a-zA-Z]*\\n?", with: "", options: .regularExpression)
            if text.hasSuffix("```") { text = String(text.dropLast(3)) }
        }
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"),
              let data = String(text[start...end]).data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FactoryError.model("模型没有返回合法 JSON，换个模型或重试")
        }
        return obj
    }

    // MARK: - 背景生成（竖版壁纸，应用走 AppBackgroundStore）

    static func generateBackground(config: Config, style: String) async throws -> UIImage {
        try requireKey(config)
        let prompt = """
        Phone wallpaper, portrait composition, \(style.isEmpty ? "dreamy sakura night sky" : style). \
        No text, no watermark, soft depth, suitable as app background behind translucent cards, \
        keep the center calm and not too bright.
        """
        let data = try await AIAvatarFrame.requestImage(config: config, prompt: prompt,
                                                        size: "1024x1536", transparent: false)
        guard let image = UIImage(data: data) else { throw FactoryError.model("生成的背景图读不出来") }
        return image
    }

    // MARK: - 徽章设计（落到会员状态 pill：文案/图标/颜色）

    struct BadgeDesign {
        var text: String
        var icon: MemberBadgeIcon
        var color: MemberBadgeColor
        var reason: String
    }

    static func designBadge(config: Config, style: String) async throws -> BadgeDesign {
        let obj = try await chatJSON(config,
            system: """
            你是徽章设计师。只输出 JSON：{"text":"≤6字文案","icon":"crown|star|diamond|sparkles|heart|bolt|moon|flame",\
            "color":"gold|pink|purple|blue|mint|red|silver|ink","reason":"一句话理由"}
            """,
            user: "风格：\(style.isEmpty ? "高级感会员" : style)")
        let text = String(((obj["text"] as? String) ?? "SVIP").prefix(LocalProfileStore.memberTextLimit))
        return BadgeDesign(
            text: text.isEmpty ? "SVIP" : text,
            icon: MemberBadgeIcon(rawValue: obj["icon"] as? String ?? "") ?? .crown,
            color: MemberBadgeColor(rawValue: obj["color"] as? String ?? "") ?? .gold,
            reason: obj["reason"] as? String ?? "")
    }

    // MARK: - 主题配色（高亮色 + 深浅色 + 手绘金）

    struct ThemeDesign {
        var name: String
        var accentHex: String
        var appearance: AppAppearanceMode
        var doodleGold: Bool
        var reason: String
    }

    static func designTheme(config: Config, mood: String) async throws -> ThemeDesign {
        let obj = try await chatJSON(config,
            system: """
            你是 App 主题配色师。只输出 JSON：{"name":"主题名","accentHex":"#RRGGBB",\
            "appearance":"system|light|dark","doodleGold":true/false,"reason":"一句话理由"}。\
            accentHex 要在深色底上清晰可读、饱和度适中。
            """,
            user: "想要的氛围：\(mood.isEmpty ? "樱花粉夜晚" : mood)")
        guard let hex = obj["accentHex"] as? String,
              hex.range(of: #"^#[0-9A-Fa-f]{6}$"#, options: .regularExpression) != nil else {
            throw FactoryError.model("模型给的高亮色不合法")
        }
        return ThemeDesign(
            name: obj["name"] as? String ?? "AI 主题",
            accentHex: hex.uppercased(),
            appearance: AppAppearanceMode(rawValue: obj["appearance"] as? String ?? "") ?? .dark,
            doodleGold: obj["doodleGold"] as? Bool ?? false,
            reason: obj["reason"] as? String ?? "")
    }

    // MARK: - 弹幕陪看（按集生成陪看弹幕，本地预览/复制）

    struct DanmakuLine: Identifiable {
        var id = UUID()
        var time: Int
        var text: String
    }

    static func companionDanmaku(config: Config, title: String, episode: String,
                                 minutes: Int) async throws -> [DanmakuLine] {
        let span = max(1, min(minutes, 180)) * 60
        let obj = try await chatJSON(config,
            system: """
            你是陪看弹幕生成器。只输出 JSON：{"lines":[{"time":秒数,"text":"弹幕"}]}，共 30 条，\
            time 在 0..\(span) 内递增分布，口语化、有梗、不剧透关键反转、不带脏话，每条 ≤20 字。
            """,
            user: "剧名：\(title)；集数：\(episode.isEmpty ? "第1集" : episode)；时长约 \(minutes) 分钟")
        let raw = obj["lines"] as? [[String: Any]] ?? []
        let lines = raw.compactMap { d -> DanmakuLine? in
            guard let text = d["text"] as? String, !text.isEmpty else { return nil }
            let t = (d["time"] as? NSNumber)?.intValue ?? 0
            return DanmakuLine(time: min(max(t, 0), span), text: String(text.prefix(30)))
        }.sorted { $0.time < $1.time }
        guard !lines.isEmpty else { throw FactoryError.model("模型没生成弹幕，换个剧名试试") }
        return lines
    }

    // MARK: - 找剧推荐

    struct Recommendation: Identifiable {
        var id = UUID()
        var title: String
        var reason: String
        var keyword: String
    }

    static func recommend(config: Config, taste: String) async throws -> [Recommendation] {
        let obj = try await chatJSON(config,
            system: """
            你是找剧推荐官。只输出 JSON：{"items":[{"title":"剧名","reason":"为什么适合","keyword":"站内搜索词"}]}，\
            共 8 部，短剧/电视剧/电影皆可，不编造不存在的剧名，不确定就给经典口碑作。
            """,
            user: "口味：\(taste.isEmpty ? "甜宠逆袭，节奏快" : taste)")
        let raw = obj["items"] as? [[String: Any]] ?? []
        let items = raw.compactMap { d -> Recommendation? in
            guard let title = d["title"] as? String, !title.isEmpty else { return nil }
            return Recommendation(title: title,
                                  reason: d["reason"] as? String ?? "",
                                  keyword: (d["keyword"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? title)
        }
        guard !items.isEmpty else { throw FactoryError.model("模型没给出推荐，换个描述试试") }
        return items
    }

    // MARK: - 剧情总结

    static func summarize(config: Config, title: String, synopsis: String) async throws -> String {
        try requireKey(config)
        let source = synopsis.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await AIPluginFactory.chat(
            config: config,
            system: "你是剧情总结助手。用简体中文输出：先一句话钩子，再分段讲清主线与看点，最后标注适合人群。不确定的细节不要编，注明「以正片为准」。",
            user: "剧名：\(title)\n\(source.isEmpty ? "（无简介，请按你对这部剧的了解总结，不确定就明说）" : "简介/剧情文本：\n" + String(source.prefix(8000)))")
    }

    // MARK: - 字幕翻译（SRT 时间轴本地保留，只译文本行）

    /// 解析 SRT：返回 (序号/时间轴行, 文本行) 结构，翻译后原样拼回，时间轴绝不经模型手。
    static func parseSRT(_ text: String) -> [(head: String, body: [String])] {
        var blocks: [(String, [String])] = []
        for chunk in text.components(separatedBy: "\n\n") {
            let lines = chunk.components(separatedBy: "\n").filter { !$0.isEmpty }
            guard lines.count >= 2 else { continue }
            if lines[0].allSatisfy(\.isNumber), lines[1].contains("-->") {
                blocks.append((lines[0] + "\n" + lines[1], Array(lines.dropFirst(2))))
            } else if lines[0].contains("-->") {
                blocks.append((lines[0], Array(lines.dropFirst())))
            }
        }
        return blocks
    }

    static func translateSubtitles(config: Config, srt: String, target: String) async throws -> String {
        try requireKey(config)
        let blocks = parseSRT(srt)
        guard !blocks.isEmpty else {
            // 不是 SRT 就整段翻译
            return try await AIPluginFactory.chat(
                config: config,
                system: "把用户文本翻译成\(target)，只输出译文。",
                user: String(srt.prefix(12000)))
        }
        guard blocks.count <= 200 else {
            throw FactoryError.badInput("一次最多翻 200 条字幕，分段粘贴吧（当前 \(blocks.count) 条）")
        }
        let numbered = blocks.enumerated()
            .map { "\($0.offset + 1). \($0.element.body.joined(separator: " "))" }
            .joined(separator: "\n")
        let reply = try await AIPluginFactory.chat(
            config: config,
            system: "把每行字幕翻译成\(target)，保持行号与行数完全一致，只输出译文行，格式「行号. 译文」。",
            user: numbered)
        var translated: [Int: String] = [:]
        for line in reply.components(separatedBy: "\n") {
            let parts = line.split(separator: ".", maxSplits: 1)
            guard parts.count == 2, let n = Int(parts[0].trimmingCharacters(in: .whitespaces)) else { continue }
            translated[n] = parts[1].trimmingCharacters(in: .whitespaces)
        }
        return blocks.enumerated().map { idx, block in
            block.head + "\n" + (translated[idx + 1] ?? block.body.joined(separator: " "))
        }.joined(separator: "\n\n")
    }

    // MARK: - 封面修复（AI 重绘竖版海报，可保存/分享）

    static func repairCover(config: Config, title: String, style: String) async throws -> UIImage {
        try requireKey(config)
        let prompt = """
        Vertical movie poster artwork for "\(title)", \(style.isEmpty ? "cinematic, high detail" : style). \
        Portrait 2:3 composition, main subject centered, no text, no letters, no watermark, \
        clean edges suitable as a streaming app cover.
        """
        let data = try await AIAvatarFrame.requestImage(config: config, prompt: prompt,
                                                        size: "1024x1536", transparent: false)
        guard let image = UIImage(data: data) else { throw FactoryError.model("生成的封面读不出来") }
        return image
    }
}
