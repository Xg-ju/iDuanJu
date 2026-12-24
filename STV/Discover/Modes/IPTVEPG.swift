import Foundation

// MARK: - 电视直播节目单（EPG / XMLTV）
//
// 数据来源与频道表同一合规边界：App 不内置、不推荐任何 EPG 地址。
// 节目单只来自用户自己导入的 m3u 头里声明的 `x-tvg-url` / `url-tvg`，
// 或用户在源管理里手动填的 XMLTV 地址；频道靠 m3u 的 `tvg-id` 对齐，
// 没有 tvg-id 时退到频道名与 XMLTV `<display-name>` 的归一化匹配。
// 匹配不上就诚实显示「暂无节目信息」，绝不编造节目。
//
// 为什么独立成文件、且不改 `IPTVParser.parse`：并行分支在改 IPTVStore
// 的解析细节（台标）。这里对原始 m3u 文本做一次独立的轻量扫描，只抽
// EPG 头与 tvg-id，再回填到已解析的频道上，两边互不踩脚。

// MARK: m3u 头 / tvg-id 抽取

struct IPTVEPGMeta: Equatable {
    /// m3u 头声明的 EPG 地址（已按列表 URL 补全相对路径，去重保序）。
    var epgURLs: [String] = []
    /// 「分组\u{1}频道名」→ tvg-id。
    var tvgIDByGroupAndName: [String: String] = [:]
    /// 频道名（及 tvg-name）→ tvg-id，同名多组时后到不覆盖先到。
    var tvgIDByName: [String: String] = [:]

    static func extract(from text: String, baseURL: URL? = nil) -> IPTVEPGMeta {
        var meta = IPTVEPGMeta()
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXTM3U") {
                let attrs = attributes(in: line)
                for key in ["x-tvg-url", "url-tvg", "tvg-url", "x-tvg_url"] {
                    guard let value = attrs[key] else { continue }
                    // 一个头里常塞多个地址，逗号 / 分号 / 空格分隔。
                    for part in value.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == " " }) {
                        if let url = normalizedEPGURL(String(part), baseURL: baseURL),
                           !meta.epgURLs.contains(url) {
                            meta.epgURLs.append(url)
                        }
                    }
                }
            } else if line.hasPrefix("#EXTINF") {
                let attrs = attributes(in: line)
                guard let tvgID = attrs["tvg-id"]?.trimmingCharacters(in: .whitespaces),
                      !tvgID.isEmpty else { continue }
                let name = displayName(in: line)
                let tvgName = attrs["tvg-name"]?.trimmingCharacters(in: .whitespaces) ?? ""
                let group = (attrs["group-title"] ?? "")
                    .split(separator: ";")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .first { !$0.isEmpty } ?? IPTVParser.ungrouped
                let shown = name.isEmpty ? tvgName : name
                if !shown.isEmpty {
                    meta.tvgIDByGroupAndName[group + "\u{1}" + shown] = tvgID
                    if meta.tvgIDByName[shown] == nil { meta.tvgIDByName[shown] = tvgID }
                }
                if !tvgName.isEmpty, meta.tvgIDByName[tvgName] == nil {
                    meta.tvgIDByName[tvgName] = tvgID
                }
            }
        }
        return meta
    }

    /// 把 tvg-id 回填到已解析频道（同组同名优先，其次只按名）。
    func applying(to channels: [IPTVChannel]) -> [IPTVChannel] {
        guard !tvgIDByGroupAndName.isEmpty || !tvgIDByName.isEmpty else { return channels }
        return channels.map { channel in
            var channel = channel
            if channel.tvgID == nil {
                channel.tvgID = tvgIDByGroupAndName[channel.group + "\u{1}" + channel.name]
                    ?? tvgIDByName[channel.name]
            }
            return channel
        }
    }

    /// 只放行 http(s) 的 EPG 地址；相对地址按列表 URL 补全。
    static func normalizedEPGURL(_ raw: String, baseURL: URL? = nil) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "&amp;", with: "&")
        guard !value.isEmpty, value.count <= 4096 else { return nil }
        let url: URL?
        if let absolute = URL(string: value), absolute.scheme != nil {
            url = absolute
        } else if let baseURL {
            url = URL(string: value, relativeTo: baseURL)?.absoluteURL
        } else {
            url = nil
        }
        guard let url, let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil else { return nil }
        return url.absoluteString
    }

    /// 属性扫描：双引号 / 单引号 / 无引号都认（与台标分支的解析互相独立）。
    private static func attributes(in text: String) -> [String: String] {
        var out: [String: String] = [:]
        let ns = text as NSString
        let pattern = #"([\w-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s,]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return out }
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let key = ns.substring(with: match.range(at: 1)).lowercased()
            for group in 2...4 where match.range(at: group).location != NSNotFound {
                out[key] = ns.substring(with: match.range(at: group))
                break
            }
        }
        return out
    }

    /// `#EXTINF` 引号外最后一个逗号之后是频道名。
    private static func displayName(in line: String) -> String {
        var quote: Character?
        var commaIndex: String.Index?
        for i in line.indices {
            let ch = line[i]
            if let open = quote {
                if ch == open { quote = nil }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == "," {
                commaIndex = i
            }
        }
        guard let commaIndex else { return "" }
        return String(line[line.index(after: commaIndex)...])
            .trimmingCharacters(in: .whitespaces)
    }
}

// MARK: 名称归一化（tvg-id 缺失时的兜底匹配）

enum IPTVEPGMatch {
    /// 去大小写 / 空格 / 分隔符，并剥掉常见画质后缀，让
    /// 「CCTV-1 综合高清」能对上 display-name「CCTV1」一类写法。
    /// 只做保守归一：剥后缀后太短（<2 字）就不剥，避免误配。
    static func normalize(_ raw: String) -> String {
        var value = raw.lowercased()
        for ch in [" ", "\t", "-", "_", "·", "•", ".", "/", "(", ")", "（", "）", "[", "]"] {
            value = value.replacingOccurrences(of: ch, with: "")
        }
        let suffixes = ["高清", "超清", "标清", "hd", "uhd", "4k", "8k", "频道", "综合", "直播"]
        var stripped = true
        while stripped {
            stripped = false
            for suffix in suffixes where value.hasSuffix(suffix) && value.count - suffix.count >= 2 {
                value = String(value.dropLast(suffix.count))
                stripped = true
            }
        }
        return value
    }
}

// MARK: XMLTV 解析

struct IPTVEPGData: Equatable {
    /// XMLTV channel id → 节目（按开始时间排序、去重）。
    var programsByID: [String: [LiveProgram]] = [:]
    /// 归一化 channel id → 原始 id（tvg-id 大小写/分隔符不一致时兜底）。
    var idByNormalizedID: [String: String] = [:]
    /// 归一化 display-name → channel id。
    var idByNormalizedName: [String: String] = [:]

    var channelCount: Int { programsByID.count }
    var programCount: Int { programsByID.values.reduce(0) { $0 + $1.count } }
    var isEmpty: Bool { programCount == 0 }

    /// 一个频道的节目表：tvg-id 精确 → tvg-id 归一 → 频道名对 display-name。
    func programs(for channel: IPTVChannel) -> [LiveProgram] {
        if let tvgID = channel.tvgID, !tvgID.isEmpty {
            if let hit = programsByID[tvgID] { return hit }
            if let id = idByNormalizedID[IPTVEPGMatch.normalize(tvgID)],
               let hit = programsByID[id] { return hit }
        }
        if let id = idByNormalizedName[IPTVEPGMatch.normalize(channel.name)],
           let hit = programsByID[id] { return hit }
        return []
    }

    func nowNext(for channel: IPTVChannel, at now: Date = Date())
        -> (now: LiveProgram?, next: LiveProgram?) {
        Self.nowNext(in: programs(for: channel), at: now)
    }

    static func nowNext(in programs: [LiveProgram], at now: Date)
        -> (now: LiveProgram?, next: LiveProgram?) {
        var current: LiveProgram?
        var next: LiveProgram?
        for program in programs {
            if program.start <= now, now < program.end { current = program }
            if program.start > now { next = program; break }
        }
        return (current, next)
    }
}

enum IPTVXMLTV {
    /// 解析 XMLTV（自动识别 gzip）。只保留与 [now-4天, now+2天] 相交的
    /// 节目——节目单 UI 只看前 3 天到明天，全量留存只会吃内存。
    static func parse(_ rawData: Data, now: Date = Date()) -> IPTVEPGData {
        var data = rawData
        if data.count > 2, data[data.startIndex] == 0x1f, data[data.startIndex + 1] == 0x8b,
           let inflated = try? PluginCrypto.gunzip(data) {
            data = inflated
        }
        let delegate = Delegate(windowStart: now.addingTimeInterval(-4 * 86_400),
                                windowEnd: now.addingTimeInterval(2 * 86_400))
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        parser.parse()
        return delegate.result()
    }

    /// XMLTV 时间：`20261224120000 +0800`，也见无时区、`+08:00`、
    /// 只到分钟的写法。无时区按设备本地时区理解（国内 EPG 普遍如此）。
    static func parseDate(_ raw: String) -> Date? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        let digits = text.prefix { $0.isNumber }
        guard digits.count >= 12 else { return nil }
        let stamp = Array(digits)
        func number(_ range: Range<Int>) -> Int? {
            Int(String(stamp[range]))
        }
        guard let year = number(0..<4), let month = number(4..<6),
              let day = number(6..<8), let hour = number(8..<10),
              let minute = number(10..<12) else { return nil }
        let second = digits.count >= 14 ? (number(12..<14) ?? 0) : 0
        var components = DateComponents()
        components.year = year; components.month = month; components.day = day
        components.hour = hour; components.minute = minute; components.second = second

        let tail = text.dropFirst(digits.count).trimmingCharacters(in: .whitespaces)
        if tail.isEmpty {
            components.timeZone = .current
        } else if tail == "Z" {
            components.timeZone = TimeZone(secondsFromGMT: 0)
        } else {
            // +0800 / +08:00 / -0500
            let sign = tail.hasPrefix("-") ? -1 : 1
            let zoneDigits = tail.filter(\.isNumber)
            if zoneDigits.count >= 3 {
                let padded = zoneDigits.count == 3 ? "0" + zoneDigits : zoneDigits
                let hours = Int(padded.prefix(2)) ?? 0
                let minutes = Int(padded.suffix(2)) ?? 0
                components.timeZone = TimeZone(secondsFromGMT: sign * (hours * 3600 + minutes * 60))
            } else {
                components.timeZone = .current
            }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = components.timeZone ?? .current
        return calendar.date(from: components)
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        private let windowStart: Date
        private let windowEnd: Date
        private var programsByID: [String: [LiveProgram]] = [:]
        private var idByNormalizedName: [String: String] = [:]
        private var total = 0
        private let maxPrograms = 400_000

        // 当前 <channel>
        private var channelID: String?
        // 当前 <programme>
        private var programChannel: String?
        private var programStart: Date?
        private var programStop: Date?
        // 当前文本元素
        private var textElement: String?
        private var textBuffer = ""
        private var displayNames: [String] = []
        private var title = ""

        init(windowStart: Date, windowEnd: Date) {
            self.windowStart = windowStart
            self.windowEnd = windowEnd
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String,
                    namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            switch elementName {
            case "channel":
                channelID = attributes["id"]
                displayNames = []
            case "programme":
                programChannel = attributes["channel"]
                programStart = attributes["start"].flatMap(IPTVXMLTV.parseDate)
                programStop = attributes["stop"].flatMap(IPTVXMLTV.parseDate)
                title = ""
            case "display-name", "title":
                textElement = elementName
                textBuffer = ""
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if textElement != nil { textBuffer += string }
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            if textElement != nil {
                textBuffer += String(decoding: CDATABlock, as: UTF8.self)
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String,
                    namespaceURI: String?, qualifiedName: String?) {
            switch elementName {
            case "display-name":
                let name = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { displayNames.append(name) }
                textElement = nil
            case "title":
                // 只认 <programme> 里的第一个 title（channel 里没有 title）。
                if programChannel != nil, title.isEmpty {
                    title = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                textElement = nil
            case "channel":
                if let channelID, !channelID.isEmpty {
                    for name in displayNames {
                        let key = IPTVEPGMatch.normalize(name)
                        if !key.isEmpty, idByNormalizedName[key] == nil {
                            idByNormalizedName[key] = channelID
                        }
                    }
                }
                channelID = nil
                displayNames = []
            case "programme":
                defer {
                    programChannel = nil; programStart = nil; programStop = nil; title = ""
                }
                guard total < maxPrograms,
                      let programChannel, !programChannel.isEmpty,
                      let programStart, !title.isEmpty,
                      programStart < windowEnd,
                      programStart > windowStart.addingTimeInterval(-86_400),
                      (programStop ?? programStart) > windowStart
                        || programStop == nil else { return }
                // stop 缺失先用 start 占位，result() 里按下一条节目补齐；
                // 补不齐（最后一条）直接丢，不编造时长。
                let end = programStop ?? programStart
                programsByID[programChannel, default: []].append(
                    LiveProgram(start: programStart, end: end, title: title))
                total += 1
            default:
                break
            }
        }

        func result() -> IPTVEPGData {
            var data = IPTVEPGData()
            data.idByNormalizedName = idByNormalizedName
            for (id, rawPrograms) in programsByID {
                var programs = rawPrograms.sorted { $0.start < $1.start }
                // 去重（同开始同标题）+ 补齐缺失的 stop。
                var cleaned: [LiveProgram] = []
                for index in programs.indices {
                    var program = programs[index]
                    if program.end <= program.start {
                        guard index + 1 < programs.count else { continue }
                        program.end = programs[index + 1].start
                        guard program.end > program.start else { continue }
                    }
                    if let last = cleaned.last,
                       last.start == program.start, last.title == program.title {
                        continue
                    }
                    cleaned.append(program)
                }
                programs = cleaned
                guard !programs.isEmpty else { continue }
                data.programsByID[id] = programs
                let key = IPTVEPGMatch.normalize(id)
                if !key.isEmpty, data.idByNormalizedID[key] == nil {
                    data.idByNormalizedID[key] = id
                }
            }
            return data
        }
    }
}

// MARK: EPG 存储（拉取 / 缓存 / 状态）

/// 一个源的节目单状态。没有 EPG 地址是 `notConfigured`，不是错误；
/// 拉取失败保留原因，UI 诚实展示，不拿旧数据冒充新数据
/// （缓存过期但可用时仍展示缓存并标注更新时间，同时后台刷新）。
@MainActor
final class IPTVEPGStore: ObservableObject {
    static let shared = IPTVEPGStore()

    enum Status: Equatable {
        case notConfigured
        /// 有地址但还没拉过（源管理里非当前源常见），不冒充载入中。
        case notLoaded
        case loading
        case ready(fetchedAt: Date, channelCount: Int)
        case failed(String)
    }

    @Published private(set) var statuses: [String: Status] = [:]
    @Published private(set) var refreshing: Set<String> = []
    /// sourceID → 节目数据（频道卡 / 播放器同步查询走这里）。
    @Published private(set) var dataBySource: [String: IPTVEPGData] = [:]

    private var inFlight: [String: Task<Void, Never>] = [:]
    private var lastAttemptAt: [String: Date] = [:]
    private var loadedURLKey: [String: String] = [:]
    private static let ttl: TimeInterval = 6 * 3600
    private static let maxBytes = 40 * 1024 * 1024

    private init() {}

    /// 生效的 EPG 地址：手动填的优先（用户明确指定），否则用 m3u 头的。
    static func effectiveURLs(for source: IPTVSource) -> [String] {
        if let manual = source.manualEPGURL,
           let url = IPTVEPGMeta.normalizedEPGURL(manual) {
            return [url]
        }
        return source.epgURLs ?? []
    }

    func status(for source: IPTVSource) -> Status {
        if Self.effectiveURLs(for: source).isEmpty { return .notConfigured }
        return statuses[source.id] ?? .notLoaded
    }

    func data(for sourceID: String) -> IPTVEPGData? { dataBySource[sourceID] }

    /// 进入直播页 / 切源时调用：有新鲜缓存直接用，过期后台刷新。
    func loadIfNeeded(_ source: IPTVSource) {
        Task { await load(source) }
    }

    func load(_ source: IPTVSource, force: Bool = false) async {
        let urls = Self.effectiveURLs(for: source)
        guard !urls.isEmpty else {
            statuses[source.id] = .notConfigured
            dataBySource[source.id] = nil
            return
        }
        let urlKey = urls.joined(separator: "\n")
        if let task = inFlight[source.id] {
            await task.value
            // 并发调用可能带着更新的地址（刚改手动地址），回来再核对一次。
            if loadedURLKey[source.id] != urlKey { await load(source, force: force) }
            return
        }
        if !force, loadedURLKey[source.id] == urlKey,
           case .ready(let fetchedAt, _) = statuses[source.id],
           Date().timeIntervalSince(fetchedAt) < Self.ttl {
            return
        }
        // 失败后 5 分钟内不自动重试（播放页每分钟都会问一次节目单，
        // 不能把失败的 EPG 地址打成轮询）；手动刷新 force 不受限。
        if !force, case .failed = statuses[source.id],
           let attempted = lastAttemptAt[source.id],
           Date().timeIntervalSince(attempted) < 300 {
            return
        }
        lastAttemptAt[source.id] = Date()
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.performLoad(source: source, urls: urls, urlKey: urlKey, force: force)
        }
        inFlight[source.id] = task
        await task.value
        inFlight[source.id] = nil
    }

    private func performLoad(source: IPTVSource, urls: [String],
                             urlKey: String, force: Bool) async {
        // 先上磁盘缓存（哪怕过期），界面立刻有节目单；过期再后台刷新。
        if dataBySource[source.id] == nil || loadedURLKey[source.id] != urlKey {
            if loadedURLKey[source.id] != urlKey {
                // 地址换了：旧地址的数据不能再冒充当前节目单。
                dataBySource[source.id] = nil
                loadedURLKey[source.id] = nil
            }
            if let cache = await Self.readCache(sourceID: source.id), cache.urlKey == urlKey {
                dataBySource[source.id] = cache.data
                loadedURLKey[source.id] = urlKey
                statuses[source.id] = .ready(fetchedAt: cache.fetchedAt,
                                              channelCount: cache.data.channelCount)
                if !force, Date().timeIntervalSince(cache.fetchedAt) < Self.ttl {
                    return
                }
            }
        } else if !force, case .ready(let fetchedAt, _) = statuses[source.id],
                  Date().timeIntervalSince(fetchedAt) < Self.ttl {
            return
        }

        let hadData = dataBySource[source.id] != nil
        if hadData {
            refreshing.insert(source.id)
        } else {
            statuses[source.id] = .loading
        }
        defer { refreshing.remove(source.id) }

        var lastError = "节目单拉取失败"
        for urlString in urls {
            do {
                let data = try await Self.fetch(urlString: urlString)
                let parsed = await Task.detached(priority: .utility) {
                    IPTVXMLTV.parse(data)
                }.value
                guard !parsed.isEmpty else {
                    lastError = "节目单里没有可用的节目（确认是 XMLTV 格式）"
                    continue
                }
                let now = Date()
                dataBySource[source.id] = parsed
                loadedURLKey[source.id] = urlKey
                statuses[source.id] = .ready(fetchedAt: now,
                                              channelCount: parsed.channelCount)
                Self.writeCache(sourceID: source.id, urlKey: urlKey,
                                fetchedAt: now, data: parsed)
                return
            } catch {
                lastError = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
        }
        // 刷新失败但有旧缓存：保留旧数据与它的更新时间，不冒充新鲜。
        if !hadData {
            statuses[source.id] = .failed(lastError)
        }
    }

    /// 源被刷新 / 改了手动地址后调用：地址变了就重新拉。
    func sourceChanged(_ source: IPTVSource) {
        let urlKey = Self.effectiveURLs(for: source).joined(separator: "\n")
        if loadedURLKey[source.id] != urlKey {
            dataBySource[source.id] = nil
            loadedURLKey[source.id] = nil
            statuses[source.id] = nil
        }
        loadIfNeeded(source)
    }

    func purge(sourceID: String) {
        inFlight[sourceID]?.cancel()
        inFlight[sourceID] = nil
        statuses[sourceID] = nil
        dataBySource[sourceID] = nil
        loadedURLKey[sourceID] = nil
        try? FileManager.default.removeItem(at: Self.cacheURL(sourceID: sourceID))
    }

    // MARK: 查询（频道卡 / 播放器）

    func nowNext(source: IPTVSource, channel: IPTVChannel, at now: Date = Date())
        -> (now: LiveProgram?, next: LiveProgram?) {
        dataBySource[source.id]?.nowNext(for: channel, at: now) ?? (nil, nil)
    }

    /// 频道查找缓存：播放器频道列表每行都要查正在播，频道表上千条时
    /// 不能每行线性扫。按源的更新时间+频道数失效。
    private var channelIndexCache: [String: (stamp: String, map: [String: Int])] = [:]

    private func resolve(series: HGSeries, episode: HGEpisode)
        -> (source: IPTVSource, channel: IPTVChannel, index: Int)? {
        guard series.source == .iptv,
              let source = IPTVStore.shared.sources.first(where: { $0.id == series.seriesId })
        else { return nil }
        let stamp = "\(source.updatedAt.timeIntervalSince1970)|\(source.channels.count)"
        let map: [String: Int]
        if let cached = channelIndexCache[source.id], cached.stamp == stamp {
            map = cached.map
        } else {
            var built: [String: Int] = [:]
            for (index, channel) in source.channels.enumerated() {
                let groupKey = channel.group + "\u{1}" + channel.name
                if built[groupKey] == nil { built[groupKey] = index }
                if built[channel.name] == nil { built[channel.name] = index }
                for url in channel.urls where built["url\u{1}" + url] == nil {
                    built["url\u{1}" + url] = index
                }
            }
            channelIndexCache[source.id] = (stamp, built)
            map = built
        }
        let index = map[(episode.page ?? "") + "\u{1}" + episode.title]
            ?? map[episode.title]
            ?? map["url\u{1}" + episode.vid]
        guard let index, source.channels.indices.contains(index) else { return nil }
        return (source, source.channels[index], index)
    }

    // MARK: 拉取

    private static func fetch(urlString: String) async throws -> Data {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host != nil else {
            throw ProviderError.invalid("节目单地址无效，请确认是 http(s) 的 XMLTV 地址")
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) "
                         + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.0 Mobile/15E148 Safari/604.1",
                         forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ProviderError.upstream("节目单拉取失败（HTTP \(http.statusCode)）")
        }
        guard data.count <= maxBytes else {
            throw ProviderError.upstream("节目单文件太大（超过 40MB）")
        }
        return data
    }

    // MARK: 磁盘缓存

    private struct CacheFile: Codable {
        struct Program: Codable {
            var start: Date
            var end: Date
            var title: String
        }
        var urlKey: String
        var fetchedAt: Date
        var programsByID: [String: [Program]]
        var idByNormalizedID: [String: String]
        var idByNormalizedName: [String: String]

        var data: IPTVEPGData {
            IPTVEPGData(
                programsByID: programsByID.mapValues {
                    $0.map { LiveProgram(start: $0.start, end: $0.end, title: $0.title) }
                },
                idByNormalizedID: idByNormalizedID,
                idByNormalizedName: idByNormalizedName)
        }
    }

    private static func cacheURL(sourceID: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask)[0]
        let safe = sourceID.unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) || $0 == "-" ? Character($0) : "_" }
        return base.appendingPathComponent("iptv/epg-\(String(safe)).json")
    }

    private static func readCache(sourceID: String) async -> (urlKey: String, fetchedAt: Date, data: IPTVEPGData)? {
        let url = cacheURL(sourceID: sourceID)
        return await Task.detached(priority: .utility) {
            guard let raw = try? Data(contentsOf: url) else { return nil }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let cache = try? decoder.decode(CacheFile.self, from: raw),
                  !cache.data.isEmpty else { return nil }
            return (cache.urlKey, cache.fetchedAt, cache.data)
        }.value
    }

    private static func writeCache(sourceID: String, urlKey: String,
                                   fetchedAt: Date, data: IPTVEPGData) {
        let url = cacheURL(sourceID: sourceID)
        let cache = CacheFile(
            urlKey: urlKey, fetchedAt: fetchedAt,
            programsByID: data.programsByID.mapValues {
                $0.map { CacheFile.Program(start: $0.start, end: $0.end, title: $0.title) }
            },
            idByNormalizedID: data.idByNormalizedID,
            idByNormalizedName: data.idByNormalizedName)
        Task.detached(priority: .utility) {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            guard let raw = try? encoder.encode(cache) else { return }
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? raw.write(to: url, options: [.atomic])
        }
    }

    // MARK: 播放器 LiveHooks 接入

    private static var hooksInstalled = false

    /// 把节目单 / 线路信息接进播放器已有的直播骨架（GuidePopover /
    /// ChannelsPopover / PlayerProgramLine）。只认 IPTV 源；插件直播
    /// 返回空，维持原样。重复调用无副作用。
    static func installLiveHooks() {
        guard !hooksInstalled else { return }
        hooksInstalled = true
        let store = shared

        LiveHooks.program = { series, episode in
            guard let hit = await store.resolve(series: series, episode: episode) else { return nil }
            await store.load(hit.source)
            let pair = await store.nowNext(source: hit.source, channel: hit.channel)
            guard pair.now != nil || pair.next != nil else { return nil }
            return LiveHooks.Program(
                now: pair.now?.title ?? "",
                next: pair.next?.title ?? "",
                start: pair.now?.start, end: pair.now?.end,
                nextStart: pair.next?.start)
        }
        LiveHooks.guide = { series, episode, day in
            guard let hit = await store.resolve(series: series, episode: episode) else { return [] }
            await store.load(hit.source)
            guard let data = await store.data(for: hit.source.id) else { return [] }
            let start = Calendar.current.startOfDay(for: day)
            let end = start.addingTimeInterval(86_400)
            return data.programs(for: hit.channel)
                .filter { $0.end > start && $0.start < end }
        }
        LiveHooks.nowTitle = { series, episode in
            guard let hit = store.resolve(series: series, episode: episode) else { return nil }
            return store.nowNext(source: hit.source, channel: hit.channel).now?.title
        }
        LiveHooks.guideHint = { series in
            guard series.source == .iptv,
                  let source = IPTVStore.shared.sources.first(where: { $0.id == series.seriesId })
            else { return nil }
            switch store.status(for: source) {
            case .notLoaded:
                return "节目单还没载入，稍等片刻再打开。"
            case .notConfigured:
                return "这个源还没有节目单。在「电视直播 → 源管理」里填 XMLTV 节目单地址，或导入带 x-tvg-url 的 m3u 列表。"
            case .loading:
                return "节目单正在载入…"
            case .failed(let message):
                return "节目单载入失败：\(message)"
            case .ready:
                return "这一天没有节目单（该频道可能未被节目单覆盖）。"
            }
        }
        LiveHooks.lineInfo = { series, episode in
            guard series.source == .iptv,
                  let hit = store.resolve(series: series, episode: episode)
            else { return nil }
            let total = max(1, hit.channel.urls.count)
            let current = IPTVLineRegistry.shared.currentLine(
                sourceID: hit.source.id, index: hit.index) ?? 1
            return (min(current, total), total)
        }
        LiveHooks.switchLine = { series, episode, line in
            guard series.source == .iptv,
                  let hit = store.resolve(series: series, episode: episode),
                  hit.channel.urls.indices.contains(line - 1)
            else { return false }
            IPTVLineRegistry.shared.request(
                sourceID: hit.source.id, index: hit.index, line: line)
            return true
        }
    }
}

// MARK: 线路登记（手动切线 / 当前线路展示）

/// resolver 在任意线程被调用，登记表用锁保护。`request` 是用户在
/// 线路面板选的目标线路，下一次 resolve 消费它；之后失败重试继续
/// 从该线路往后轮换。
final class IPTVLineRegistry: @unchecked Sendable {
    static let shared = IPTVLineRegistry()

    private let lock = NSLock()
    private var current: [String: Int] = [:]
    private var pending: [String: Int] = [:]

    private func key(_ sourceID: String, _ index: Int) -> String {
        sourceID + "\u{1}" + String(index)
    }

    func record(sourceID: String, index: Int, line: Int) {
        lock.lock(); defer { lock.unlock() }
        current[key(sourceID, index)] = line
    }

    func currentLine(sourceID: String, index: Int) -> Int? {
        lock.lock(); defer { lock.unlock() }
        return current[key(sourceID, index)]
    }

    func request(sourceID: String, index: Int, line: Int) {
        lock.lock(); defer { lock.unlock() }
        pending[key(sourceID, index)] = line
    }

    func takePending(sourceID: String, index: Int) -> Int? {
        lock.lock(); defer { lock.unlock() }
        return pending.removeValue(forKey: key(sourceID, index))
    }
}
