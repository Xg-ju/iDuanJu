import SwiftUI

/// 平台目录的动态部分：内核模式 / 市场插件 → 发现页平台条目。
///
/// 内核的分组（`group`）是品牌向的（short_video / vod_drama / …），
/// 发现页按消费形态分组（视频 / 直播 / 阅读 / 图文 / 听），映射在这里收口：
/// 先看 capabilities（reader / audio / comic 决定骨架），再看 group，
/// 最后看 layout（waterfall / timeline 是图文流）。
extension DiscoverPlatform {
    /// 内核 group + capabilities + layout → 形态分组与内容 kind。
    static func formAndKind(group: String?, capabilities: [String]?,
                            layout: String?, isVertical: Bool?) -> (DiscoverForm, DiscoverKind) {
        let caps = Set((capabilities ?? []).map { $0.lowercased() })
        if caps.contains("reader") || caps.contains("comic") { return (.read, .book) }
        if caps.contains("audio") { return (.audio, .audio) }
        switch (group ?? "").lowercased() {
        case "live_hub":
            return (.live, .live)
        case "read_listen":
            // 没声明 reader/audio 的 read_listen 插件（知乎这类）按图文流打开。
            return (.note, .note)
        case "video_community":
            if layout == "waterfall" || layout == "timeline" { return (.note, .note) }
            return (.video, .video)
        default:
            // short_video / hongguo / vod_drama 与未知分组都走视频骨架。
            return (.video, .video)
        }
    }

    /// 已装插件模式 → 平台条目。来源用 `core.<mode>`，详情/播放/阅读
    /// 全部复用通用管线（`CoreModeProvider`）。
    static func dynamic(from info: CoreModeInfo) -> DiscoverPlatform {
        let (form, kind) = formAndKind(group: info.group, capabilities: info.capabilities,
                                       layout: info.layout, isVertical: info.isVertical)
        let name = [info.label, info.name].compactMap { $0 }
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? info.id
        return DiscoverPlatform(
            id: info.id,
            name: name,
            subtitle: form.title + " · 插件",
            detail: "插件市场安装的\(name)",
            symbol: kind.symbol,
            tint: Color(accentHex: info.accentColor) ?? STVTheme.accent,
            source: .coreMode(info.id),
            mode: info.id,
            kind: kind,
            form: form,
            loginURL: nil,
            cookieHost: nil,
            requiresProxy: info.needsProxy ?? false,
            pluginBacked: true,
            isVertical: info.isVertical ?? false,
            accentHex: info.accentColor
        )
    }

    /// 市场里未装的官方插件 → 占位条目（切换 sheet 里显示「需安装插件」，
    /// 点按引导安装；装好后由模式表生成正式条目）。
    static func placeholder(from plugin: CoreMarketPlugin) -> DiscoverPlatform {
        let (form, kind) = formAndKind(group: plugin.group, capabilities: plugin.capabilities,
                                       layout: nil, isVertical: nil)
        return DiscoverPlatform(
            id: plugin.id,
            name: plugin.displayName,
            subtitle: (plugin.description ?? "").isEmpty ? form.title + " · 插件" : (plugin.description ?? ""),
            detail: plugin.description ?? "",
            symbol: kind.symbol,
            tint: Color(accentHex: plugin.accentColor) ?? STVTheme.accent,
            source: .coreMode(plugin.id),
            mode: plugin.id,
            kind: kind,
            form: form,
            loginURL: nil,
            cookieHost: nil,
            pluginBacked: true,
            accentHex: plugin.accentColor
        )
    }

    /// 模式表刷新后重建动态目录：静态目录之外的模式全部成为入口。
    static func adoptDynamicModes(_ modes: [CoreModeInfo]) {
        let known = Set(all.map(\.mode))
        dynamic = modes.filter { !known.contains($0.id) }.map { dynamic(from: $0) }
        saveDynamicCache()
    }

    // MARK: 动态目录持久化（冷启动时上次平台 / 历史条目先有形态可路由）

    private static let dynamicCacheKey = "discover.dynamicPlatforms"

    private struct DynamicRecord: Codable {
        var id: String
        var name: String
        var subtitle: String
        var symbol: String
        var mode: String
        var kind: String
        var form: String
        var isVertical: Bool
        var accentHex: String?
    }

    static func loadDynamicCache() -> [DiscoverPlatform] {
        guard let data = UserDefaults.standard.data(forKey: dynamicCacheKey),
              let records = try? JSONDecoder().decode([DynamicRecord].self, from: data)
        else { return [] }
        return records.map { record in
            DiscoverPlatform(
                id: record.id,
                name: record.name,
                subtitle: record.subtitle,
                detail: "",
                symbol: record.symbol,
                tint: Color(accentHex: record.accentHex) ?? STVTheme.accent,
                source: .coreMode(record.mode),
                mode: record.mode,
                kind: DiscoverKind(rawValue: record.kind) ?? .video,
                form: DiscoverForm(rawValue: record.form) ?? .video,
                loginURL: nil,
                cookieHost: nil,
                pluginBacked: true,
                isVertical: record.isVertical,
                accentHex: record.accentHex
            )
        }
    }

    private static func saveDynamicCache() {
        let records = dynamic.map {
            DynamicRecord(id: $0.id, name: $0.name, subtitle: $0.subtitle, symbol: $0.symbol,
                          mode: $0.mode, kind: $0.kind.rawValue, form: $0.form.rawValue,
                          isVertical: $0.isVertical, accentHex: $0.accentHex)
        }
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: dynamicCacheKey)
        }
    }
}

/// 最近用过的平台（切换 sheet「常用」置顶，最多记 5 个、展示 3 个）。
enum PlatformRecents {
    private static let key = "discover.recentPlatforms"

    static var ids: [String] {
        UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    static func note(_ id: String) {
        var list = ids.filter { $0 != id }
        list.insert(id, at: 0)
        UserDefaults.standard.set(Array(list.prefix(5)), forKey: key)
    }

    /// 常用平台条目：最近用过的在前，不足 3 个时用静态目录的头部补齐
    /// （首次打开也有抖音 / 红果 / B站可点）。
    static func platforms(limit: Int = 3) -> [DiscoverPlatform] {
        var seen = Set<String>()
        var out: [DiscoverPlatform] = []
        for id in ids + DiscoverPlatform.all.map(\.id) {
            guard seen.insert(id).inserted, let platform = DiscoverPlatform.find(id) else { continue }
            out.append(platform)
            if out.count >= limit { break }
        }
        return out
    }
}

extension Color {
    /// `#RRGGBB` / `#AARRGGBB` → Color；解析不了返回 nil，调用方给兜底色。
    init?(accentHex hex: String?) {
        guard var raw = hex?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        if raw.hasPrefix("#") { raw.removeFirst() }
        guard let value = UInt64(raw, radix: 16) else { return nil }
        switch raw.count {
        case 6:
            self.init(red: Double((value >> 16) & 0xFF) / 255,
                      green: Double((value >> 8) & 0xFF) / 255,
                      blue: Double(value & 0xFF) / 255)
        case 8:
            self.init(red: Double((value >> 16) & 0xFF) / 255,
                      green: Double((value >> 8) & 0xFF) / 255,
                      blue: Double(value & 0xFF) / 255,
                      opacity: Double((value >> 24) & 0xFF) / 255)
        default:
            return nil
        }
    }
}
