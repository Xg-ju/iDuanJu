import SwiftUI
import UIKit
import Foundation

// MARK: - 稀有度

enum BadgeRarity: String, CaseIterable, Comparable {
    case bronze, silver, gold, platinum, diamond, legend

    var title: String {
        switch self {
        case .bronze: return "铜"
        case .silver: return "银"
        case .gold: return "金"
        case .platinum: return "铂金"
        case .diamond: return "钻石"
        case .legend: return "传说"
        }
    }

    var rank: Int {
        switch self {
        case .bronze: return 0
        case .silver: return 1
        case .gold: return 2
        case .platinum: return 3
        case .diamond: return 4
        case .legend: return 5
        }
    }

    static func < (lhs: BadgeRarity, rhs: BadgeRarity) -> Bool { lhs.rank < rhs.rank }

    /// 金属质感三段色：高光 → 主色 → 深色，奖章渐变与光泽共用。
    var metal: (highlight: Color, base: Color, deep: Color) {
        switch self {
        case .bronze:   return (Color(red: 0.98, green: 0.80, blue: 0.58), Color(red: 0.80, green: 0.48, blue: 0.26), Color(red: 0.45, green: 0.24, blue: 0.11))
        case .silver:   return (Color(red: 0.97, green: 0.98, blue: 1.00), Color(red: 0.72, green: 0.76, blue: 0.84), Color(red: 0.38, green: 0.42, blue: 0.52))
        case .gold:     return (Color(red: 1.00, green: 0.94, blue: 0.66), Color(red: 0.98, green: 0.76, blue: 0.25), Color(red: 0.62, green: 0.42, blue: 0.05))
        case .platinum: return (Color(red: 0.94, green: 0.97, blue: 1.00), Color(red: 0.66, green: 0.74, blue: 0.86), Color(red: 0.32, green: 0.40, blue: 0.55))
        case .diamond:  return (Color(red: 0.88, green: 0.99, blue: 1.00), Color(red: 0.42, green: 0.85, blue: 0.95), Color(red: 0.10, green: 0.45, blue: 0.62))
        case .legend:   return (Color(red: 1.00, green: 0.90, blue: 0.60), Color(red: 0.72, green: 0.45, blue: 0.98), Color(red: 0.34, green: 0.14, blue: 0.62))
        }
    }

    var tint: Color {
        switch self {
        case .bronze: return STVTheme.bronze
        case .silver: return STVTheme.silver
        case .gold: return STVTheme.gold
        case .platinum: return STVTheme.platinum
        case .diamond: return STVTheme.diamond
        case .legend: return STVTheme.accentPrimary
        }
    }

}

// MARK: - 徽章定义

enum BadgeCategory: String, CaseIterable, Identifiable {
    case time, fun, hidden
    var id: String { rawValue }
    var title: String {
        switch self {
        case .time: return "时间"
        case .fun: return "趣味"
        case .hidden: return "隐藏"
        }
    }
}

struct BadgeSpec: Identifiable, Hashable {
    let id: String
    let name: String
    let detail: String
    let icon: String
    let rarity: BadgeRarity
    let category: BadgeCategory
    let hidden: Bool
    var days: Int? = nil
}

extension BadgeSpec {
    static let all: [BadgeSpec] = [
        // 时间里程碑
        .init(id: "d1", name: "初来乍到", detail: "第一次打开 AidenK，故事从这里开始。", icon: "sparkles", rarity: .bronze, category: .time, hidden: false, days: 1),
        .init(id: "d3", name: "小试牛刀", detail: "连续三天回来，已经有点上头了。", icon: "flame", rarity: .bronze, category: .time, hidden: false, days: 3),
        .init(id: "d7", name: "一周相伴", detail: "整整一周，AidenK 成了日常。", icon: "calendar", rarity: .bronze, category: .time, hidden: false, days: 7),
        .init(id: "d15", name: "半月同行", detail: "半个月的陪伴，习惯正在长出来。", icon: "moon.stars", rarity: .silver, category: .time, hidden: false, days: 15),
        .init(id: "d30", name: "满月纪念", detail: "满一个月，你已经是常驻观众。", icon: "moon.circle", rarity: .silver, category: .time, hidden: false, days: 30),
        .init(id: "d60", name: "双月常客", detail: "两个月不短，谢谢你把时间给了这里。", icon: "calendar.badge.clock", rarity: .silver, category: .time, hidden: false, days: 60),
        .init(id: "d100", name: "百日老友", detail: "一百天，够把一部剧从开头追到结尾。", icon: "rosette", rarity: .gold, category: .time, hidden: false, days: 100),
        .init(id: "d180", name: "半年忠实", detail: "半年了，AidenK 已经在你手机里扎根。", icon: "shield.lefthalf.filled", rarity: .gold, category: .time, hidden: false, days: 180),
        .init(id: "d365", name: "一周年纪念", detail: "整整一年，感谢一路同行。", icon: "party.popper", rarity: .gold, category: .time, hidden: false, days: 365),
        .init(id: "d500", name: "五百之约", detail: "五百天，这不是巧合，是选择。", icon: "infinity", rarity: .platinum, category: .time, hidden: false, days: 500),
        .init(id: "d730", name: "两载时光", detail: "两年，足够让一个习惯变成默契。", icon: "hourglass", rarity: .platinum, category: .time, hidden: false, days: 730),
        .init(id: "d1000", name: "千日之约", detail: "一千天，你比很多人的恋爱都长情。", icon: "crown.fill", rarity: .diamond, category: .time, hidden: false, days: 1000),
        .init(id: "d1095", name: "三载同行", detail: "三年了，这里一直给你留着位置。", icon: "sparkles.rectangle.stack", rarity: .diamond, category: .time, hidden: false, days: 1095),
        .init(id: "d1825", name: "五年之约", detail: "五年，换来一枚只属于老朋友的勋章。", icon: "medal", rarity: .diamond, category: .time, hidden: false, days: 1825),
        .init(id: "d3650", name: "十年老友", detail: "十年之后，这里仍有你的位置。", icon: "trophy", rarity: .legend, category: .time, hidden: false, days: 3650),
        .init(id: "d5000", name: "岁月留声", detail: "有些陪伴不需要被看见，但一直被记得。", icon: "moonphase.last.quarter", rarity: .legend, category: .time, hidden: true, days: 5000),

        // 趣味 / 行为
        .init(id: "streak7", name: "全勤一周", detail: "连续 7 天打开 AidenK，一天都没落下。", icon: "flame.fill", rarity: .silver, category: .fun, hidden: false),
        .init(id: "streak30", name: "月度全勤", detail: "连续 30 天，把追剧变成了打卡。", icon: "calendar.badge.checkmark", rarity: .gold, category: .fun, hidden: false),
        .init(id: "fav10", name: "片单收藏家", detail: "收藏 / 追剧满 10 部，片单开始有规模。", icon: "bookmark.fill", rarity: .silver, category: .fun, hidden: false),
        .init(id: "bg", name: "个性派", detail: "开启过自定义背景，让界面像自己的房间。", icon: "photo.on.rectangle.angled", rarity: .bronze, category: .fun, hidden: false),
        .init(id: "identity", name: "我的名片", detail: "设置过头像或个性标签。", icon: "person.crop.circle.badge.checkmark", rarity: .bronze, category: .fun, hidden: false),
        .init(id: "nightowl", name: "夜猫子观影", detail: "在 23:00–04:59 打开过 AidenK。", icon: "moon.zzz.fill", rarity: .silver, category: .fun, hidden: false),

        // 隐藏成就
        .init(id: "h_midnight", name: "午夜放映员", detail: "在 00:00–04:59 打开 App。", icon: "film", rarity: .gold, category: .hidden, hidden: true),
        .init(id: "h_dawn", name: "破晓追剧人", detail: "在 05:00–06:59 打开 App。", icon: "sunrise", rarity: .silver, category: .hidden, hidden: true),
        .init(id: "h_hex", name: "六边形战士", detail: "访问过发现 / 首页 / 分类 / 音乐 / 小说 / 我的全部主模块。", icon: "hexagon", rarity: .gold, category: .hidden, hidden: true),
        .init(id: "h_platform", name: "平台巡游", detail: "切换使用过人人视频、懂片帝、红果短剧、抖音。", icon: "airplane.departure", rarity: .gold, category: .hidden, hidden: true),
        .init(id: "h_decor", name: "装修大师", detail: "开过自定义背景、换过头像形状、加过标签、切过浅/深色。", icon: "paintbrush.pointed.fill", rarity: .platinum, category: .hidden, hidden: true),
        .init(id: "h_egg", name: "彩蛋猎人", detail: "连续点击关于 / 版本号 7 次。", icon: "wand.and.stars", rarity: .silver, category: .hidden, hidden: true),
        .init(id: "h_ark", name: "数据方舟", detail: "完成过一次备份或还原 .idjbackup。", icon: "shippingbox.fill", rarity: .gold, category: .hidden, hidden: true),
        .init(id: "h_plugin", name: "插件开拓者", detail: "导入过插件。", icon: "puzzlepiece.extension.fill", rarity: .silver, category: .hidden, hidden: true),
        .init(id: "h_pins", name: "满编展示", detail: "佩戴数量达到当前上限，且上限不少于 3 枚。", icon: "3.circle.fill", rarity: .bronze, category: .hidden, hidden: true),
        .init(id: "h_number", name: "数字强迫症", detail: "在第 520 / 666 / 888 / 999 天打开过。", icon: "number.circle.fill", rarity: .diamond, category: .hidden, hidden: true),
        .init(id: "h_traveler", name: "时间旅人", detail: "检测到系统时间回退或异常跳变。", icon: "clock.arrow.circlepath", rarity: .legend, category: .hidden, hidden: true),
        .init(id: "h_silent", name: "静默追剧人", detail: "连续使用 7 天，却没点过一次收藏。", icon: "eye.slash.fill", rarity: .silver, category: .hidden, hidden: true),
        .init(id: "h_audiobook", name: "深夜听书人", detail: "夜间使用过音乐或小说模块。", icon: "headphones", rarity: .silver, category: .hidden, hidden: true)
    ]

    static func spec(_ id: String) -> BadgeSpec? { all.first { $0.id == id } }
}

// MARK: - 徽章状态（可随 .idjbackup 迁移）

struct AchievementArchive: Codable {
    var unlocked: [String: Double] = [:]
    var pinned: [String] = []
    /// 可佩戴上限（1～全部徽章数量）。旧备份没有这个字段时按默认 3 校验。
    var wornBadgeLimit: Int? = nil
    var streakDays: Int = 1
    var lastActive: Double? = nil
    var maxSeen: Double? = nil
    var visitedTabs: [String] = []
    var usedPlatforms: [String] = []
    var signals: [String] = []
    var counters: [String: Int] = [:]
}

// MARK: - 中心

final class AchievementCenter: ObservableObject {
    static let shared = AchievementCenter()

    private static let archiveKey = "stv.badge.archive"

    @Published private(set) var unlocked: [String: Date] = [:]
    @Published private(set) var pinned: [String] = []
    /// 佩戴上限：1～全部徽章数量，默认 3。随 `.idjbackup` 一起迁移。
    @Published private(set) var wornLimit: Int = 3
    @Published var celebrating: [BadgeSpec] = []
    @Published private(set) var streakDays: Int = 1
    @Published private(set) var visitedTabs: Set<String> = []
    @Published private(set) var usedPlatforms: Set<String> = []
    @Published private(set) var signals: Set<String> = []
    @Published private(set) var timeAnomaly = false

    private var counters: [String: Int] = [:]
    private var maxSeen: Date = Date()
    private var lastActive: Date?

    private init() {
        load()
        seedIdentity()
    }

    // MARK: 读取

    /// 累计陪伴天数，与账号卡片同一口径。
    var daysUsed: Int { LocalProfileStore.shared.daysUsed }

    var unlockedCount: Int { unlocked.count }

    /// 全部徽章数量，佩戴上限的右端点。
    static var totalBadges: Int { BadgeSpec.all.count }

    var progressText: String { "已点亮 \(unlockedCount)/\(BadgeSpec.all.count)" }

    /// 当前分类口径下的已点亮数量。
    func litCount(for category: BadgeCategory?) -> Int {
        guard let category else { return unlocked.count }
        return unlocked.keys.compactMap { BadgeSpec.spec($0) }.filter { $0.category == category }.count
    }

    /// 当前分类口径下的徽章总数。
    func totalCount(for category: BadgeCategory?) -> Int {
        guard let category else { return BadgeSpec.all.count }
        return BadgeSpec.all.filter { $0.category == category }.count
    }

    func progressText(for category: BadgeCategory?) -> String {
        "已点亮 \(litCount(for: category))/\(totalCount(for: category))"
    }

    /// 已佩戴徽章（按佩戴顺序，数量不超过当前上限）。
    var wornBadges: [BadgeSpec] { pinned.prefix(wornLimit).compactMap { BadgeSpec.spec($0) } }

    var wornLimitText: String { "当前上限 \(wornLimit) / 共 \(Self.totalBadges) 枚" }

    var isAtWornLimit: Bool { pinned.count >= wornLimit }

    var sortedUnlocked: [BadgeSpec] {
        unlocked.keys.compactMap { BadgeSpec.spec($0) }.sorted { unlocked[$0.id]! > unlocked[$1.id]! }
    }

    /// 最高稀有度的已点亮徽章。
    var topBadge: BadgeSpec? {
        sortedUnlocked.max { $0.rarity < $1.rarity }
    }

    /// 下一枚时间徽章与其进度。
    var nextTimeBadge: (spec: BadgeSpec, remaining: Int, progress: Double)? {
        let day = daysUsed
        guard let next = BadgeSpec.all
            .filter({ $0.category == .time && ($0.days ?? 0) > day })
            .min(by: { ($0.days ?? 0) < ($1.days ?? 0) }),
            let target = next.days else { return nil }
        let prevDays = BadgeSpec.all
            .filter { $0.category == .time && ($0.days ?? 0) <= day }
            .compactMap(\.days).max() ?? 1
        let span = max(target - prevDays, 1)
        let done = min(max(Double(day - prevDays) / Double(span), 0), 1)
        return (next, max(target - day, 0), done)
    }

    func unlockedDate(_ id: String) -> Date? { unlocked[id] }

    /// 未点亮徽章的解锁进度 0...1，供进度环使用。
    /// 可量化条件（天数/连签/收藏/模块/平台/装修信号/连点/佩戴）按现有计数算；
    /// 单次布尔行为（夜间打开、导入插件等）无中间进度，返回 nil 不画环，避免假进度。
    func progress(for spec: BadgeSpec) -> Double? {
        guard unlocked[spec.id] == nil else { return nil }
        func ratio(_ done: Int, _ target: Int) -> Double {
            min(max(Double(done) / Double(max(target, 1)), 0), 1)
        }
        switch spec.id {
        case "streak7": return ratio(streakDays, 7)
        case "streak30": return ratio(streakDays, 30)
        case "fav10": return ratio(favoriteCount(), 10)
        case "h_hex":
            return ratio(visitedTabs.intersection(["discover", "home", "category", "music", "novel", "profile"]).count, 6)
        case "h_platform":
            return ratio(usedPlatforms.intersection(["renren", "dongpian", "hongguo", "douyin"]).count, 4)
        case "h_decor":
            // 四个装修信号各占 1/4（估算口径：信号本身是布尔量）。
            let done = ["decor.background", "decor.shape", "identity.tags", "decor.appearance"]
                .filter { signals.contains($0) }.count
            return ratio(done, 4)
        case "h_egg": return ratio(counters["version.tap", default: 0], 7)
        case "h_pins": return ratio(pinned.count, max(wornLimit, 3))
        case "h_silent": return favoriteCount() == 0 ? ratio(streakDays, 7) : nil
        default:
            if let days = spec.days { return ratio(daysUsed, days) }
            return nil
        }
    }

    // MARK: 记录

    func appDidOpen(now: Date = Date()) {
        let cal = Calendar.current
        if let last = lastActive {
            if cal.isDate(now, inSameDayAs: last) {
                // 今天已经算过
            } else if let yesterday = cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: now)),
                      cal.isDate(last, inSameDayAs: yesterday) {
                streakDays += 1
            } else if now > last {
                streakDays = 1
            }
        } else {
            streakDays = 1
        }
        lastActive = max(lastActive ?? now, now)

        if now < maxSeen.addingTimeInterval(-3600) {
            timeAnomaly = true
            signals.insert("time.rollback")
        }
        if now > maxSeen { maxSeen = now }

        let hour = cal.component(.hour, from: now)
        if hour < 5 {
            signals.insert("night.midnight")
            signals.insert("night.any")
        } else if hour == 5 || hour == 6 {
            signals.insert("night.dawn")
        }
        if hour >= 23 { signals.insert("night.any") }

        seedIdentity()
        persist()
        evaluate()
    }

    func noteTab(_ index: Int) {
        let key: String
        switch index {
        case 0: key = "home"
        case 2: key = "category"
        case 3: key = "music"
        case 4: key = "profile"
        case 6: key = "novel"
        case RootTabView.platformsTabId: key = "discover"
        default: return
        }
        if visitedTabs.insert(key).inserted {
            persist()
            evaluate()
        }
    }

    func notePlatform(_ id: String) {
        if usedPlatforms.insert(id).inserted {
            persist()
            evaluate()
        }
    }

    /// 布尔型行为信号，例如背景、头像形状、标签、深浅色、备份、插件。
    func note(_ signal: String) {
        if signals.insert(signal).inserted {
            persist()
            evaluate()
        }
    }

    /// 需要计数的信号，例如版本号连点。
    func bump(_ counter: String, threshold: Int) {
        let next = (counters[counter] ?? 0) + 1
        counters[counter] = next
        persist()
        if next >= threshold { note(counter) }
    }

    @discardableResult
    func togglePin(_ id: String) -> Bool {
        guard unlocked[id] != nil else { return false }
        if let idx = pinned.firstIndex(of: id) {
            pinned.remove(at: idx)
            persist()
            evaluate()
            return true
        }
        // 达到上限不再悄悄顶掉第一枚，交给界面提示「已达佩戴上限，可调整上限」。
        guard pinned.count < wornLimit else { return false }
        pinned.append(id)
        persist()
        evaluate()
        return true
    }

    /// 调整佩戴上限：1～全部徽章数量。调低时保留前 N 枚，不产生脏数据。
    func setWornLimit(_ value: Int) {
        let clamped = min(max(value, 1), Self.totalBadges)
        guard clamped != wornLimit else { return }
        wornLimit = clamped
        if pinned.count > clamped { pinned = Array(pinned.prefix(clamped)) }
        persist()
        evaluate()
    }

    // MARK: 判定

    private func seedIdentity() {
        let profile = LocalProfileStore.shared
        if profile.avatar != nil { signals.insert("identity.avatar") }
        if !profile.tags.isEmpty { signals.insert("identity.tags") }
        if AppBackgroundStore.shared.enabled { signals.insert("decor.background") }
        if profile.avatarShape != .circle { signals.insert("decor.shape") }
        // 直接读持久化值，避免跨 actor 访问 AppThemeStore。
        if (UserDefaults.standard.string(forKey: "stv.theme.appearance") ?? "system") != "system" {
            signals.insert("decor.appearance")
        }
    }

    /// 收藏数从本机持久化取，避免触碰主线程隔离的 LibraryStore。
    private func favoriteCount() -> Int {
        guard let data = UserDefaults.standard.data(forKey: "stv.favorites"),
              let items = try? JSONDecoder().decode([HGSeries].self, from: data) else { return 0 }
        return items.count
    }

    private func condition(_ spec: BadgeSpec, now: Date = Date()) -> Bool {
        switch spec.id {
        case "streak7": return streakDays >= 7
        case "streak30": return streakDays >= 30
        case "fav10": return favoriteCount() >= 10
        case "bg": return signals.contains("decor.background")
        case "identity": return signals.contains("identity.avatar") || signals.contains("identity.tags")
        case "nightowl": return signals.contains("night.any") || signals.contains("night.midnight")

        case "h_midnight": return signals.contains("night.midnight")
        case "h_dawn": return signals.contains("night.dawn")
        case "h_hex": return visitedTabs.isSuperset(of: ["discover", "home", "category", "music", "novel", "profile"])
        case "h_platform": return usedPlatforms.isSuperset(of: ["renren", "dongpian", "hongguo", "douyin"])
        case "h_decor":
            return signals.contains("decor.background") && signals.contains("decor.shape")
                && signals.contains("identity.tags") && signals.contains("decor.appearance")
        case "h_egg": return counters["version.tap", default: 0] >= 7
        case "h_ark": return signals.contains("backup.used")
        case "h_plugin": return signals.contains("plugin.imported")
        case "h_pins": return pinned.count >= wornLimit && wornLimit >= 3
        case "h_number": return [520, 666, 888, 999].contains(daysUsed)
        case "h_traveler": return timeAnomaly
        case "h_silent": return streakDays >= 7 && favoriteCount() == 0
        case "h_audiobook":
            let hour = Calendar.current.component(.hour, from: now)
            return (hour >= 23 || hour < 5) && (visitedTabs.contains("music") || visitedTabs.contains("novel"))

        default:
            if let days = spec.days { return daysUsed >= days }
            return false
        }
    }

    func evaluate() {
        var newly: [BadgeSpec] = []
        for spec in BadgeSpec.all where unlocked[spec.id] == nil {
            if condition(spec) {
                unlocked[spec.id] = Date()
                newly.append(spec)
            }
        }
        guard !newly.isEmpty else { return }
        persist()
        // 只弹一次：已解锁集合持久化后不会再进 newly；队列里已有的不重复加。
        let queued = Set(celebrating.map(\.id))
        celebrating.append(contentsOf: newly.filter { !queued.contains($0.id) })
    }

    func dismissCelebration() { celebrating = [] }

    // MARK: 持久化

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.archiveKey),
              let archive = SafeStoreCodec.decode(AchievementArchive.self, from: data, label: "achievements.archive") else { return }
        apply(archive)
    }

    private func persist() {
        let archive = makeArchive()
        if let data = try? JSONEncoder().encode(archive) {
            UserDefaults.standard.set(data, forKey: Self.archiveKey)
        }
    }

    private func apply(_ a: AchievementArchive) {
        unlocked = a.unlocked.mapValues { Date(timeIntervalSince1970: $0) }
        wornLimit = min(max(a.wornBadgeLimit ?? 3, 1), Self.totalBadges)
        pinned = Array(a.pinned.prefix(wornLimit))
        streakDays = max(a.streakDays, 1)
        lastActive = a.lastActive.map { Date(timeIntervalSince1970: $0) }
        maxSeen = a.maxSeen.map { Date(timeIntervalSince1970: $0) } ?? Date()
        visitedTabs = Set(a.visitedTabs)
        usedPlatforms = Set(a.usedPlatforms)
        signals = Set(a.signals)
        counters = a.counters
    }

    private func makeArchive() -> AchievementArchive {
        AchievementArchive(
            unlocked: unlocked.mapValues { $0.timeIntervalSince1970 },
            pinned: pinned,
            wornBadgeLimit: wornLimit,
            streakDays: streakDays,
            lastActive: lastActive?.timeIntervalSince1970,
            maxSeen: maxSeen.timeIntervalSince1970,
            visitedTabs: Array(visitedTabs),
            usedPlatforms: Array(usedPlatforms),
            signals: Array(signals),
            counters: counters
        )
    }

    // 备份接口
    func exportArchive() -> AchievementArchive { makeArchive() }
    func importArchive(_ archive: AchievementArchive) {
        apply(archive)
        persist()
        // 还原备份不弹庆祝：先静默判定补齐，再清掉本次产生的庆祝队列。
        let pending = celebrating
        evaluate()
        celebrating = pending
    }
}

// MARK: - 徽章外轮廓（按类别）

/// 类别靠外轮廓区分，不再只靠内环虚实：
/// 时间 = 圆章（时钟 / 满月，经典奖章）；
/// 趣味 = 盾章（挑战达成的荣誉盾徽）；
/// 隐藏 = 六边章（神秘探索，与「六边形战士」呼应）。
/// 不用五角星：同外接框下星形面积只有圆的约五成、图标塞不进星腰，
/// 小尺寸下与其它类别视觉重量差太多；圆 / 盾 / 六边形面积接近（见 BadgeOutlineShape）。
enum BadgeOutline {
    case circle, shield, hexagon

    var title: String {
        switch self {
        case .circle: return "圆章"
        case .shield: return "盾章"
        case .hexagon: return "六边章"
        }
    }
}

extension BadgeCategory {
    var outline: BadgeOutline {
        switch self {
        case .time: return .circle
        case .fun: return .shield
        case .hidden: return .hexagon
        }
    }
}

/// 徽章外轮廓形状：三种轮廓共用同一外接框（frame 的宽高），
/// 盾与六边形按填满外接框调形，视觉面积尽量均衡
/// （占外接框比例：圆 ≈0.785 / 盾 ≈0.758 / 六边形 ≈0.750，圆角再略减）。
/// 路径一律自正上方起、顺时针走，进度 trim 从顶部开始累积。
/// inset 为描边内收量：描边居中于轮廓，内收半个线宽后 footprint 恰为 frame 尺寸。
struct BadgeOutlineShape: Shape {
    let outline: BadgeOutline
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        switch outline {
        case .circle:
            var p = Path()
            p.addArc(center: CGPoint(x: r.midX, y: r.midY),
                     radius: min(r.width, r.height) / 2,
                     startAngle: .degrees(-90), endAngle: .degrees(270),
                     clockwise: false)
            p.closeSubpath()
            return p
        case .shield:
            // 顶边微弧、两侧先直后收、底部成尖；侧壁尽量贴外接框以补面积。
            var p = Path()
            p.move(to: pt(r, 0.50, 0.00))
            p.addQuadCurve(to: pt(r, 0.97, 0.05), control: pt(r, 0.735, 0.00))
            p.addCurve(to: pt(r, 0.50, 1.00),
                       control1: pt(r, 0.97, 0.58), control2: pt(r, 0.90, 0.88))
            p.addCurve(to: pt(r, 0.03, 0.05),
                       control1: pt(r, 0.10, 0.88), control2: pt(r, 0.03, 0.58))
            p.addQuadCurve(to: pt(r, 0.50, 0.00), control: pt(r, 0.265, 0.00))
            p.closeSubpath()
            return p
        case .hexagon:
            // 尖顶六边形横向拉满外接框（非正六边形），面积与圆 / 盾接近；顶点倒圆角。
            let points = [(0.50, 0.00), (1.00, 0.25), (1.00, 0.75),
                          (0.50, 1.00), (0.00, 0.75), (0.00, 0.25)]
                .map { pt(r, CGFloat($0.0), CGFloat($0.1)) }
            let radius = min(r.width, r.height) * 0.055
            var p = Path()
            for i in points.indices {
                let cur = points[i]
                let prev = points[(i + points.count - 1) % points.count]
                let next = points[(i + 1) % points.count]
                let a = toward(cur, prev, radius)
                let b = toward(cur, next, radius)
                if i == 0 { p.move(to: a) } else { p.addLine(to: a) }
                p.addQuadCurve(to: b, control: cur)
            }
            p.closeSubpath()
            return p
        }
    }

    private func pt(_ r: CGRect, _ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: r.minX + r.width * x, y: r.minY + r.height * y)
    }

    private func toward(_ a: CGPoint, _ b: CGPoint, _ distance: CGFloat) -> CGPoint {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let length = max(hypot(dx, dy), 0.001)
        return CGPoint(x: a.x + dx / length * distance, y: a.y + dy / length * distance)
    }
}

// MARK: - 奖章视图

/// 徽章奖章统一规格（所有渲染处共用本组件，禁止各处自绘）：
/// - 外轮廓按类别分形状：时间 = 圆 / 趣味 = 盾 / 隐藏 = 六边形（BadgeOutline），
///   同档同外接尺寸、视觉面积均衡；类别一眼靠轮廓认，内里只留一道同形浮雕内框呼应。
/// - 金属渐变按稀有度（铜/银/金/铂金/钻石/传说），传说再加一道更细的内框。
/// - 无发光、无投影：佩戴中只靠更亮的描边区分，不加 glow / shadow。
/// - 尺寸：只用下面五档，禁止各处写魔法数字；同档严格一致。
///   mini 30 = 「我的」资料卡佩戴行（头像 72pt 的从属元素，不喧宾夺主）；
///   compact 36 = 展示设置选择格（带名称、要点选，略大一档保识别与点按）；
///   regular 52 = 成就页徽章格 + 观影报告；celebration 64 = 解锁庆祝；hero 88 = 徽章详情。
/// - 图标：固定边长盒子内等比缩放居中，长边恒为外框的 48%，宽窄图标占比一致；
///   盾章视觉重心略高，图标上移 2.5% 对齐重心。
/// - 进度环：未点亮的可量化进度沿外轮廓走（trim 自顶部顺时针），
///   画在外框边缘内侧，不外溢、不改变 footprint。
/// 未点亮 = 中性灰渐变 + 锁 / 问号，轮廓照常按类别（隐藏类未点亮也露六边形，不剧透条件）。
struct BadgeMedal: View {
    enum Tier {
        case mini, compact, regular, celebration, hero
        var size: CGFloat {
            switch self {
            case .mini: return 30
            case .compact: return 36
            case .regular: return 52
            case .celebration: return 64
            case .hero: return 88
            }
        }
    }

    let spec: BadgeSpec
    var tier: Tier = .regular
    var lit: Bool = true
    var showsLock: Bool = true
    /// 佩戴中：账号卡 / 展示设置里已佩戴的徽章描边更亮，与普通点亮区分（不发光）。
    var worn: Bool = false
    /// 未点亮进度 0...1（nil 不画环）。
    var progress: Double? = nil

    private var size: CGFloat { tier.size }
    private var outline: BadgeOutline { spec.category.outline }

    /// 描边线宽各档同比例；佩戴与否只改透明度，不改线宽，保证外框尺寸恒定。
    private var rimLine: CGFloat { max(size * 0.035, 1) }
    /// 图标盒边长：图标长边恒占外框 48%。
    private var iconBox: CGFloat { size * 0.48 }
    /// 进度环线宽：内收半个线宽后外缘恰与外框齐平，不外溢。
    private var ringLine: CGFloat { max(size * 0.055, 2) }
    /// 图标纵向微调：盾章底部收尖、重心偏上。
    private var iconOffsetY: CGFloat { outline == .shield ? -size * 0.025 : 0 }

    private var fill: LinearGradient {
        if lit {
            let m = spec.rarity.metal
            return LinearGradient(
                colors: [m.highlight, m.base, m.deep],
                startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        return LinearGradient(
            colors: [STVTheme.textTertiary.opacity(0.35), STVTheme.textTertiary.opacity(0.15)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// 外轮廓本体（内收半个描边线宽，footprint 恰为 size）。
    private var shell: BadgeOutlineShape { BadgeOutlineShape(outline: outline, inset: rimLine / 2) }
    /// 进度环轮廓（内收半个环线宽，外缘与外框齐平）。
    private var ringShape: BadgeOutlineShape { BadgeOutlineShape(outline: outline, inset: ringLine / 2) }

    var body: some View {
        ZStack {
            shell.fill(fill)
            if lit {
                // 金属光泽：左上高光椭圆，先模糊再按外轮廓裁切（mask 与外框同尺寸同心）。
                ZStack {
                    Ellipse()
                        .fill(Color.white.opacity(0.28))
                        .frame(width: size * 0.55, height: size * 0.32)
                        .offset(x: -size * 0.14, y: -size * 0.24)
                }
                .frame(width: size, height: size)
                .blur(radius: size * 0.06)
                .mask(shell.frame(width: size, height: size))
            }
            // 同形浮雕内框（点亮/未点亮都在，位置比例恒定）。
            BadgeOutlineShape(outline: outline, inset: size * 0.11)
                .stroke(lit ? Color.white.opacity(0.30) : STVTheme.textTertiary.opacity(0.35),
                        lineWidth: max(size * 0.022, 0.7))
            if spec.rarity == .legend {
                // 传说标记：一道更细的内框，不改外轮廓。
                BadgeOutlineShape(outline: outline, inset: size * 0.17)
                    .stroke(lit ? Color.white.opacity(0.22) : STVTheme.textTertiary.opacity(0.25),
                            lineWidth: max(size * 0.016, 0.6))
            }
            shell.stroke(lit ? Color.white.opacity(worn ? 0.75 : 0.35) : STVTheme.borderSubtle,
                         lineWidth: rimLine)
            if !lit, let progress, progress > 0 {
                // 进度沿外轮廓走：轨道 + 稀有度色弧，footprint 与点亮徽章一致。
                ringShape.stroke(STVTheme.borderSubtle, lineWidth: ringLine)
                ringShape.trim(from: 0, to: progress)
                    .stroke(spec.rarity.metal.base,
                            style: StrokeStyle(lineWidth: ringLine, lineCap: .round))
            }

            if lit {
                // 不走 .stv：全局字号倍率会让图标占比随字号设置漂移；
                // 系统字重只定笔画粗细，resizable + 固定盒子定占比。
                Image(systemName: spec.icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: iconBox, height: iconBox)
                    .font(.system(size: iconBox, weight: .bold))
                    .foregroundStyle(.white)
                    .offset(y: iconOffsetY)
            } else if showsLock {
                Image(systemName: spec.hidden ? "questionmark" : "lock.fill")
                    .resizable()
                    .scaledToFit()
                    .frame(width: size * 0.40, height: size * 0.40)
                    .font(.system(size: size * 0.40, weight: .bold))
                    .foregroundStyle(STVTheme.textTertiary)
                    .offset(y: iconOffsetY)
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(lit ? "\(spec.name)（\(spec.category.title)\(outline.title) · \(spec.rarity.title)）" : "未解锁徽章")
    }
}

// MARK: - 徽章页

struct AchievementsView: View {
    @Environment(\.stvCardOpacity) private var cardOpacity
    @ObservedObject private var center = AchievementCenter.shared
    @ObservedObject private var theme = AppThemeStore.shared
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var filter: BadgeCategory? = nil
    @State private var detail: BadgeSpec?
    /// 佩戴上限滑杆草稿：数字实时跟随；提交仍松手（调低会裁剪已佩戴徽章）。
    @State private var draftLimit: Double?

    @Environment(\.layoutMetrics) private var layout

    /// 徽章格列数按目标宽 110 反推（弹窗限宽 560 内 3–4 列）。
    private var columns: [GridItem] {
        let count = LayoutMetrics.columns(containerWidth: min(layout.contentWidth, 528),
                                          target: 110, spacing: DS.Space.s10,
                                          minCols: 3, maxCols: 4)
        return Array(repeating: GridItem(.flexible(), spacing: DS.Space.s10), count: count)
    }

    private var items: [BadgeSpec] {
        BadgeSpec.all
            .filter { filter == nil || $0.category == filter }
            .sorted { a, b in
                let au = center.unlockedDate(a.id) != nil
                let bu = center.unlockedDate(b.id) != nil
                if au != bu { return au }
                return a.rarity > b.rarity
            }
    }

    var body: some View {
        AppModalContainer(
            title: "成就徽章",
            cancelTitle: nil,
            confirmTitle: "完成",
            onConfirm: { dismiss() }
        ) {
            VStack(alignment: .leading, spacing: 16) {
                header
                filterRow
                LazyVGrid(columns: columns, spacing: DS.Space.s14) {
                    ForEach(items) { spec in
                        badgeCell(spec)
                    }
                }
            }
            .padding(16)
        }
        .presentationDetents([.fraction(0.64), .large])
        .sheet(item: $detail) { spec in
            BadgeDetailSheet(spec: spec)
        }
        // 弹窗自身的浅/深色跟 App 内主题一致（不是系统默认，也不写死深色）。
        .stvSheetColorScheme(theme.appearance.colorScheme ?? systemScheme)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: DS.Space.s10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("已陪伴")
                    .font(.stv(12))
                    .foregroundStyle(STVTheme.textSecondary)
                Text("\(center.daysUsed)")
                    .font(.stv(24, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(STVTheme.accentPrimary)
                Text("天")
                    .font(.stv(12))
                    .foregroundStyle(STVTheme.textSecondary)
                Spacer(minLength: 0)
                // 分子分母跟随当前筛选（全部 / 时间 / 趣味 / 隐藏），不再写死全局。
                Text(center.progressText(for: filter))
                    .font(.stv(DS.FontSize.footnote, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(STVTheme.textSecondary)
            }
            if let next = center.nextTimeBadge {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 0) {
                        Text("距离「\(next.spec.name)」还差").font(.stv(11))
                        Text(" \(next.remaining) ")
                            .font(.stv(DS.FontSize.footnote, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        Text("天").font(.stv(11))
                    }
                    .foregroundStyle(STVTheme.textSecondary)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(STVTheme.glassBackground)
                            Capsule().fill(STVTheme.accentPrimary)
                                .frame(width: max(geo.size.width * next.progress, 4))
                        }
                    }
                    .frame(height: 5)
                }
            }
            if center.streakDays > 1 {
                Text("连续使用 \(center.streakDays) 天")
                    .font(.stv(11))
                    .foregroundStyle(STVTheme.textTertiary)
            }
            Divider().overlay(STVTheme.divider)
            limitRow
        }
        .padding(14)
        .dsCard(DS.Radius.lg)
    }

    /// 佩戴上限调节：1～全部徽章数量，滑杆 + 步进，显示「当前上限 X / 共 Y 枚」。
    private var limitRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("佩戴上限")
                    .font(.stv(12, weight: .semibold))
                    .foregroundStyle(STVTheme.textSecondary)
                Spacer(minLength: 0)
                Text(draftLimit.map { "当前上限 \(Int($0.rounded())) / 共 \(AchievementCenter.totalBadges) 枚" } ?? center.wornLimitText)
                    .font(.stv(DS.FontSize.footnote, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(STVTheme.textPrimary)
                stepButton("minus") { center.setWornLimit(center.wornLimit - 1) }
                stepButton("plus") { center.setWornLimit(center.wornLimit + 1) }
            }
            ThrottledSlider(
                value: Binding(get: { Double(center.wornLimit) },
                               set: { center.setWornLimit(Int($0.rounded())) }),
                range: 1...Double(AchievementCenter.totalBadges),
                step: 1, releaseOnly: true,
                onDraft: { draftLimit = $0 }
            )
            .tint(STVTheme.accentPrimary)
            Text("已达上限再佩戴会提示；调低上限只保留前 N 枚。")
                .font(.stv(10))
                .foregroundStyle(STVTheme.textTertiary)
        }
    }

    private func stepButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button {
            DS.tick()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.stv(11, weight: .bold))
                .foregroundStyle(STVTheme.textPrimary)
                .frame(width: 26, height: 26)
                .background(STVTheme.glassBackground, in: Circle())
                .overlay(Circle().stroke(STVTheme.borderSubtle, lineWidth: 0.6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(symbol == "plus" ? "增加佩戴上限" : "减少佩戴上限")
    }

    private var filterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("全部", active: filter == nil) { filter = nil }
                ForEach(BadgeCategory.allCases) { c in
                    chip(c.title, outline: c.outline, active: filter == c) { filter = c }
                }
            }
        }
    }

    private func chip(_ title: String, outline: BadgeOutline? = nil, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            DS.tick()
            withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { action() }
        } label: {
            HStack(spacing: 5) {
                if let outline {
                    BadgeOutlineShape(outline: outline)
                        .fill(active ? STVTheme.accentOnPrimary : STVTheme.textSecondary)
                        .frame(width: 11, height: 11)
                }
                Text(title)
                    .font(.stv(12, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? STVTheme.accentOnPrimary : STVTheme.textSecondary)
            }
            .padding(.horizontal, DS.Space.md)
            .frame(height: 30)
            .background(active ? STVTheme.accentPrimary : STVTheme.glassBackground, in: Capsule())
            .overlay(Capsule().stroke(active ? .clear : STVTheme.borderSubtle, lineWidth: 0.6))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func statusLine(spec: BadgeSpec, lit: Bool, date: Date?) -> some View {
        if lit, let date {
            Text(date.formatted(.dateTime.month().day()))
                .font(.stv(9))
                .foregroundStyle(STVTheme.textTertiary)
        } else if !lit, spec.hidden {
            Text("神秘徽章")
                .font(.stv(9))
                .foregroundStyle(STVTheme.textTertiary)
                .blur(radius: 0.4)
        } else if !lit, spec.category == .time, let days = spec.days {
            Text("差 \(max(days - center.daysUsed, 0)) 天")
                .font(.stv(9))
                .foregroundStyle(STVTheme.textTertiary)
        } else if !lit {
            Text("\(spec.category.title)\(spec.category.outline.title) · \(spec.rarity.title)")
                .font(.stv(9))
                .foregroundStyle(STVTheme.textTertiary)
        }
    }

    private func badgeCell(_ spec: BadgeSpec) -> some View {
        let date = center.unlockedDate(spec.id)
        let lit = date != nil
        return Button {
            DS.tick()
            detail = spec
        } label: {
            VStack(spacing: 6) {
                BadgeMedal(spec: spec, tier: .regular, lit: lit, progress: lit ? nil : center.progress(for: spec))
                Text(lit || !spec.hidden ? spec.name : "???")
                    .font(.stv(11, weight: lit ? .semibold : .regular))
                    .foregroundStyle(lit ? STVTheme.textPrimary : STVTheme.textTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                statusLine(spec: spec, lit: lit, date: date)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .padding(.horizontal, DS.Space.xs)
            .background(STVTheme.card(opacity: cardOpacity).opacity(lit ? 1 : 0.6),
                        in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                .stroke(lit ? spec.rarity.tint.opacity(0.38) : STVTheme.borderSubtle,
                        style: StrokeStyle(lineWidth: 0.7, dash: (!lit && spec.hidden) ? [3, 3] : [])))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("badge.\(spec.id)")
    }
}

// MARK: - 徽章详情

struct BadgeDetailSheet: View {
    let spec: BadgeSpec
    @ObservedObject private var center = AchievementCenter.shared
    @ObservedObject private var theme = AppThemeStore.shared
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.dismiss) private var dismiss
    @State private var limitHint = false
    @State private var draftLimit: Double?

    private var date: Date? { center.unlockedDate(spec.id) }
    private var isPinned: Bool { center.pinned.contains(spec.id) }
    private var blocked: Bool { !isPinned && center.isAtWornLimit }

    var body: some View {
        VStack(spacing: DS.Space.s14) {
            BadgeMedal(spec: spec, tier: .hero, lit: date != nil, progress: date == nil ? center.progress(for: spec) : nil)
            Text(date != nil || !spec.hidden ? spec.name : "???")
                .font(.stv(20, weight: .bold))
                .foregroundStyle(STVTheme.textPrimary)
            Text(spec.rarity.title)
                .font(.stv(11, weight: .semibold))
                .foregroundStyle(spec.rarity.tint)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(STVTheme.glassBackground, in: Capsule())

            Text(date != nil || !spec.hidden ? spec.detail : "这是隐藏成就，条件先留个悬念。")
                .font(.stv(13))
                .foregroundStyle(STVTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, DS.Space.md)

            if let date {
                Text("解锁于 \(date.formatted(date: .abbreviated, time: .omitted))")
                    .font(.stv(11))
                    .foregroundStyle(STVTheme.textTertiary)
            } else if let days = spec.days {
                Text("还差 \(max(days - center.daysUsed, 0)) 天")
                    .font(.stv(11))
                    .foregroundStyle(STVTheme.textTertiary)
            }

            if date != nil {
                Button {
                    DS.tick()
                    if !center.togglePin(spec.id) { limitHint = true }
                } label: {
                    Text(isPinned ? "取消佩戴" : (blocked ? "已达佩戴上限" : "佩戴到账号卡"))
                        .font(.stv(14, weight: .semibold))
                        .foregroundStyle(isPinned || blocked ? STVTheme.textSecondary : STVTheme.accentOnPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(isPinned || blocked ? STVTheme.glassBackground : STVTheme.accentPrimary, in: Capsule())
                        .overlay(Capsule().stroke(blocked ? STVTheme.borderSubtle : .clear, lineWidth: 0.8))
                }
                .buttonStyle(.plain)

                if blocked || limitHint {
                    Text("已达佩戴上限，可调整上限（当前上限 \(center.wornLimit) 枚）")
                        .font(.stv(11))
                        .foregroundStyle(STVTheme.textTertiary)
                        .multilineTextAlignment(.center)
                    HStack(spacing: DS.Space.s10) {
                        Text("佩戴上限")
                            .font(.stv(11))
                            .foregroundStyle(STVTheme.textSecondary)
                        ThrottledSlider(
                            value: Binding(get: { Double(center.wornLimit) },
                                           set: { center.setWornLimit(Int($0.rounded())) }),
                            range: 1...Double(AchievementCenter.totalBadges),
                            step: 1, releaseOnly: true,
                            onDraft: { draftLimit = $0 }
                        )
                        .tint(STVTheme.accentPrimary)
                        Text("\(draftLimit.map { Int($0.rounded()) } ?? center.wornLimit)/\(AchievementCenter.totalBadges)")
                            .font(.stv(11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(STVTheme.textSecondary)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .background(STVTheme.sheet.ignoresSafeArea())
        .presentationDetents([.fraction(0.64), .large])
        .presentationDragIndicator(.hidden)
        .stvSheetColorScheme(theme.appearance.colorScheme ?? systemScheme)
    }
}

// MARK: - 解锁庆祝

struct BadgeCelebrationOverlay: View {
    let badges: [BadgeSpec]
    var onDone: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        ZStack {
            STVTheme.overlayDim.ignoresSafeArea()
                .onTapGesture { close() }
            VStack(spacing: 12) {
                Text(badges.count > 1 ? "解锁 \(badges.count) 枚成就" : "解锁新成就")
                    .font(.stv(12, weight: .semibold))
                    .foregroundStyle(STVTheme.textTertiary)
                HStack(spacing: DS.Space.s14) {
                    ForEach(Array(badges.prefix(3).enumerated()), id: \.element.id) { index, spec in
                        VStack(spacing: 6) {
                            BadgeMedal(spec: spec, tier: .celebration, lit: true, showsLock: false, worn: true)
                                .scaleEffect(shown || reduceMotion ? 1 : 0.3)
                                .rotationEffect(.degrees(shown || reduceMotion ? 0 : -14))
                                .animation(reduceMotion ? nil
                                           : .spring(response: 0.45, dampingFraction: 0.55)
                                               .delay(Double(index) * 0.12),
                                           value: shown)
                            Text(spec.name)
                                .font(.stv(11, weight: .semibold))
                                .foregroundStyle(STVTheme.textPrimary)
                        }
                    }
                }
                Button {
                    close()
                } label: {
                    Text("收下")
                        .font(.stv(14, weight: .semibold))
                        .foregroundStyle(STVTheme.accentOnPrimary)
                        .padding(.horizontal, DS.Space.xxl)
                        .frame(height: 40)
                        .background(STVTheme.accentPrimary, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(22)
            .dsCard(DS.Radius.lg)
            .scaleEffect(shown ? 1 : (reduceMotion ? 1 : 0.9))
            .opacity(shown ? 1 : 0)
        }
        .onAppear {
            // 新解锁只弹一次：弹窗出现即触发一次成功触觉，关闭后队列清空不再重弹。
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            withAnimation(DS.motion(DS.continuityExpand, reduce: reduceMotion)) { shown = true }
        }
    }

    private func close() {
        withAnimation(DS.motion(DS.select, reduce: reduceMotion)) { onDone() }
    }
}
