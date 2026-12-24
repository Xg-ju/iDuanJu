import SwiftUI

// 搜索支撑件：范围 / 同名聚合 / 联想拼音匹配 / 范围选择与选源 sheet。
// 唯一搜索页是 GlobalSearchView（StageD），本文件不再有独立搜索页。

enum SearchScopeMode: Hashable {
    case all
    case folder(String)
    case single(DramaSource)
}

struct SearchResultGroup: Identifiable, Hashable {
    let key: String
    let items: [HGSeries]
    var id: String { key }
    var primary: HGSeries { items[0] }
    var sourceCount: Int { items.count }
}

enum SearchResultGrouper {
    private static let noiseBracketRegex = try! NSRegularExpression(
        pattern: #"[\(\[\{【（]([^)\]}】）]{1,18})[\)\]\}】）]"#,
        options: [.caseInsensitive]
    )
    private static let noiseInnerRegex = try! NSRegularExpression(
        pattern: #"^(?:hd|bd|4k|8k|1080p|720p|480p|tc|ts|cam|web[- ]?dl|bluray|dvd|uhd|hdr|dolby|国语|粤语|英语|日语|韩语|原声|双语|中字|中英双字|中英字幕|繁中|简中|高清|超清|蓝光|标清|全集|完结|已完结|全\d+集|更新至?\d+集|第\d+集|未删减|删减版|完整版|抢先版|修复版|导演剪辑版|剧场版|纯享版|解说|[\s·/／\-_|,，]+)+$"#,
        options: [.caseInsensitive]
    )
    private static let trailingNoiseRegex = try! NSRegularExpression(
        pattern: #"(?:[\s\-_/·]+(?:hd|bd|4k|1080p|720p|tc|ts|国语|粤语|双语|中字|高清|超清|蓝光|全集|完结|未删减|抢先版|完整版|更新至?\d+集|全\d+集))+$"#,
        options: [.caseInsensitive]
    )
    private static let seasonZhRegex = try! NSRegularExpression(
        pattern: #"第([一二三四五六七八九十百\d]+)([季部])"#,
        options: []
    )
    private static let seasonEnRegex = try! NSRegularExpression(
        pattern: #"(?:^|[\s\-_])(?:season\s*|s)0?(\d{1,2})(?=$|[\s\-_])"#,
        options: [.caseInsensitive]
    )

    static func normalizeTitle(_ raw: String) -> String {
        let base = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else { return "" }
        var s = base.precomposedStringWithCompatibilityMapping.lowercased()

        // Strip bracketed quality/language/status tags while preserving meaningful brackets like (第二季)
        let matches = noiseBracketRegex.matches(in: s, range: NSRange(s.startIndex..., in: s))
        for m in matches.reversed() {
            guard m.numberOfRanges >= 2,
                  let fullRange = Range(m.range(at: 0), in: s),
                  let innerRange = Range(m.range(at: 1), in: s) else { continue }
            let inner = String(s[innerRange]).trimmingCharacters(in: .whitespaces)
            if !inner.isEmpty,
               noiseInnerRegex.firstMatch(in: inner, range: NSRange(inner.startIndex..., in: inner)) != nil {
                s.replaceSubrange(fullRange, with: " ")
            }
        }

        // Strip trailing noise tokens
        let tRange = NSRange(s.startIndex..., in: s)
        s = trailingNoiseRegex.stringByReplacingMatches(in: s, range: tRange, withTemplate: "")

        // Normalize Chinese season numerals (第一季 -> 第1季)
        let sMatches = seasonZhRegex.matches(in: s, range: NSRange(s.startIndex..., in: s))
        for m in sMatches.reversed() {
            guard m.numberOfRanges >= 3,
                  let fullRange = Range(m.range(at: 0), in: s),
                  let numRange = Range(m.range(at: 1), in: s),
                  let unitRange = Range(m.range(at: 2), in: s) else { continue }
            let numStr = String(s[numRange])
            let unit = String(s[unitRange])
            if let n = parseSeasonNumber(numStr) {
                s.replaceSubrange(fullRange, with: "第\(n)\(unit)")
            }
        }

        // Normalize English S2 / Season 2 -> 第2季
        let eMatches = seasonEnRegex.matches(in: s, range: NSRange(s.startIndex..., in: s))
        for m in eMatches.reversed() {
            guard m.numberOfRanges >= 2,
                  let fullRange = Range(m.range(at: 0), in: s),
                  let numRange = Range(m.range(at: 1), in: s),
                  let n = Int(s[numRange]), n > 0 else { continue }
            s.replaceSubrange(fullRange, with: "第\(n)季")
        }

        // Keep letters and numbers only
        let cleaned = String(s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
        return cleaned.isEmpty ? base.lowercased() : cleaned
    }

    private static func parseSeasonNumber(_ raw: String) -> Int? {
        if let n = Int(raw) { return n }
        let digits: [Character: Int] = ["零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        if raw == "十" { return 10 }
        if raw.contains("十") {
            let parts = raw.split(separator: "十", omittingEmptySubsequences: false)
            let tens = parts.first.flatMap { $0.isEmpty ? 1 : $0.first.flatMap { digits[$0] } } ?? 1
            let ones = parts.count > 1 ? (parts[1].first.flatMap { digits[$0] } ?? 0) : 0
            return tens * 10 + ones
        }
        return raw.first.flatMap { digits[$0] }
    }

    static func group(_ items: [HGSeries], pinnedSourceRawValues: Set<String> = []) -> [SearchResultGroup] {
        var order: [String] = []
        var buckets: [String: [HGSeries]] = [:]
        var seenItemKeys: [String: Set<String>] = [:]

        for item in items {
            let key = normalizeTitle(item.title)
            let dedupId = item.source.rawValue + "|" + item.seriesId
            if buckets[key] == nil {
                order.append(key)
                buckets[key] = []
                seenItemKeys[key] = []
            }
            if seenItemKeys[key]?.insert(dedupId).inserted == true {
                buckets[key]?.append(item)
            }
        }

        return order.compactMap { key in
            guard let list = buckets[key], !list.isEmpty else { return nil }
            let ranked = list.enumerated().sorted { lhs, rhs in
                let a = lhs.element, b = rhs.element
                let pa = pinnedSourceRawValues.contains(a.source.rawValue)
                let pb = pinnedSourceRawValues.contains(b.source.rawValue)
                if pa != pb { return pa }
                let ca = !a.cover.isEmpty, cb = !b.cover.isEmpty
                if ca != cb { return ca }
                if a.episodeCount != b.episodeCount { return a.episodeCount > b.episodeCount }
                return lhs.offset < rhs.offset
            }.map(\.element)
            return SearchResultGroup(key: key, items: ranked)
        }
    }
}

enum PinyinMatcher {
    private static var cache: [String: (full: String, initials: String)] = [:]
    private static let lock = NSLock()

    static func tokens(for text: String) -> (full: String, initials: String) {
        lock.lock()
        if let hit = cache[text] { lock.unlock(); return hit }
        lock.unlock()

        let mutable = NSMutableString(string: text) as CFMutableString
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)
        let latin = (mutable as String).lowercased()
        let parts = latin.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        let full = parts.joined()
        let initials = String(parts.compactMap(\.first))
        let res = (full, initials)

        lock.lock()
        if cache.count > 512 { cache.removeAll() }
        cache[text] = res
        lock.unlock()
        return res
    }

    static func matches(_ candidate: String, rawId: String = "", query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return true }
        if candidate.localizedCaseInsensitiveContains(q) || rawId.localizedCaseInsensitiveContains(q) {
            return true
        }
        let py = tokens(for: candidate)
        return py.initials.contains(q) || py.full.contains(q)
    }
}

struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
}

struct SearchGroupSourcesSheet: View {
    let group: SearchResultGroup
    let displayName: (DramaSource) -> String
    let onSelect: (HGSeries) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DS.Space.s10) {
                    ForEach(group.items) { item in
                        Button {
                            DS.tick()
                            onSelect(item)
                        } label: {
                            HStack(spacing: 12) {
                                CoverView(url: item.cover, corner: DS.Radius.sm, maxPixelSize: CoverPixels.thumb)
                                    .dsPosterFrame(DS.Poster.thumb)
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(displayName(item.source))
                                            .font(.stv(DS.FontSize.footnote, weight: .bold))
                                            .foregroundStyle(STVTheme.accent)
                                            .padding(.horizontal, DS.Space.sm).padding(.vertical, 2.5)
                                            .background(STVTheme.accentSoft, in: Capsule())
                                        if let sub = item.subtitle, !sub.isEmpty {
                                            Text(sub)
                                                .font(.stv(DS.FontSize.footnote, weight: .medium))
                                                .foregroundStyle(STVTheme.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Text(item.title)
                                        .dsFont(15, .semibold, relativeTo: .subheadline)
                                        .foregroundStyle(STVTheme.text)
                                        .lineLimit(1)
                                    let meta = Fmt.meta(item)
                                    if !meta.isEmpty {
                                        Text(meta)
                                            .dsFont(12, relativeTo: .caption)
                                            .foregroundStyle(STVTheme.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.stv(12, weight: .semibold))
                                    .foregroundStyle(STVTheme.tertiary)
                            }
                            .padding(10)
                            .dsCard(DS.Radius.lg)
                        }
                        .buttonStyle(PressScale(scale: 0.99))
                    }
                }
                .padding(16)
            }
            .background(STVTheme.bg.ignoresSafeArea())
            .navigationTitle("\(group.primary.title)（\(group.sourceCount) 源）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .presentationDetents([.fraction(0.64), .large])
        .presentationDragIndicator(.hidden)
    }
}

struct SearchSourcePickerSheet: View {
    let sources: [DramaSource]
    let folders: [HomeFolder]
    let activeScope: SearchScopeMode
    let displayName: (DramaSource) -> String
    let onSelectScope: (SearchScopeMode) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.stvCardOpacity) private var cardOpacity
    @ObservedObject private var gate = SourceGate.shared
    @ObservedObject private var pluginStore = PluginStore.shared
    @State private var filterText = ""
    @State private var categoryFilter = "全部"

    private func categoryName(for s: DramaSource) -> String {
        if let pid = s.pluginID, let p = pluginStore.plugin(pid) {
            switch p.manifest.type {
            case .shortdrama: return "短剧"
            case .live: return "直播"
            default: return "长视频"
            }
        }
        return "内置"
    }

    private var filteredSources: [DramaSource] {
        sources.filter { s in
            if categoryFilter != "全部" && categoryName(for: s) != categoryFilter { return false }
            return PinyinMatcher.matches(displayName(s), rawId: s.rawValue, query: filterText)
        }
    }

    var body: some View {
        AppModalContainer("搜索范围", subtitle: "支持中文或拼音首字母秒筛（如 dd / lz）· 点 ★ 固定到前排") {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.s14) {
                    DSTextField("输入片源名或拼音首字母秒筛…", text: $filterText, icon: "magnifyingglass")
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(["全部", "短剧", "长视频", "直播"], id: \.self) { cat in
                                let on = categoryFilter == cat
                                Button {
                                    DS.tick()
                                    categoryFilter = cat
                                } label: {
                                    Text(cat)
                                        .font(.stv(DS.FontSize.chipSmall, weight: on ? .bold : .medium))
                                        .foregroundStyle(on ? STVTheme.onAccent : STVTheme.secondary)
                                        .padding(.horizontal, DS.Space.md).frame(height: 29)
                                        .background(on ? STVTheme.accent : STVTheme.glass, in: Capsule())
                                }
                                .buttonStyle(PressScale())
                            }
                        }
                    }

                    if filterText.isEmpty && categoryFilter == "全部" {
                        HStack(spacing: 8) {
                            Button {
                                DS.tick()
                                onSelectScope(.all)
                                dismiss()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "globe")
                                    Text("全部（所有平台一次搜全）")
                                        .font(.stv(DS.FontSize.chip, weight: .semibold))
                                    Spacer()
                                    if activeScope == .all {
                                        Image(systemName: "checkmark").foregroundStyle(STVTheme.accent)
                                    }
                                }
                                .foregroundStyle(activeScope == .all ? STVTheme.accent : STVTheme.text)
                                .padding(.horizontal, DS.Space.page).frame(minHeight: 42)
                                .background(activeScope == .all ? STVTheme.accentSoft : STVTheme.card(opacity: cardOpacity), in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                            }
                            .buttonStyle(PressScale(scale: 0.99))
                        }

                        if !folders.isEmpty {
                            VStack(alignment: .leading, spacing: 7) {
                                Text("按顶栏文件夹范围搜")
                                    .font(.stv(12, weight: .semibold))
                                    .foregroundStyle(STVTheme.secondary)
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        ForEach(folders.filter { gate.isFolderUnlocked($0) }) { f in
                                            let on = activeScope == .folder(f.id)
                                            Button {
                                                DS.tick()
                                                onSelectScope(.folder(f.id))
                                                dismiss()
                                            } label: {
                                                HStack(spacing: 5) {
                                                    Image(systemName: "folder.fill")
                                                        .font(.stv(12))
                                                        .foregroundStyle(STVTheme.accent)
                                                    Text("\(f.name)（\(f.sourceKeys.count)）")
                                                        .font(.stv(13, weight: .semibold))
                                                        .foregroundStyle(on ? STVTheme.accent : STVTheme.text)
                                                }
                                                .padding(.horizontal, DS.Space.md).frame(height: 34)
                                                .background(on ? STVTheme.accentSoft : STVTheme.glass, in: Capsule())
                                            }
                                            .buttonStyle(PressScale())
                                        }
                                    }
                                }
                            }
                        }
                    }

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        ForEach(filteredSources, id: \.self) { s in
                            let on = activeScope == .single(s)
                            let starred = gate.isPinnedSearch(s)
                            HStack(spacing: 6) {
                                Button {
                                    DS.tick()
                                    onSelectScope(.single(s))
                                    dismiss()
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(displayName(s))
                                            .font(.stv(14, weight: on ? .bold : .medium))
                                            .foregroundStyle(on ? STVTheme.accent : STVTheme.text)
                                            .lineLimit(1)
                                        Text(categoryName(for: s))
                                            .font(.stv(11))
                                            .foregroundStyle(STVTheme.secondary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    DS.tick()
                                    gate.togglePinnedSearch(s)
                                } label: {
                                    Image(systemName: starred ? "star.fill" : "star")
                                        .font(.stv(14, weight: .semibold))
                                        .foregroundStyle(starred ? STVTheme.accent : STVTheme.tertiary)
                                        .frame(width: 28, height: 28)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, DS.Space.md).padding(.vertical, 9)
                            .background(on ? STVTheme.accentSoft : STVTheme.card(opacity: cardOpacity), in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                                    .strokeBorder(on ? STVTheme.accentLine : STVTheme.cardBorder, lineWidth: 0.9)
                            )
                        }
                    }
                }
                .padding(.horizontal, DS.Space.page).padding(.top, 8).padding(.bottom, 26)
            }
        }
        .dsSheetChrome([.fraction(0.64), .large])
    }
}
