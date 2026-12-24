import SwiftUI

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

struct SearchView: View {
    var pushed = false
    var initialQuery: String? = nil
    var initialSource: DramaSource? = nil
    var initialFolderID: String? = nil
    var startEditingHistory = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.stvCardOpacity) private var cardOpacity
    @State private var query = ""
    @State private var submitted = ""
    @State private var source: DramaSource
    @State private var scopeMode: SearchScopeMode
    @State private var showSourcePicker = false
    @AppStorage("stv.search.groupSameTitle") private var groupSameTitle = true
    @State private var pickedGroup: SearchResultGroup? = nil
    @StateObject private var pager = Pager()
    @State private var suggestions: [HGSeries] = []
    @State private var suggestionTask: Task<Void, Never>?
    @State private var hot: [HGSeries] = []
    @State private var hotError: Error?
    @State private var discoverSeed = 0
    /// 搜索发现 picks for the current seed (shuffled once, not per body).
    @State private var discover: [String] = []
    @State private var editingHistory = false
    /// 热搜榜默认只露前 10 行（MyDouyin 预览式），展开看全部。
    @State private var hotExpanded = false
    /// 多源部分失败的提示（全失败走 pager.error 整页错误，不再伪装成无结果）。
    @State private var searchNotice: String?
    @State private var searchGeneration = 0
    @FocusState private var searchFocused: Bool
    @Environment(\.layoutMetrics) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var gate = SourceGate.shared
    @ObservedObject private var pluginStore = PluginStore.shared

    @MainActor
    init(pushed: Bool = false, initialQuery: String? = nil, initialSource: DramaSource? = nil, initialFolderID: String? = nil, startEditingHistory: Bool = false) {
        self.pushed = pushed
        let trimmedInitial = initialQuery?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.initialQuery = trimmedInitial?.isEmpty == false ? trimmedInitial : nil
        self.initialSource = initialSource
        self.initialFolderID = initialFolderID
        self.startEditingHistory = startEditingHistory
        let resolved: DramaSource = {
            if let initialSource, SourceGate.shared.searchSources.contains(initialSource) { return initialSource }
            #if DEBUG
            if let s = DramaSource(rawValue: ProcessInfo.processInfo.environment["STV_SEARCH_SOURCE"] ?? "") { return s }
            #endif
            return SourceGate.shared.searchSources.first ?? .hongguo
        }()
        _source = State(initialValue: resolved)
        if let fid = initialFolderID, SourceGate.shared.homeFolders.contains(where: { $0.id == fid }) {
            _scopeMode = State(initialValue: .folder(fid))
        } else if initialSource != nil {
            _scopeMode = State(initialValue: .single(resolved))
        } else {
            _scopeMode = State(initialValue: SourceGate.shared.searchSources.count > 1 ? .all : .single(resolved))
        }
        _query = State(initialValue: trimmedInitial ?? "")
    }

    private func displayName(for s: DramaSource) -> String {
        SourceGate.shared.displayLabel(for: "site:" + s.rawValue, fallback: s.label)
    }

    private var activeScopeTitle: String {
        switch scopeMode {
        case .all:
            return "全站并发"
        case .folder(let fid):
            if let f = gate.homeFolders.first(where: { $0.id == fid }) {
                return "「\(f.name)」组内"
            }
            return displayName(for: source)
        case .single(let s):
            return displayName(for: s)
        }
    }

    private var atMentionCandidates: [DramaSource] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("@"), !trimmed.contains(" ") else { return [] }
        let kw = String(trimmed.dropFirst())
        return gate.searchSources.filter { s in
            PinyinMatcher.matches(displayName(for: s), rawId: s.rawValue, query: kw)
        }.prefix(6).map { $0 }
    }

    private var searchPlaceholder: String {
        gate.searchSources.isEmpty ? "请先安装片源插件" : "搜索\(activeScopeTitle)（支持 @片源 语法）"
    }

    private var searchActive: Bool {
        pushed || searchFocused || !query.isEmpty || !submitted.isEmpty
    }

    /// 输入中（未提交、非 @锁定片源语法）：切到联想列表。
    private var isTyping: Bool {
        let t = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return submitted.isEmpty && !t.isEmpty && !t.hasPrefix("@")
    }

    var body: some View {
        ScrollView {
            if gate.searchSources.isEmpty {
                VStack(spacing: 16) {
                    DSEmptyState("暂未安装片源插件", systemImage: "puzzlepiece.extension", message: "请前往「我的 → 插件」安装视频、短剧或直播插件后再进行搜索。")
                    NavigationLink(value: Route.plugins) { PillButtonLabel(title: "前往插件管理") }.buttonStyle(PressScale())
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 72)
            } else if submitted.isEmpty {
                if isTyping {
                    // MyDouyin 式输入态：所输词置顶行 + 历史命中 + 插件联想，
                    // 不再等插件联想返回才切换（全站并发时此前一直停在落地页）。
                    suggestionList
                        .transition(DS.transition(.move(edge: .bottom).combined(with: .opacity), reduce: reduceMotion))
                } else if !suggestions.isEmpty {
                    suggestionList
                        .transition(DS.transition(.move(edge: .bottom).combined(with: .opacity), reduce: reduceMotion))
                } else {
                    landing
                        .transition(.opacity)
                }
            } else {
                results
                    .transition(DS.transition(.move(edge: .bottom).combined(with: .opacity), reduce: reduceMotion))
            }
        }
        .animation(DS.motion(DS.select, reduce: reduceMotion), value: submitted)
        .animation(DS.motion(DS.select, reduce: reduceMotion), value: suggestions.isEmpty)
        .scrollDismissesKeyboard(.immediately)
        .liquidTopBar(collapsible: !searchFocused && !submitted.isEmpty) {
            let sources = gate.searchSources
            // 紧凑顶栏（参考 MyDouyin 搜索页）：无大标题，搜索胶囊 + 片源 chips 两行；
            // 底栏/侧边栏已标明这是搜索页，大标题只占纵向空间。
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.stv(15, weight: .medium))
                            .foregroundStyle(STVTheme.secondary)
                            .accessibilityHidden(true)
                        TextField(searchPlaceholder, text: $query, prompt: Text(searchPlaceholder).foregroundColor(STVTheme.tertiary))
                            .focused($searchFocused)
                            .submitLabel(.search)
                            .onSubmit(submit)
                            .font(.stv(16))
                            .foregroundStyle(STVTheme.text)
                            .tint(STVTheme.accent)
                            .accessibilityIdentifier("search.input")
                        if !query.isEmpty {
                            Button {
                                query = ""
                                searchFocused = true
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.stv(16))
                                    .foregroundStyle(STVTheme.tertiary)
                                    .frame(width: 32, height: 32)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("清除")
                            .transition(DS.transition(.scale(scale: 0.6).combined(with: .opacity), reduce: reduceMotion))
                        }
                    }
                    .padding(.leading, 14)
                    .padding(.trailing, 8)
                    .frame(height: 42)
                    .searchBarWidth()
                    .ymControlSurface(Capsule(style: .continuous), floating: true)
                    .overlay {
                        Capsule(style: .continuous)
                            .strokeBorder(searchFocused ? STVTheme.accent.opacity(0.65) : Color.clear, lineWidth: 1.5)
                    }
                    .animation(DS.motion(DS.select, reduce: reduceMotion), value: searchFocused)

                    if searchActive {
                        Spacer(minLength: 0)
                        Button("取消") {
                            if pushed && query.isEmpty && submitted.isEmpty {
                                searchFocused = false
                                dismiss()
                            } else {
                                withAnimation(DS.motion(DS.continuityDrawer, reduce: reduceMotion)) {
                                    query = ""
                                    submitted = ""
                                    suggestions = []
                                    searchFocused = false
                                }
                                if pushed { dismiss() }
                            }
                        }
                        .font(.stv(15, weight: .medium))
                        .foregroundStyle(STVTheme.accent)
                        // 纯文字按钮命中区只有字形大小（约 30×18），顶栏折叠动画/键盘期间极易点空；
                        // 撑到 44pt 高并整块可命中，与搜索框同高。
                        .frame(minWidth: 52, minHeight: 44)
                        .contentShape(Rectangle())
                        .buttonStyle(.plain)
                        .transition(DS.transition(.move(edge: .trailing).combined(with: .opacity), reduce: reduceMotion))
                    }
                }
                .padding(.horizontal, DS.Space.page)
                .animation(DS.geometryMotion(DS.continuityDrawer, reduce: reduceMotion), value: searchActive)
                .animation(DS.geometryMotion(DS.select, reduce: reduceMotion), value: query.isEmpty)

                if !atMentionCandidates.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            Text("@锁定片源:")
                                .font(.stv(DS.FontSize.footnote, weight: .semibold))
                                .foregroundStyle(STVTheme.secondary)
                            ForEach(atMentionCandidates, id: \.self) { cand in
                                Button {
                                    DS.tick()
                                    source = cand
                                    scopeMode = .single(cand)
                                    query = ""
                                } label: {
                                    Text(displayName(for: cand))
                                        .font(.stv(DS.FontSize.chipSmall, weight: .semibold))
                                        .foregroundStyle(STVTheme.accent)
                                        .padding(.horizontal, DS.Space.md).frame(height: 28)
                                        .background(STVTheme.accentSoft, in: Capsule())
                                }
                                .buttonStyle(PressScale())
                            }
                        }
                        .padding(.horizontal, DS.Space.page)
                    }
                }

                if sources.count > 1 {
                    smartSourceStrip(sources: sources)
                }
            }
            .padding(.top, 4).padding(.bottom, 8)
            .animation(DS.geometryMotion(DS.continuityDrawer, reduce: reduceMotion), value: searchActive)
        }
        .sheet(isPresented: $showSourcePicker) {
            SearchSourcePickerSheet(
                sources: gate.searchSources,
                folders: gate.homeFolders,
                activeScope: scopeMode,
                displayName: displayName(for:),
                onSelectScope: { nextScope in
                    scopeMode = nextScope
                    if case .single(let s) = nextScope { source = s }
                    retriggerSearchIfNeeded()
                }
            )
        }
        .sheet(item: $pickedGroup) { group in
            SearchGroupSourcesSheet(
                group: group,
                displayName: displayName(for:),
                onSelect: { selected in
                    pickedGroup = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        Router.push(.series(selected))
                    }
                }
            )
        }
        .background(STVTheme.bg.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task {
            if startEditingHistory { editingHistory = true }
            if let q = initialQuery, submitted.isEmpty, !q.isEmpty { query = q; submit() }
            else if pushed && !startEditingHistory { searchFocused = true }
            if hot.isEmpty { await loadHot() }
        }
        .onDisappear {
            suggestionTask?.cancel()
        }
        .compatOnChange(of: query) { value in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !submitted.isEmpty && trimmed != submitted { submitted = "" }
            updateSuggestions(value)
        }
        .compatOnChange(of: scopeMode) { _ in
            suggestionTask?.cancel()
            suggestions = []
            retriggerSearchIfNeeded()
        }
        .compatOnChange(of: source) {
            suggestionTask?.cancel()
            suggestions = []
            if case .single(let cur) = scopeMode, cur != source {
                scopeMode = .single(source)
            }
        }
        .compatOnChange(of: gate.searchSources) {
            if let first = gate.searchSources.first, !gate.searchSources.contains(source) { source = first }
        }
        .compatOnChange(of: pluginStore.revision) {
            if let first = gate.searchSources.first, !gate.searchSources.contains(source) { source = first }
            Task { await loadHot() }
        }
        .compatOnChange(of: hot.count) { reshuffle() }
        .compatOnChange(of: discoverSeed) { reshuffle() }
    }

    // MARK: landing

    private func reshuffle() {
        guard hot.count > 3 else { discover = []; return }
        var rng = SeededRNG(seed: UInt64(discoverSeed + 1))
        withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { discover = Array(hot.dropFirst(3).map(\.title).shuffled(using: &rng).prefix(8)) }
    }

    @ViewBuilder private var landing: some View {
        VStack(alignment: .leading, spacing: 20) {
            // 阶段 D 全局搜索聚合入口：短剧/抖音/影视/小说/音乐/用户/直播一次搜全。
            NavigationLink(value: Route.globalSearch(nil)) {
                HStack(spacing: 12) {
                    Image(systemName: "globe")
                        .font(.stv(16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .background(STVTheme.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("全局搜索")
                            .dsFont(15, .semibold, relativeTo: .subheadline)
                            .foregroundStyle(STVTheme.text)
                        Text("短剧 · 抖音 · 影视 · 小说 · 音乐 · 用户 · 直播，一次搜全")
                            .dsFont(12, relativeTo: .caption)
                            .foregroundStyle(STVTheme.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.stv(11, weight: .bold))
                        .foregroundStyle(STVTheme.tertiary)
                }
                .padding(14)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScale(scale: 0.99))
            .dsCard(DS.Radius.lg)
            .padding(.horizontal, DS.Space.page)
            .accessibilityIdentifier("search.globalEntry")
            SearchHistorySection(editing: $editingHistory, pick: pick)
            if !discover.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: "搜索发现") {
                        Button { discoverSeed += 1 } label: {
                            Image(systemName: "arrow.triangle.2.circlepath").font(.stv(15, weight: .medium)).foregroundStyle(STVTheme.secondary)
                                .contentShape(Rectangle().inset(by: -12))
                        }
                        .buttonStyle(PressScale()).accessibilityLabel("换一批")
                    }
                    ChipFlow(items: discover, accent: { t in t == discover.first ? "热" : (discover.count > 1 && t == discover[1] ? "荐" : nil) }) { pick($0) }
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "热搜榜") {
                    if hot.count > 10 {
                        Button(hotExpanded ? "收起" : "展开全部") {
                            DS.tick()
                            withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { hotExpanded.toggle() }
                        }
                        .font(.stv(13, weight: .semibold))
                        .foregroundStyle(STVTheme.accent)
                        .buttonStyle(.plain)
                    }
                }
                if let hotError, hot.isEmpty { ErrorStateView(error: hotError) { Task { await loadHot() } } }
                else if hot.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(0..<5, id: \.self) { _ in
                            ShimmerBlock(corner: DS.Radius.xs).frame(height: 15)
                                .padding(.horizontal, 14).padding(.vertical, 17)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                    .dsCard(DS.Radius.lg)
                    .padding(.horizontal, DS.Space.page)
                } else {
                    // 参考 MyDouyin 热搜榜行：名次（前三强调色）+ 剧名 + 出处徽章 + 箭头，
                    // 一张卡内 hairline 分隔；点行仍进详情（不改原有去向）。
                    let shown = hotExpanded ? hot : Array(hot.prefix(10))
                    VStack(spacing: 0) {
                        ForEach(Array(shown.enumerated()), id: \.element.id) { i, item in
                            hotRow(item, rank: i + 1)
                            if i < shown.count - 1 { Hairline().padding(.leading, 48) }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                    .dsCard(DS.Radius.lg)
                    .padding(.horizontal, DS.Space.page)
                }
            }
        }.padding(.vertical, 8)
    }

    private func hotRow(_ item: HGSeries, rank: Int) -> some View {
        let meta = Fmt.meta(item)
        return NavigationLink(value: Route.series(item)) {
            HStack(spacing: 10) {
                Text("\(rank)")
                    .font(.stv(rank <= 3 ? 16 : 14, weight: rank <= 3 ? .bold : .semibold, design: .rounded))
                    .foregroundStyle(rank <= 3 ? STVTheme.accentWarm : STVTheme.tertiary)
                    .frame(width: 24)
                Text(item.title)
                    .dsFont(15, .medium, relativeTo: .subheadline)
                    .foregroundStyle(STVTheme.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if !meta.isEmpty {
                    Text(meta)
                        .font(.stv(11, weight: .medium))
                        .foregroundStyle(STVTheme.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(STVTheme.glass, in: Capsule())
                }
                Image(systemName: "arrow.up.right")
                    .font(.stv(11, weight: .semibold))
                    .foregroundStyle(STVTheme.tertiary)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(DSRowPress())
        .accessibilityIdentifier("search.hot.\(rank)")
    }

    // MARK: results

    private var isMultiSourceScope: Bool {
        if case .single = scopeMode { return false }
        return true
    }

    @ViewBuilder private var results: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let searchNotice, pager.error == nil {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle").font(.stv(13, weight: .semibold))
                    Text(searchNotice).font(.stv(13)).lineLimit(2)
                    Spacer(minLength: 0)
                    Button { run() } label: { MiniButtonLabel(title: "重试") }.buttonStyle(PressScale())
                }
                .foregroundStyle(STVTheme.secondary)
                .padding(.horizontal, DS.Space.page)
                .accessibilityIdentifier("search.notice")
            }
            if let e = pager.error, pager.items.isEmpty { ErrorStateView(error: e) { run() } }
            else if !pager.isLoading && pager.items.isEmpty {
                DSEmptyState("无搜索结果", systemImage: "magnifyingglass", message: "没有找到与“\(submitted)”相关的内容")
            } else if isMultiSourceScope && !pager.items.isEmpty {
                let groups = SearchResultGrouper.group(pager.items, pinnedSourceRawValues: Set(gate.pinnedSearchSources))
                HStack(spacing: 8) {
                    Text(groupSameTitle
                         ? "已聚合 \(groups.count) 部（共 \(pager.items.count) 条）"
                         : "平铺显示 · 共 \(pager.items.count) 条")
                        .dsFont(DS.FontSize.chipSmall, .medium, relativeTo: .footnote)
                        .foregroundStyle(STVTheme.secondary)
                    Spacer(minLength: 0)
                    Button {
                        DS.tick()
                        withAnimation(DS.select) { groupSameTitle.toggle() }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: groupSameTitle ? "square.stack.3d.up.fill" : "square.grid.2x2")
                                .font(.stv(11, weight: .semibold))
                            Text(groupSameTitle ? "同名聚合" : "平铺显示")
                                .font(.stv(12, weight: .semibold))
                        }
                        .foregroundStyle(groupSameTitle ? STVTheme.accent : STVTheme.secondary)
                        .padding(.horizontal, 10).frame(height: 28)
                        .background(groupSameTitle ? STVTheme.accentSoft : STVTheme.glass, in: Capsule())
                        .overlay(Capsule().strokeBorder(groupSameTitle ? STVTheme.accentLine : STVTheme.cardBorder, lineWidth: 0.8))
                    }
                    .buttonStyle(PressScale())
                    .accessibilityIdentifier("search.groupToggle")
                }
                .padding(.horizontal, DS.Space.page)

                if groupSameTitle {
                    GroupedSearchGrid(
                        groups: groups,
                        displayName: displayName(for:),
                        hasMore: pager.hasMore,
                        loading: pager.isLoading,
                        onOpenMulti: { pickedGroup = $0 },
                        loadMore: { pager.loadMore() }
                    )
                } else {
                    NumberedGrid(items: pager.items, numbered: false, hasMore: pager.hasMore, loading: pager.isLoading) { pager.loadMore() }
                }
            } else {
                NumberedGrid(items: pager.items, numbered: false, hasMore: pager.hasMore, loading: pager.isLoading) { pager.loadMore() }
            }
            if let e = pager.error, !pager.items.isEmpty {
                PagerErrorFooter(error: e) { pager.retry() }
            }
        }.padding(.vertical, 8)
    }

    @ViewBuilder private var suggestionList: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // 历史命中（非观察读取：query 变化本身就会重绘本页，不必订阅整个 LibraryStore）。
        let historyHits = LibraryStore.shared.searchHistory
            .filter { !term.isEmpty && $0 != term && $0.localizedCaseInsensitiveContains(term) }
            .prefix(5)
        let pluginHits = suggestions.filter { $0.title != term }
        VStack(alignment: .leading, spacing: 0) {
            // 所输词置顶（MyDouyin 联想首行）：点按即按当前范围搜索。
            if !term.isEmpty {
                Button { submit() } label: {
                    suggestionRow(icon: "magnifyingglass", title: term, trailing: "搜索")
                }
                .buttonStyle(DSRowPress())
                .accessibilityIdentifier("search.suggestion.typed")
                if !historyHits.isEmpty || !pluginHits.isEmpty { Hairline().padding(.leading, 42) }
            }
            ForEach(Array(historyHits.enumerated()), id: \.element) { i, word in
                Button { pick(word) } label: {
                    suggestionRow(icon: "clock.arrow.circlepath", title: word, trailing: nil)
                }
                .buttonStyle(DSRowPress())
                if i < historyHits.count - 1 || !pluginHits.isEmpty { Hairline().padding(.leading, 42) }
            }
            ForEach(Array(pluginHits.enumerated()), id: \.element.id) { i, item in
                NavigationLink(value: Route.series(item)) {
                    suggestionRow(icon: "magnifyingglass", title: item.title, trailing: nil)
                }
                .buttonStyle(DSRowPress())
                if i < pluginHits.count - 1 { Hairline().padding(.leading, 42) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.xl, style: .continuous))
        .dsCard(DS.Radius.xl)
        .padding(.horizontal, DS.Space.page)
        .padding(.vertical, 8)
    }

    private func suggestionRow(icon: String, title: String, trailing: String?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.stv(12)).foregroundStyle(STVTheme.tertiary)
            Text(title).dsFont(15, relativeTo: .subheadline).foregroundStyle(STVTheme.text).lineLimit(1)
            Spacer(minLength: 0)
            if let trailing {
                Text(trailing).font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.accent)
            } else {
                Image(systemName: "arrow.up.left").font(.stv(11)).foregroundStyle(STVTheme.tertiary)
            }
        }
        .padding(.horizontal, DS.Space.page).frame(minHeight: 48)
        .contentShape(Rectangle())
    }

    private func retriggerSearchIfNeeded() {
        // 只重跑已提交的搜索；输入中的词不因切范围被提交并写历史。
        if !submitted.isEmpty { run() }
    }

    private func smartSourceStrip(sources: [DramaSource]) -> some View {
        let pinned = gate.pinnedSearchSources.compactMap { raw in sources.first { $0.rawValue == raw } }
        let quickSingles: [DramaSource] = {
            var out = pinned
            if case .single(let cur) = scopeMode, !out.contains(cur) {
                out.insert(cur, at: 0)
            }
            for s in sources where out.count < 4 && !out.contains(s) {
                out.append(s)
            }
            return Array(out.prefix(5))
        }()
        let validFolders = gate.homeFolders.filter { f in
            gate.isFolderUnlocked(f) && sources.contains { f.sourceKeys.contains("site:" + $0.rawValue) }
        }

        return HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    scopePill(title: "全站并发", icon: "globe", active: scopeMode == .all) {
                        scopeMode = .all
                    }
                    ForEach(validFolders) { f in
                        let cnt = sources.filter { f.sourceKeys.contains("site:" + $0.rawValue) }.count
                        scopePill(title: "\(f.name) \(cnt)", icon: "folder.fill", active: scopeMode == .folder(f.id)) {
                            scopeMode = .folder(f.id)
                        }
                    }
                    ForEach(quickSingles, id: \.self) { s in
                        let starred = gate.isPinnedSearch(s)
                        scopePill(
                            title: (starred ? "★ " : "") + displayName(for: s),
                            icon: nil,
                            active: scopeMode == .single(s)
                        ) {
                            source = s
                            scopeMode = .single(s)
                        }
                    }
                }
                .padding(.leading, 16)
                .padding(.trailing, 4)
            }

            Button {
                DS.tick()
                showSourcePicker = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "scope")
                        .font(.stv(12, weight: .semibold))
                        .foregroundStyle(STVTheme.accent)
                    Text("指定(\(sources.count))")
                        .font(.stv(DS.FontSize.chipSmall, weight: .semibold))
                        .foregroundStyle(STVTheme.text)
                    Image(systemName: "chevron.down")
                        .font(.stv(10, weight: .bold))
                        .foregroundStyle(STVTheme.secondary)
                }
                .padding(.horizontal, DS.Space.md).frame(height: 32)
                .ymControlSurface(Capsule(style: .continuous), floating: true)
            }
            .buttonStyle(PressScale())
            .padding(.trailing, 16)
        }
    }

    private func scopePill(title: String, icon: String?, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            DS.tick()
            withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { action() }
        } label: {
            HStack(spacing: 4) {
                if let icon {
                    Image(systemName: icon)
                        .font(.stv(11, weight: .semibold))
                        .foregroundStyle(active ? STVTheme.onAccent : STVTheme.secondary)
                }
                Text(title)
                    .font(.stv(DS.FontSize.chipSmall, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? STVTheme.onAccent : STVTheme.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 14).frame(height: 32)
            .background {
                // 参考 MyDouyin 平台 chips：选中整颗填充强调色，未选中玻璃面。
                if active {
                    Capsule().fill(STVTheme.accent)
                } else {
                    Capsule().fill(STVTheme.glass)
                        .overlay(Capsule().strokeBorder(STVTheme.cardBorder, lineWidth: 0.8))
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func updateSuggestions(_ value: String) {
        suggestionTask?.cancel()
        suggestions = []
        let q = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard case .single(let activeSingle) = scopeMode else { return }
        guard submitted.isEmpty, !q.isEmpty, !q.hasPrefix("@"), let pid = activeSingle.pluginID, PluginRuntime.supportsCapability(pid, "suggestions") else { return }
        let currentSource = activeSingle
        suggestionTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            let result = try? await JSVideoProvider(source: currentSource).suggestions(q)
            guard !Task.isCancelled,
                  query.trimmingCharacters(in: .whitespacesAndNewlines) == q,
                  submitted.isEmpty, scopeMode == .single(currentSource) else { return }
            suggestions = result ?? []
        }
    }

    private func pick(_ t: String) { query = t; submit() }
    private func submit() {
        var q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !gate.searchSources.isEmpty else { return }

        // Support `@片源名 剧名` inline syntax
        if q.hasPrefix("@"), let spaceIdx = q.firstIndex(of: " ") {
            let token = String(q[q.index(after: q.startIndex)..<spaceIdx])
            let rest = String(q[q.index(after: spaceIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !token.isEmpty, !rest.isEmpty,
               let matched = gate.searchSources.first(where: { PinyinMatcher.matches(displayName(for: $0), rawId: $0.rawValue, query: token) }) {
                source = matched
                scopeMode = .single(matched)
                q = rest
                query = rest
            }
        }

        suggestionTask?.cancel(); suggestions = []
        LibraryStore.shared.addSearch(q); submitted = q; run()
    }

    private func searchOneSource(_ src: DramaSource, keyword: String, page: Int, cursor: String?) async throws -> HGPage {
        if src.pluginID != nil {
            return try await JSVideoProvider(source: src).search(keyword, page: page, cursor: cursor)
        } else if let p = Sites.provider(src) {
            return try await p.search(keyword, page: page)
        }
        return HGPage(items: [], hasMore: false)
    }

    /// 文件夹范围失效（文件夹已删 / 组内无可用片源）时的可见错误，绝不静默改搜无关源。
    private struct SearchScopeError: LocalizedError {
        var errorDescription: String? { "所选文件夹已不存在或组内没有可用片源，请切换搜索范围后重试" }
    }

    private func run() {
        let q = submitted; guard !q.isEmpty else { return }
        searchGeneration += 1
        let gen = searchGeneration
        searchNotice = nil
        final class PageBox: @unchecked Sendable { var next = 1 }
        let pageBox = PageBox()

        switch scopeMode {
        case .single(let currentSource):
            pager.reset { prev, seen in
                let p = seen.isEmpty ? 1 : pageBox.next
                let res = try await searchOneSource(currentSource, keyword: q, page: p, cursor: seen.isEmpty ? nil : prev.nextCursor)
                // 成功后才推进页码：失败重试仍拉同一页，不跳页。
                pageBox.next = p + 1
                return res
            }

        case .folder(let fid):
            let folder = gate.homeFolders.first(where: { $0.id == fid })
            let folderKeys = Set(folder?.sourceKeys ?? [])
            let targets = gate.searchSources.filter { folderKeys.contains("site:" + $0.rawValue) }
            guard folder != nil, !targets.isEmpty else {
                // 此前静默改搜前 6 个无关源，结果与所选范围毫无关系。
                pager.reset { _, _ in throw SearchScopeError() }
                return
            }
            pager.reset { _, seen in
                let p = seen.isEmpty ? 1 : pageBox.next
                let res = try await searchConcurrent(sources: targets, keyword: q, page: p, generation: gen)
                pageBox.next = p + 1
                return res
            }

        case .all:
            let pinnedSet = Set(gate.pinnedSearchSources)
            let ordered = gate.searchSources.sorted { a, b in
                let pa = pinnedSet.contains(a.rawValue), pb = pinnedSet.contains(b.rawValue)
                if pa != pb { return pa }
                return false
            }
            // 「全站并发」搜全部片源（并发数在 searchConcurrent 内限流），不再只搜前 8 个。
            pager.reset { _, seen in
                let p = seen.isEmpty ? 1 : pageBox.next
                let res = try await searchConcurrent(sources: ordered, keyword: q, page: p, generation: gen)
                pageBox.next = p + 1
                return res
            }
        }
    }

    /// 多源并发搜索：最多 8 个源同时请求；全部失败抛错（上层显示错误+重试），
    /// 部分失败保留结果并给出提示，不再把失败伪装成「无结果」。
    private func searchConcurrent(sources: [DramaSource], keyword: String, page: Int, generation: Int) async throws -> HGPage {
        let outcome: (buckets: [(Int, HGPage)], failures: Int, firstError: Error?) =
            await withTaskGroup(of: (Int, Result<HGPage, Error>).self) { group in
                var iterator = Array(sources.enumerated()).makeIterator()
                func enqueue() {
                    guard let (idx, src) = iterator.next() else { return }
                    group.addTask {
                        do { return (idx, .success(try await self.searchOneSource(src, keyword: keyword, page: page, cursor: nil))) }
                        catch { return (idx, .failure(error)) }
                    }
                }
                for _ in 0..<min(8, sources.count) { enqueue() }
                var buckets: [(Int, HGPage)] = []
                var failures = 0
                var firstError: Error?
                for await (idx, result) in group {
                    switch result {
                    case .success(let pageRes):
                        if !pageRes.items.isEmpty { buckets.append((idx, pageRes)) }
                    case .failure(let error):
                        failures += 1
                        if firstError == nil { firstError = error }
                    }
                    enqueue()
                }
                return (buckets, failures, firstError)
            }
        if !sources.isEmpty, outcome.failures == sources.count {
            throw outcome.firstError ?? SearchScopeError()
        }
        if outcome.failures > 0, generation == searchGeneration {
            searchNotice = "有 \(outcome.failures)/\(sources.count) 个片源搜索失败，结果可能不完整"
        } else if generation == searchGeneration {
            searchNotice = nil
        }
        var buckets = outcome.buckets
        buckets.sort { $0.0 < $1.0 }
        var merged: [HGSeries] = []
        var seen = Set<String>()
        var anyMore = false
        for (_, b) in buckets {
            if b.hasMore { anyMore = true }
            for item in b.items where seen.insert(item.id).inserted {
                merged.append(item)
            }
        }
        return HGPage(items: merged, hasMore: anyMore && !merged.isEmpty)
    }
    private func loadHot() async {
        let vodCandidates = PluginStore.shared.visiblePlugins.filter { $0.enabled && [.video, .shortdrama].contains($0.manifest.type) }
        let candidates = !vodCandidates.isEmpty ? vodCandidates : PluginStore.shared.visiblePlugins.filter {
            $0.enabled && $0.manifest.type == .live && (PluginRuntime.supportsCapability($0.id, "home") || PluginRuntime.supportsCapability($0.id, "category"))
        }
        let chosen = candidates.first(where: { !$0.manifest.adult && ($0.cachedCategories.contains(where: { $0.id.contains("hot_search") || $0.isRank }) || PluginRuntime.supportsCapability($0.id, "peopleRank")) })
            ?? candidates.first(where: { !$0.manifest.adult })
            ?? candidates.first
        guard let firstPlugin = chosen else {
            hot = []; hotError = nil; return
        }
        let prov = JSVideoProvider(source: .plugin(firstPlugin.id))
        do {
            var cats = PluginStore.shared.plugin(firstPlugin.id)?.cachedCategories ?? []
            var homePage: HGPage?
            if cats.isEmpty {
                homePage = try? await prov.list(SiteCategory(id: JSVideoProvider.homeID, title: "推荐", path: JSVideoProvider.homeID), page: 1)
                cats = PluginStore.shared.plugin(firstPlugin.id)?.cachedCategories ?? []
            }
            let hotCat = cats.first(where: { $0.id.contains("hot_search") })
                ?? cats.first(where: \.isRank)
            if let hotCat {
                let sc = SiteCategory(id: hotCat.id, title: hotCat.name, path: hotCat.id, isRank: hotCat.isRank, group: hotCat.group)
                let p1 = try await prov.listBoard(sc, prev: HGPage(items: [], hasMore: true, nextOffset: 0), seenIds: [])
                var all = p1.items
                if all.count < 23 && p1.hasMore {
                    if let p2 = try? await prov.listBoard(sc, prev: p1, seenIds: all.map(\.seriesId)) {
                        var seen = Set(all.map(\.id))
                        all += p2.items.filter { seen.insert($0.id).inserted }
                    }
                }
                hot = Array(all.prefix(23)); hotError = nil
            } else {
                let p = if let homePage, !homePage.items.isEmpty { homePage }
                        else { try await prov.list(SiteCategory(id: JSVideoProvider.homeID, title: "推荐", path: JSVideoProvider.homeID), page: 1) }
                hot = Array(p.items.prefix(23)); hotError = nil
            }
        } catch { hotError = error }
    }
}

/// Own view: the library also publishes playback progress, which is no business of the search page.
private struct SearchHistorySection: View {
    @Binding var editing: Bool
    let pick: (String) -> Void
    @ObservedObject private var library = LibraryStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        if !library.searchHistory.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "最近搜索") {
                    HStack(spacing: 18) {
                        if editing {
                            Button("全部删除") { library.clearSearch(); editing = false }.foregroundStyle(DSTone.danger)
                            Button("完成") { withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { editing = false } }.foregroundStyle(STVTheme.accent)
                        } else {
                            Button("清空") {
                                withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { library.clearSearch() }
                            }
                            .foregroundStyle(STVTheme.secondary)
                            .accessibilityLabel("清空最近搜索")
                        }
                    }
                    .font(.stv(14, weight: .medium))
                    .buttonStyle(PressScale())
                }
                // 参考 MyDouyin 最近搜索：横滑 chips，每颗自带 × 移除（不再先进编辑态）。
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(library.searchHistory, id: \.self) { word in
                            HStack(spacing: 2) {
                                Button { pick(word) } label: {
                                    Text(word)
                                        .font(.stv(13.5, weight: .medium))
                                        .foregroundStyle(STVTheme.text)
                                        .lineLimit(1)
                                        .padding(.leading, 13)
                                        .frame(height: 34)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Button {
                                    withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { library.removeSearch(word) }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.stv(10, weight: .bold))
                                        .foregroundStyle(STVTheme.tertiary)
                                        .frame(width: 28, height: 34)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("移除搜索记录")
                            }
                            .background(STVTheme.glass, in: Capsule())
                            .overlay(Capsule().strokeBorder(STVTheme.cardBorder, lineWidth: 0.8))
                        }
                    }
                    .padding(.horizontal, DS.Space.page)
                }
                .compatScrollBounceBasedOnSize(axes: .horizontal)
            }
        }
    }
}

struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
}

private struct GroupedSearchGrid: View {
    let groups: [SearchResultGroup]
    let displayName: (DramaSource) -> String
    var hasMore = false
    var loading = false
    let onOpenMulti: (SearchResultGroup) -> Void
    var loadMore: () -> Void = {}
    @Environment(\.layoutMetrics) private var layout
    @Environment(\.zoomNS) private var ns

    /// 网格方向按多数决，不由第一项决定整格横竖。
    private var landscape: Bool { groups.filter { $0.primary.isLandscapeCover }.count * 2 > groups.count }
    private var cols: [GridItem] { landscape ? layout.wideGridItems(spacing: 10) : layout.posterGridItems(spacing: 10) }

    var body: some View {
        let trigger = groups.dropLast(max(0, min(groups.count - 1, cols.count * 3))).last?.id
        LazyVGrid(columns: cols, spacing: 16) {
            ForEach(Array(groups.enumerated()), id: \.element.id) { i, g in
                Group {
                    if g.sourceCount > 1 {
                        Button {
                            DS.tick()
                            onOpenMulti(g)
                        } label: {
                            cardBody(for: g)
                        }
                        .buttonStyle(PressScale(scale: 0.97))
                    } else {
                        NavigationLink(value: Route.series(g.primary)) {
                            cardBody(for: g)
                        }
                        .buttonStyle(PressScale(scale: 0.97))
                    }
                }
                .onAppear { if hasMore, !loading, g.id == trigger || i == groups.count - 1 { loadMore() } }
            }
            if loading {
                ForEach(0..<cols.count, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 6) {
                        ShimmerBlock().aspectRatio(landscape ? DS.Poster.wideAspect : DS.Poster.aspect, contentMode: .fit)
                        ShimmerBlock(corner: DS.Radius.xs).frame(height: 12)
                    }
                }
            }
        }
        .padding(.horizontal, layout.pagePadding)
        if !hasMore && !loading && !groups.isEmpty {
            Text("没有更多了").font(.stv(12)).foregroundStyle(STVTheme.tertiary).frame(maxWidth: .infinity).padding()
        }
    }

    private func cardBody(for g: SearchResultGroup) -> some View {
        let series = g.primary
        return VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(series.isLandscapeCover ? DS.Poster.wideAspect : DS.Poster.aspect, contentMode: .fit)
                .overlay { CoverView(url: series.cover, corner: 0, maxPixelSize: series.isLandscapeCover ? CoverPixels.wide : CoverPixels.poster) }
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom).allowsHitTesting(false)
                }
                .overlay(alignment: .topLeading) {
                    if g.sourceCount > 1 {
                        HStack(spacing: 3) {
                            Image(systemName: "square.stack.3d.up.fill").font(.stv(9, weight: .bold))
                            Text("\(g.sourceCount) 源").font(.stv(10.5, weight: .bold))
                        }
                        .foregroundStyle(STVTheme.onAccent)
                        .padding(.horizontal, 6.5).padding(.vertical, 3)
                        .background(STVTheme.accent, in: Capsule())
                        .padding(6)
                    } else {
                        Text(displayName(series.source))
                            .font(.stv(10, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 6).padding(.vertical, 2.5)
                            .background(.black.opacity(0.58), in: Capsule())
                            .padding(6)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    let m = Fmt.meta(series)
                    if !m.isEmpty {
                        Text(m).font(.stv(11)).foregroundStyle(.white.opacity(0.9)).lineLimit(1)
                            .padding(.horizontal, 6).padding(.vertical, 4)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                .zoomSource(series.id, ns)
            Text(series.title).font(.stv(15, weight: .medium)).foregroundStyle(STVTheme.text).lineLimit(series.isLandscapeCover ? 2 : 1)
                .multilineTextAlignment(.leading)
        }
        .contentShape(Rectangle())
    }
}

private struct SearchGroupSourcesSheet: View {
    let group: SearchResultGroup
    let displayName: (DramaSource) -> String
    let onSelect: (HGSeries) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) {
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
                                        .dsFont(14.5, .semibold, relativeTo: .subheadline)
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
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.hidden)
    }
}

private struct SearchSourcePickerSheet: View {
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
        DSSheet("指定片源搜索", subtitle: "支持中文或拼音首字母秒筛（如 dd / lz）· 点 ★ 固定到前排") {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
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
                                    Text("全站智能并发搜（前 8 源）")
                                        .font(.stv(DS.FontSize.chip, weight: .semibold))
                                    Spacer()
                                    if activeScope == .all {
                                        Image(systemName: "checkmark").foregroundStyle(STVTheme.accent)
                                    }
                                }
                                .foregroundStyle(activeScope == .all ? STVTheme.accent : STVTheme.text)
                                .padding(.horizontal, 14).frame(minHeight: 42)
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
        .dsSheetChrome([.medium, .large])
    }
}
