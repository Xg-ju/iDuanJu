import SwiftUI

/// One programme of a channel's guide.
struct LiveProgram: Identifiable, Equatable {
    var start: Date
    var end: Date
    var title: String
    var id: String { "\(Int(start.timeIntervalSince1970))|\(title)" }
}

/// Stable channel lookup key for live M3U channel lists across reloads/reorders.
struct ChannelKey: Hashable, Sendable {
    var group: String
    var name: String
    var url: String

    init(group: String, name: String, url: String) {
        self.group = group
        self.name = name
        self.url = url
    }

    init(_ e: HGEpisode) {
        self.group = e.page ?? ""
        self.name = e.title
        self.url = e.vid
    }

    func index(in channels: [HGEpisode], near: Int? = nil) -> Int? {
        let matches = channels.indices.filter { i in
            let c = channels[i]
            if !url.isEmpty, c.vid == url { return true }
            return c.title == name && (group.isEmpty || (c.page ?? "") == group)
        }
        guard !matches.isEmpty else {
            return channels.firstIndex { $0.title == name }
        }
        guard let near else { return matches.first }
        return matches.min(by: { abs($0 - near) < abs($1 - near) })
    }
}

/// Live channel hooks used by M3U channel playback.
@MainActor enum LiveHooks {
    struct Program: Equatable {
        var now = ""
        var next = ""
        var start: Date? = nil
        var end: Date? = nil
        var nextStart: Date? = nil
    }
    private static let favKey = "stv.live.favorites"
    private static func favSet() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: favKey) ?? [])
    }
    /// 节目单 of the day containing the date, oldest first.
    static var guide: (HGSeries, HGEpisode, Date) async -> [LiveProgram] = { _, _, _ in [] }
    /// 回看 address of a finished programme; nil when the channel has no catch-up for it.
    static var replay: (HGSeries, HGEpisode, LiveProgram) -> HGResolvedVideo? = { _, _, _ in nil }
    static var program: (HGSeries, HGEpisode) async -> Program? = { _, _ in nil }
    /// 同步的「正在播」标题（频道列表行内展示；数据未载入时 nil）。
    static var nowTitle: @MainActor (HGSeries, HGEpisode) -> String? = { _, _ in nil }
    /// 节目单为空时的诚实说明（未配置 / 载入失败 / 该频道未覆盖）。
    static var guideHint: @MainActor (HGSeries) -> String? = { _ in nil }
    /// 当前线路 / 线路总数（IPTV 多线路频道）；不支持手动切线时 nil。
    static var lineInfo: @MainActor (HGSeries, HGEpisode) -> (current: Int, total: Int)? = { _, _ in nil }
    /// 请求切到第 N 条线路（1 起）；返回 false 表示该源不支持。
    /// 调用方随后需触发重开当前频道（co.retry）让 resolver 消费请求。
    static var switchLine: @MainActor (HGSeries, HGEpisode, Int) -> Bool = { _, _, _ in false }
    static var isFavorite: (HGEpisode) -> Bool = { favSet().contains($0.title) }
    static var toggleFavorite: (HGEpisode) -> Void = { ep in
        var set = favSet()
        if set.contains(ep.title) { set.remove(ep.title) } else { set.insert(ep.title) }
        UserDefaults.standard.set(Array(set).sorted(), forKey: favKey)
    }

    /// Last watched channel of a live list (by group and name: lists are re-downloaded and reordered).
    static func lastChannel(_ s: HGSeries) -> ChannelKey? {
        guard let parts = (UserDefaults.standard.dictionary(forKey: key)?[s.id] as? String)?.components(separatedBy: mark) else { return nil }
        // earlier versions stored the name alone
        return parts.count == 3 ? ChannelKey(group: parts[0], name: parts[1], url: parts[2]) : ChannelKey(group: "", name: parts[0], url: "")
    }
    static func remember(_ channel: HGEpisode, in s: HGSeries) {
        let k = ChannelKey(channel), value = [k.group, k.name, k.url].joined(separator: mark)
        var d = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        guard d[s.id] as? String != value else { return }
        d[s.id] = value
        UserDefaults.standard.set(d, forKey: key)
    }
    private static let key = "stv.live.last"
    private static let mark = "\u{1}"

    /// Where a channel picked by its place in the list as it was shown stands in the list as it is now.
    nonisolated static func place(_ index: Int, _ picked: ChannelKey?, in channels: [HGEpisode]) -> Int { picked?.index(in: channels, near: index) ?? index }

    static func logo(_ e: HGEpisode) -> String {
        guard let m = e.media, let o = try? JSONSerialization.jsonObject(with: Data(m.utf8)) as? [String: Any] else { return "" }
        return o["logo"] as? String ?? ""
    }
    /// 台标防盗链头（IPTV 桥接写入，已过滤 Cookie）；无则空。
    static func logoHeaders(_ e: HGEpisode) -> [String: String] {
        guard let m = e.media, let o = try? JSONSerialization.jsonObject(with: Data(m.utf8)) as? [String: Any],
              let headers = o["logoHeaders"] as? [String: String] else { return [:] }
        return headers
    }
    static func sourceCount(_ e: HGEpisode) -> Int {
        guard let m = e.media, let o = try? JSONSerialization.jsonObject(with: Data(m.utf8)) as? [String: Any] else { return 1 }
        return max(1, (o["urls"] as? [String])?.count ?? 1)
    }
}

/// Now / next line under the channel name.
struct PlayerProgramLine: View {
    let series: HGSeries
    let channel: HGEpisode
    @State private var program: LiveHooks.Program?
    private static let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if let p = program, !p.now.isEmpty {
                    (Text(timeRange(p)).foregroundColor(.white.opacity(0.6))
                     + Text(p.now).foregroundColor(.white.opacity(0.92))
                     + Text(p.next.isEmpty ? "" : "  ·  接着 \(p.next)").foregroundColor(.white.opacity(0.6)))
                } else if let p = program, !p.next.isEmpty {
                    // 当前时段节目单有空档：只报下一档，不编造正在播什么。
                    (Text("接着 ").foregroundColor(.white.opacity(0.6))
                     + Text((p.nextStart.map { Self.clock.string(from: $0) + " " } ?? "") + p.next)
                        .foregroundColor(.white.opacity(0.92)))
                } else {
                    Text(channel.page ?? "").foregroundColor(.white.opacity(0.6))
                }
            }
            .font(.stv(13)).lineLimit(1)
            if let p = program, let start = p.start, let end = p.end, end > start {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    let fraction = min(1, max(0, context.date.timeIntervalSince(start) / end.timeIntervalSince(start)))
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.18))
                            Capsule().fill(STVTheme.accent)
                                .frame(width: max(3, geo.size.width * fraction))
                        }
                    }
                    .frame(height: 3)
                }
                .frame(maxWidth: 260)
                .accessibilityHidden(true)
            }
        }
        .accessibilityIdentifier("player.program")
        .task(id: channel.id) {
            program = nil
            while !Task.isCancelled {
                let p = await LiveHooks.program(series, channel)
                guard !Task.isCancelled else { return }
                program = p
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private func timeRange(_ p: LiveHooks.Program) -> String {
        guard let start = p.start else { return "正在播 " }
        let head = Self.clock.string(from: start)
        guard let end = p.end else { return head + " " }
        return head + "–" + Self.clock.string(from: end) + " "
    }
}

/// 节目单: one day at a time; finished programmes replay when the channel has catch-up.
struct GuidePopover: View {
    let series: HGSeries
    let channel: HGEpisode
    let replaying: LiveProgram?
    let onReplay: (LiveProgram, HGResolvedVideo) -> Void
    let onLive: () -> Void

    @State private var day = 0
    @State private var rows: [LiveProgram]?
    @State private var replayable = false
    @State private var now = Date()

    private static let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
    private static let date: DateFormatter = { let f = DateFormatter(); f.dateFormat = "M月d日"; return f }()

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s10) {
            PlayerSectionTitle(text: "节目单", heading: true, trailing: channel.title)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(-3...1, id: \.self) { d in PlayerPanelChip(title: title(d), selected: d == day, height: DS.Metric.chipHeight) { day = d } }
                }
            }
            if let rows {
                if rows.isEmpty {
                    Text(LiveHooks.guideHint(series) ?? "这一天没有节目单")
                        .font(.stv(13)).foregroundStyle(.white.opacity(0.6))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity).padding(.vertical, 28).padding(.horizontal, 12)
                } else { list(rows) }
            } else {
                PlayerLoading(text: "正在载入").frame(maxWidth: .infinity).padding(.vertical, 24)
            }
        }
        .foregroundStyle(.white)
        .padding(14)
        .task(id: "\(channel.id)|\(day)") {
            rows = nil
            now = Date()
            let list = await LiveHooks.guide(series, channel, now.addingTimeInterval(Double(day) * 86_400))
            guard !Task.isCancelled else { return }
            replayable = list.first { $0.end <= now }.map { LiveHooks.replay(series, channel, $0) != nil } ?? false
            rows = list
        }
    }

    private func title(_ d: Int) -> String {
        switch d {
        case 0: return "今天"
        case -1: return "昨天"
        case -2: return "前天"
        case 1: return "明天"
        default: return Self.date.string(from: now.addingTimeInterval(Double(d) * 86_400))
        }
    }

    private func list(_ rows: [LiveProgram]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) { ForEach(rows) { row($0).id($0.id) } }
            }
            .scrollIndicators(.hidden)
            .onAppear { if let on = rows.first(where: { $0.end > now }), day == 0 { proxy.scrollTo(on.id, anchor: .center) } }
        }
    }

    private func row(_ p: LiveProgram) -> some View {
        let onAir = p.start <= now && now < p.end, past = p.end <= now
        let current = replaying.map { $0.id == p.id } ?? onAir
        return Button {
            if past, replayable, let v = LiveHooks.replay(series, channel, p) { onReplay(p, v) }
            else if onAir, replaying != nil { onLive() }
        } label: {
            HStack(spacing: DS.Space.s10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(Self.clock.string(from: p.start)).font(.stv(12).monospacedDigit())
                        .foregroundStyle(current ? STVTheme.accent : .white.opacity(past && !replayable ? 0.35 : 0.6))
                    Text(Self.clock.string(from: p.end)).font(.stv(10).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.35))
                }
                .frame(width: 44, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    Text(p.title).font(.stv(14, weight: current ? .semibold : .regular)).lineLimit(2).multilineTextAlignment(.leading)
                        .foregroundStyle(current ? STVTheme.accent : .white.opacity(past && !replayable ? 0.45 : 0.92))
                    if onAir, p.end > p.start {
                        let fraction = min(1, max(0, now.timeIntervalSince(p.start) / p.end.timeIntervalSince(p.start)))
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.15))
                                Capsule().fill(STVTheme.accent)
                                    .frame(width: max(3, geo.size.width * fraction))
                            }
                        }
                        .frame(height: 3)
                        .accessibilityHidden(true)
                    }
                }
                Spacer(minLength: 6)
                if onAir { Text("直播中").font(.stv(11, weight: .semibold)).foregroundStyle(Color(red: 1, green: 0.42, blue: 0.42)) }
                else if past, replayable { Text("回看").font(.stv(11, weight: .semibold)).foregroundStyle(STVTheme.accent) }
            }
            .padding(.horizontal, DS.Space.md).padding(.vertical, 7).frame(minHeight: 46)
            .background(current ? Color.white.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale(scale: 0.98))
        .disabled(!(past && replayable) && !(onAir && replaying != nil))
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}

/// 频道: groups, search, favourites and the list. Filtering happens once per change, not per redraw.
struct ChannelsPopover: View {
    let series: HGSeries
    let channels: [HGEpisode]
    let current: Int
    let onPick: (Int) -> Void

    private enum Filter: Hashable { case all, favorites, group(String) }
    @State private var filter: Filter = .all
    @State private var query = ""
    @State private var rows: [Int] = []
    @State private var groups: [String] = []
    @State private var favorites: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s10) {
            HStack(alignment: .firstTextBaseline) {
                Text("频道").font(.stv(17, weight: .bold))
                Spacer()
                Text("\(rows.count) / \(channels.count)").font(.stv(12).monospacedDigit()).foregroundStyle(.white.opacity(0.6))
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.stv(13, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                TextField("", text: $query, prompt: Text("搜索频道").foregroundColor(.white.opacity(0.45)))
                    .font(.stv(14)).foregroundStyle(.white).submitLabel(.search).autocorrectionDisabled()
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.white.opacity(0.55)) }
                        .buttonStyle(.plain).accessibilityLabel("清除")
                }
            }
            .padding(.horizontal, DS.Space.md).frame(height: 36)
            .background(Color.white.opacity(0.10), in: Capsule())

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        PlayerPanelChip(title: "全部", selected: filter == .all, height: DS.Metric.chipHeight) { filter = .all }
                        PlayerPanelChip(title: "收藏", selected: filter == .favorites, symbol: "star.fill", height: DS.Metric.chipHeight) { filter = .favorites }
                        ForEach(groups, id: \.self) { g in
                            PlayerPanelChip(title: g, selected: filter == .group(g), height: DS.Metric.chipHeight) { filter = .group(g) }.id(g)
                        }
                    }
                }
                .compatOnChange(of: groups) {
                    if case .group(let g) = filter { proxy.scrollTo(g, anchor: .center) }
                }
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(rows, id: \.self) { i in row(i).id(i) }
                    }
                }
                .scrollIndicators(.hidden)
                .compatOnChange(of: rows) { r in if r.contains(current) { proxy.scrollTo(current, anchor: .center) } }
            }
            .overlay {
                if rows.isEmpty {
                    Text(filter == .favorites ? "还没有收藏的频道" : "没有匹配的频道").font(.stv(13)).foregroundStyle(.white.opacity(0.6))
                }
            }
        }
        .foregroundStyle(.white)
        .padding(14)
        .onAppear {
            var seen = Set<String>()
            groups = channels.compactMap { $0.page }.filter { !$0.isEmpty && seen.insert($0).inserted }
            favorites = Set(channels.filter { LiveHooks.isFavorite($0) }.map(\.title))
            if channels.indices.contains(current), let g = channels[current].page, !g.isEmpty { filter = .group(g) }
            refilter()
        }
        .compatOnChange(of: filter) { refilter() }
        .compatOnChange(of: query) { refilter() }
    }

    private func row(_ i: Int) -> some View {
        let e = channels[i], on = i == current
        let logo = LiveHooks.logo(e)
        return HStack(spacing: DS.Space.s10) {
            Button { onPick(i) } label: {
                HStack(spacing: DS.Space.s10) {
                    // 主流直播频道表：频道号 + 台标 + 频道名/正在播（EPG）。
                    Text(String(format: "%03d", i + 1)).font(.stv(12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(on ? STVTheme.accent : .white.opacity(0.45))
                        .frame(width: 32, alignment: .leading)
                    if !logo.isEmpty {
                        // 台标 fit 完整显示 + 防盗链头 + 浅底（透明底深色字在深色面板上隐形）。
                        CoverView(url: logo, headers: LiveHooks.logoHeaders(e),
                                  corner: DS.Radius.xs, contentMode: .fit)
                            .padding(2)
                            .background(Color.white.opacity(0.92),
                                        in: RoundedRectangle(cornerRadius: DS.Radius.xs, style: .continuous))
                            .dsPosterFrame(DS.Poster.Wide.logo)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.title).font(.stv(15, weight: on ? .semibold : .regular)).lineLimit(1)
                        if let nowTitle = LiveHooks.nowTitle(series, e), !nowTitle.isEmpty {
                            Text(nowTitle).font(.stv(11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                        } else if LiveHooks.sourceCount(e) > 1 {
                            Text("\(LiveHooks.sourceCount(e)) 条线路").font(.stv(11)).foregroundStyle(.white.opacity(0.5))
                        }
                    }
                    Spacer(minLength: 4)
                    if on { Image(systemName: "waveform").font(.stv(13, weight: .semibold)).foregroundStyle(STVTheme.accent) }
                }
                .foregroundStyle(on ? STVTheme.accent : .white)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScale(scale: 0.98))
            .accessibilityIdentifier("player.channel.\(e.ep)")
            .accessibilityAddTraits(on ? .isSelected : [])
            Button {
                LiveHooks.toggleFavorite(e)
                if favorites.remove(e.title) == nil { favorites.insert(e.title) }
                if filter == .favorites { refilter() }
            } label: {
                Image(systemName: favorites.contains(e.title) ? "star.fill" : "star")
                    .font(.stv(14)).foregroundStyle(favorites.contains(e.title) ? STVTheme.accentWarm : .white.opacity(0.4))
                    .frame(width: 40, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(PressScale())
            .accessibilityLabel(favorites.contains(e.title) ? "取消收藏" : "收藏")
        }
        .padding(.leading, 10).frame(minHeight: 48)
        .background(on ? Color.white.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
    }

    private func refilter() {
        let q = query.trimmingCharacters(in: .whitespaces)
        rows = channels.indices.filter { i in
            let e = channels[i]
            if !q.isEmpty { return e.title.localizedCaseInsensitiveContains(q) }
            switch filter {
            case .all: return true
            case .favorites: return favorites.contains(e.title)
            case .group(let g): return e.page == g
            }
        }
    }
}

/// 线路：IPTV 同一频道的多条播放地址。主流直播播放页的线路面板——
/// 列出全部线路、标当前、点选即切；播放失败时仍会自动轮换下一条。
/// 非 IPTV 直播（插件）没有这套线路概念，调用方走 QualityPopover。
struct LiveLinePopover: View {
    let series: HGSeries
    let channel: HGEpisode
    /// 选定线路后重开当前频道（让 resolver 消费 switchLine 请求）。
    let onSwitch: () -> Void

    var body: some View {
        let info = LiveHooks.lineInfo(series, channel)
        let total = info?.total ?? max(1, LiveHooks.sourceCount(channel))
        let current = info?.current ?? 1
        VStack(alignment: .leading, spacing: 1) {
            PlayerSectionTitle(text: "线路", heading: true, trailing: channel.title)
            if total <= 1 {
                Text("这个频道只有一条线路")
                    .font(.stv(14)).foregroundStyle(.white.opacity(0.7))
                    .padding(.horizontal, DS.Space.md).frame(minHeight: 44)
            } else {
                ForEach(1...total, id: \.self) { line in
                    PlayerPopoverRow(
                        title: "线路 \(line)",
                        detail: line == current ? "正在播放" : "",
                        selected: line == current,
                        id: "player.line.\(line)"
                    ) {
                        guard line != current,
                              LiveHooks.switchLine(series, channel, line) else { return }
                        onSwitch()
                    }
                }
                Text("播放失败时会自动换下一条线路。")
                    .font(.stv(12)).foregroundStyle(.white.opacity(0.5))
                    .padding(.horizontal, DS.Space.md).padding(.vertical, 8)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10).padding(.vertical, 9)
        .accessibilityIdentifier("player.liveLines")
    }
}
